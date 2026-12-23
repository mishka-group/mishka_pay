# SPDX-FileCopyrightText: 2026 Mishka Group contributors <https://github.com/mishka-group/mishka_pay/graphs/contributors>
#
# SPDX-License-Identifier: Apache-2.0

if Code.ensure_loaded?(Ash) do
  defmodule MishkaPay.Ash.Inbox.Changes do
    @moduledoc """
    Makes a module the `mishka_pay:event:process` listener that announces the changes no resource
    keeps a row for: a refund (`mishka_pay:refund:changed`) and a payout
    (`mishka_pay:payout:changed`), each read again from its provider:

        defmodule MyApp.Pay.InboxChanges do
          use MishkaPay.Ash.Inbox.Changes, resource: MyApp.Pay.WebhookEvent
        end

    `MishkaPay.Ash.Resource` makes one for each inbox that listens, as
    `<Resource>.MishkaPayChangesListener`, and `MishkaPay.Ash.listeners/1` lists it. It runs after the
    payment's own listener (priority 60), so the payment's row already counts the refund, and gives
    that row as the change's `:record`. Nothing is read while no plugin listens to the change, or
    with `announce? false` on the inbox.

    A refund or payout the provider does not know, and one of another account than the tenant's keys
    act for, is left alone. Any other failed read fails the event, so the inbox tries it again; a
    listener that fails does not.
    """

    require Ash.Query

    alias MishkaPay.Ash.Resource.Info
    alias MishkaPay.{Credentials, Errors, Event, Events, Provider}
    alias MishkaPay.Helpers.Plugins

    @doc false
    defmacro __using__(opts) do
      resource = Keyword.fetch!(opts, :resource)
      priority = Keyword.get(opts, :priority, 60)

      quote do
        use MishkaInstaller.Event.Hook,
          event: unquote(MishkaPay.Events.event_process()),
          initial: %{priority: unquote(priority)}

        @impl true
        def call(
              %{event: %MishkaPay.Event{object_type: type, object_id: id}, failed: nil} = state
            )
            when type in ["refund", "payout"] and is_binary(id),
            do: {:reply, MishkaPay.Ash.Inbox.Changes.announce(unquote(resource), state)}

        def call(state), do: {:reply, state}
      end
    end

    @doc false
    def announce(resource, %{event: event} = state) do
      kind = kind(event)

      with true <- Info.mishka_pay_announce?(resource) and heard?(kind),
           {:ok, object} <- read(kind, event) do
        changed(kind, %{object | tenant: event.tenant}, record(kind, resource, object, event))
        state
      else
        {:error, error} -> %{state | failed: MishkaPay.Ash.message(error)}
        _nobody_or_not_ours -> state
      end
    end

    @doc false
    # Fires `mishka_pay:<kind>:changed`. What a listener answers changes nothing: it already happened.
    def changed(kind, object, record) do
      _answer =
        Plugins.call(Events.changed(kind), %{kind => object, :record => record}, wait(kind))

      :ok
    end

    defp wait(:refund), do: Application.get_env(:mishka_pay, :refund_changed_timeout, 5_000)
    defp wait(:payout), do: Application.get_env(:mishka_pay, :payout_changed_timeout, 5_000)

    defp kind(%Event{object_type: "refund"}), do: :refund
    defp kind(%Event{object_type: "payout"}), do: :payout

    defp heard?(kind),
      do: :event |> MishkaInstaller.Event.Event.get(Events.changed(kind)) |> List.wrap() != []

    defp read(kind, event) do
      with {:ok, %{account_id: account}} <- Credentials.fetch(event.provider, event.tenant),
           true <- event.account in [nil, account],
           {:ok, object} <- object(kind, event) do
        {:ok, object}
      else
        {:error, %Errors.Rejected{code: "resource_missing"}} -> :unknown
        {:error, %Errors.Unsupported{}} -> :unknown
        other -> other
      end
    end

    defp object(:payout, event),
      do: MishkaPay.fetch_payout(event.provider, event.object_id, event.tenant)

    # A provider that cannot read one refund brings every refund with its payment.
    defp object(:refund, event) do
      case Provider.capable(event.provider, :refund_read) do
        {:ok, _provider} ->
          MishkaPay.fetch_refund(event.provider, event.object_id, event.tenant)

        {:error, _cannot} when is_binary(event.payment_id) ->
          event.provider
          |> MishkaPay.fetch_payment(event.payment_id, event.tenant)
          |> refund_of(event.object_id)

        {:error, _cannot} ->
          :unknown
      end
    end

    defp refund_of({:ok, %{refunds: refunds}}, id) do
      case Enum.find(refunds, &(&1.id == id)) do
        nil -> :unknown
        refund -> {:ok, refund}
      end
    end

    defp refund_of(error, _id), do: error

    defp record(:payout, _resource, _payout, _event), do: nil

    # The payment's row, in the inbox's own domain.
    defp record(:refund, resource, refund, event) do
      resource
      |> Ash.Resource.Info.domain()
      |> Ash.Domain.Info.resources()
      |> Enum.filter(&payments?(&1, event.tenant))
      |> Enum.find_value(&row(&1, event, event.payment_id || refund.payment_id))
    end

    defp payments?(resource, tenant) do
      MishkaPay.Ash.Resource in Spark.extensions(resource) and
        Info.mishka_pay_kind(resource) == {:ok, :payment} and
        (is_nil(Ash.Resource.Info.multitenancy_strategy(resource)) or not is_nil(tenant))
    end

    defp row(resource, event, payment_id) do
      resource
      |> Ash.Query.filter(provider == ^event.provider and provider_id == ^payment_id)
      |> Ash.read_one(MishkaPay.Ash.Tenant.opts(resource, event.tenant))
      |> case do
        {:ok, row} -> row
        {:error, _unreadable} -> nil
      end
    end
  end
end
