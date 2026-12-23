# SPDX-FileCopyrightText: 2026 Mishka Group contributors <https://github.com/mishka-group/mishka_pay/graphs/contributors>
#
# SPDX-License-Identifier: Apache-2.0

if Code.ensure_loaded?(Ash) do
  defmodule MishkaPay.Ash.Resource.ApplyKind do
    @moduledoc """
    The transformer of `MishkaPay.Ash.Resource`: adds the resource's kind
    (`MishkaPay.Ash.Resource.Kinds`) with `Ash.Resource.Builder`, before any transformer of Ash
    and AshOban sees the resource, and skips whatever the host defines itself.

    A wrong setup is a compile error here, where the kind is applied, rather than in a verifier,
    whose errors Spark reports as warnings: an action the kind does not have, an inbox without all
    of its actions, or an inbox in a project without AshOban.
    """

    use Spark.Dsl.Transformer

    alias Ash.Resource.Builder
    alias MishkaPay.Ash.Resource.{Info, Kinds}
    alias Spark.Dsl.Transformer
    alias Spark.Error.DslError

    @compile {:no_warn_undefined, AshOban}

    @impl true
    def before?(_transformer), do: true

    @impl true
    def transform(dsl) do
      module = Transformer.get_persisted(dsl, :module)

      with {:ok, kind} <- kind(dsl, module),
           {:ok, actions} <- actions(dsl, kind, module),
           :ok <- oban(dsl, kind, module),
           :ok <- locks(dsl, kind, module),
           {:ok, tenant_from} <- tenant_from(dsl, kind, module) do
        announce? = Info.mishka_pay_announce?(dsl)

        chosen =
          for {name, _type, _opts} = action <-
                Kinds.actions(kind, announce?: announce?, user: Info.user_attribute(dsl)),
              name in actions,
              do: action

        dsl
        |> primary_key()
        |> each(Kinds.attributes(kind), fn dsl, {name, type, opts} ->
          Builder.add_new_attribute(dsl, name, type, opts)
        end)
        |> Builder.add_new_create_timestamp(:inserted_at)
        |> Builder.add_new_update_timestamp(:updated_at)
        |> identity(kind)
        |> each(Kinds.calculations(kind), fn dsl, {name, type, calculation} ->
          Builder.add_new_calculation(dsl, name, type, calculation, public?: true)
        end)
        |> user(Info.mishka_pay_belongs_to_user(dsl))
        |> read()
        |> each(chosen, fn dsl, {name, type, opts} ->
          Builder.add_new_action(dsl, type, name, opts)
        end)
        |> interfaces(Info.mishka_pay_code_interface?(dsl) and kind != :offline_payment, actions)
        |> tenant_change(tenant_from)
        |> trigger(kind, module)
        |> forget(kind, module, Info.mishka_pay_keep_events_for!(dsl))
        |> resync(kind, module, Info.mishka_pay_resync_after(dsl))
        |> listener(Info.mishka_pay_listen?(dsl), kind, module)
        |> store(kind)
      end
    end

    defp kind(dsl, module) do
      case Info.mishka_pay_kind(dsl) do
        {:ok, kind} ->
          {:ok, kind}

        :error ->
          error(module, [:mishka_pay], """
          #{inspect(module)} uses MishkaPay.Ash.Resource without a kind. Say what it keeps:

              mishka_pay do
                kind :payment
              end
          """)
      end
    end

    defp actions(dsl, kind, module) do
      all = Kinds.action_names(kind)

      case Info.mishka_pay_actions(dsl) do
        :error -> {:ok, all}
        {:ok, actions} -> chosen(kind, actions, all, module)
      end
    end

    defp chosen(kind, actions, all, module) do
      case {actions -- all, all -- actions} do
        {[_ | _] = unknown, _left_out} ->
          error(module, [:mishka_pay, :actions], """
          #{names(unknown)} is not an action of the #{inspect(kind)} kind. Its actions are
          #{names(all)}.
          """)

        {[], [_ | _]} when kind == :offline_payment ->
          error(module, [:mishka_pay, :actions], """
          An :offline_payment works only with all of its actions (#{names(all)}): the offline
          provider keeps its payments with them. Leave `actions` out.
          """)

        {[], [_ | _]} when kind == :inbox ->
          error(module, [:mishka_pay, :actions], """
          An :inbox works only with all of its actions (#{names(all)}): its trigger processes,
          notes errors and fails each event. Leave `actions` out.
          """)

        {[], _left_out} ->
          {:ok, actions}
      end
    end

    defp oban(dsl, :inbox, module) do
      case AshOban in Transformer.get_persisted(dsl, :spark_extensions, []) do
        true ->
          :ok

        false ->
          error(module, [:mishka_pay, :kind], """
          An :inbox works its events with AshOban, which this project does not have. Add
          `{:ash_oban, "~> 0.10"}` to the dependencies.
          """)
      end
    end

    defp oban(_dsl, _kind, _module), do: :ok

    # Two people settling one payment at once must be taken one after the other, or it counts twice.
    defp locks(dsl, :offline_payment, module) do
      layer = Transformer.get_persisted(dsl, :data_layer)

      case Enum.all?([:transact, {:lock, :for_update}], &layer.can?(dsl, &1)) do
        true ->
          :ok

        false ->
          error(module, [:mishka_pay, :kind], """
          An :offline_payment needs a data layer with transactions and row locks, such as
          AshPostgres.DataLayer: #{inspect(layer)} has not both.
          """)
      end
    end

    defp locks(_dsl, _kind, _module), do: :ok

    defp store({:ok, dsl}, :offline_payment) do
      {:ok,
       Transformer.eval(
         dsl,
         [],
         quote do
           @behaviour MishkaPay.Providers.Offline.Store

           @doc false
           def open_payment(ledger), do: MishkaPay.Ash.Offline.Store.open(__MODULE__, ledger)

           @doc false
           def fetch_payment(tenant, payment_id),
             do: MishkaPay.Ash.Offline.Store.fetch(__MODULE__, tenant, payment_id)

           @doc false
           def change_payment(tenant, payment_id, change),
             do: MishkaPay.Ash.Offline.Store.change(__MODULE__, tenant, payment_id, change)
         end
       )}
    end

    defp store(result, _kind), do: result

    defp tenant_from(dsl, kind, module) do
      case {Info.mishka_pay_tenant_from(dsl), kind} do
        {:error, _kind} ->
          {:ok, nil}

        {{:ok, _attribute}, kind} when kind in [:inbox, :webhook_rejection] ->
          error(module, [:mishka_pay, :tenant_from], """
          #{inspect(kind)} stays global: a webhook arrives before any tenant is chosen. Leave
          `tenant_from` out.
          """)

        {{:ok, attribute}, _kind} ->
          case holds?(dsl, attribute) do
            true ->
              {:ok, attribute}

            false ->
              error(module, [:mishka_pay, :tenant_from], """
              tenant_from #{inspect(attribute)}: #{inspect(module)} has no such attribute, nor a
              belongs_to whose attribute it is. Define it, such as `belongs_to :site, MyApp.Site`.
              """)
          end
      end
    end

    # A belongs_to's attribute is added by Ash after this transformer, so it is found through the
    # relationship.
    defp holds?(dsl, attribute) do
      not is_nil(Ash.Resource.Info.attribute(dsl, attribute)) or
        Enum.any?(Ash.Resource.Info.relationships(dsl), fn relationship ->
          relationship.type == :belongs_to and
            (relationship.source_attribute || "#{relationship.name}_id") |> to_string() ==
              to_string(attribute)
        end)
    end

    defp primary_key(dsl) do
      case Enum.any?(Ash.Resource.Info.attributes(dsl), & &1.primary_key?) do
        true ->
          {:ok, dsl}

        false ->
          with {:ok, id} <-
                 Transformer.build_entity(
                   Ash.Resource.Dsl,
                   [:attributes],
                   :uuid_v7_primary_key,
                   name: :id
                 ),
               do: {:ok, Transformer.add_entity(dsl, [:attributes], id)}
      end
    end

    defp identity(dsl, kind) do
      each(dsl, Kinds.identities(kind), fn dsl, {name, keys} ->
        Builder.add_new_identity(dsl, name, keys, Kinds.identity_options(kind))
      end)
    end

    defp tenant_change(dsl, nil), do: dsl

    defp tenant_change(dsl, attribute),
      do:
        Builder.add_change(dsl, {MishkaPay.Ash.Tenant.Into, attribute: attribute}, on: [:create])

    defp user(dsl, :error), do: dsl

    defp user(dsl, {:ok, {resource, opts}}),
      do: user(dsl, resource, Keyword.get(opts, :attribute))

    defp user(dsl, {:ok, resource}), do: user(dsl, resource, nil)

    defp user(dsl, resource, attribute) do
      Builder.add_new_relationship(dsl, :belongs_to, :user, resource,
        source_attribute: attribute || :user_id,
        public?: true
      )
    end

    # The primary read as `defaults [:read]` makes it (Ash builds it, with keyset pagination for
    # the inbox's trigger), unless the host has its own `:read`.
    defp read({:ok, dsl}) do
      defaults = dsl |> Transformer.get_option([:actions], :defaults) |> List.wrap()

      case is_nil(Ash.Resource.Info.action(dsl, :read)) and :read not in defaults do
        true -> {:ok, Transformer.set_option(dsl, [:actions], :defaults, defaults ++ [:read])}
        false -> {:ok, dsl}
      end
    end

    defp read(error), do: error

    defp interfaces(dsl, false, _actions), do: dsl

    defp interfaces(dsl, true, actions) do
      each(dsl, actions, fn dsl, action ->
        Builder.add_new_interface(dsl, Kinds.interface(action), action: action)
      end)
    end

    defp trigger({:ok, dsl}, :inbox, module) do
      case Enum.any?(Transformer.get_entities(dsl, [:oban, :triggers]), &(&1.name == :process)) do
        true ->
          {:ok, dsl}

        false ->
          with {:ok, trigger} <-
                 Transformer.build_entity(
                   AshOban,
                   [:oban, :triggers],
                   :trigger,
                   Kinds.trigger(module)
                 ),
               do: {:ok, Transformer.add_entity(dsl, [:oban, :triggers], trigger, type: :append)}
      end
    end

    defp trigger(result, _kind, _module), do: result

    defp forget({:ok, dsl}, :inbox, module, days) when is_integer(days) do
      case Enum.any?(Transformer.get_entities(dsl, [:oban, :triggers]), &(&1.name == :forget)) do
        true ->
          {:ok, dsl}

        false ->
          with {:ok, trigger} <-
                 Transformer.build_entity(
                   AshOban,
                   [:oban, :triggers],
                   :trigger,
                   Kinds.forget_trigger(module, days)
                 ),
               do: {:ok, Transformer.add_entity(dsl, [:oban, :triggers], trigger, type: :append)}
      end
    end

    defp forget(result, _kind, _module, _keep), do: result

    defp resync({:ok, dsl}, kind, module, {:ok, hours}) do
      with trigger when not is_nil(trigger) <- Kinds.resync_trigger(module, kind, hours),
           true <- AshOban in Transformer.get_persisted(dsl, :spark_extensions, []),
           false <-
             Enum.any?(Transformer.get_entities(dsl, [:oban, :triggers]), &(&1.name == :resync)),
           {:ok, entity} <-
             Transformer.build_entity(AshOban, [:oban, :triggers], :trigger, trigger) do
        {:ok, Transformer.add_entity(dsl, [:oban, :triggers], entity, type: :append)}
      else
        nil ->
          error(
            module,
            [:mishka_pay, :resync_after],
            "A #{inspect(kind)} row is never open at its provider: leave `resync_after` out."
          )

        false ->
          error(
            module,
            [:mishka_pay, :resync_after],
            "`resync_after` runs as an AshOban trigger: add AshOban to the resource's extensions."
          )

        true ->
          {:ok, dsl}

        error ->
          error
      end
    end

    defp resync(result, _kind, _module, _off), do: result

    # sobelow_skip ["DOS.ModuleConcat"]
    defp listener({:ok, dsl}, true, kind, module) do
      listeners =
        for {name, using} <- Kinds.listeners(kind), do: {Module.concat(module, name), using}

      dsl =
        dsl
        |> Transformer.persist(
          :mishka_pay_listener,
          listeners |> List.first({nil, nil}) |> elem(0)
        )
        |> Transformer.persist(:mishka_pay_listeners, Enum.map(listeners, &elem(&1, 0)))

      {:ok,
       Enum.reduce(listeners, dsl, fn {listener, using}, dsl ->
         doc =
           "Keeps `#{inspect(module)}` current from the webhooks Mishka Pay checked (`#{inspect(using)}`)."

         Transformer.eval(
           dsl,
           [],
           quote do
             defmodule unquote(listener) do
               @moduledoc unquote(doc)
               use unquote(using), resource: unquote(module), kind: unquote(kind)
             end
           end
         )
       end)}
    end

    defp listener(result, _listen?, _kind, _module), do: result

    defp each(dsl, items, add), do: Enum.reduce(items, dsl, &add.(&2, &1))

    defp names(actions), do: Enum.map_join(actions, ", ", &inspect/1)

    defp error(module, path, message),
      do: {:error, DslError.exception(module: module, path: path, message: String.trim(message))}
  end
end
