# SPDX-FileCopyrightText: 2026 Mishka Group contributors <https://github.com/mishka-group/mishka_pay/graphs/contributors>
#
# SPDX-License-Identifier: Apache-2.0

if Code.ensure_loaded?(Ash) do
  defmodule MishkaPay.Ash.Inbox.Listener do
    @moduledoc """
    Makes a module the `mishka_pay:webhook:received` listener that stores each checked event in an
    inbox resource (the `:inbox` kind of `MishkaPay.Ash.Resource`):

        defmodule MyApp.Pay.Inbox do
          use MishkaPay.Ash.Inbox.Listener, resource: MyApp.Pay.WebhookEvent
        end

    `MishkaPay.Ash.Resource` makes one for each resource that listens (`listen? true`), as
    `<Resource>.MishkaPayListener`; write one by hand with `listen? false`, such as to give it
    another `:priority`. Supervise it like any plugin. It answers the webhook as soon as the
    event is stored, so the provider gets its 200 at once; an event it cannot store is answered
    as failed, so the provider sends it again. `:priority` places it among the other listeners
    (50 by default).
    """

    @doc false
    defmacro __using__(opts) do
      resource = Keyword.fetch!(opts, :resource)
      priority = Keyword.get(opts, :priority, 50)

      quote do
        use MishkaInstaller.Event.Hook,
          event: unquote(MishkaPay.Events.webhook_received()),
          initial: %{priority: unquote(priority)}

        @impl true
        def call(%{event: %MishkaPay.Event{} = event, failed: nil} = state),
          do: {:reply, MishkaPay.Ash.Inbox.Listener.store(unquote(resource), event, state)}

        def call(state), do: {:reply, state}
      end
    end

    require Ash.Query

    @doc """
    The query of the row `event` is kept in: its owner's, or one its tenant has kept under another
    owner, from before a webhook secret was replaced or before rows had an owner.
    """
    @spec row(module(), MishkaPay.Event.t()) :: Ash.Query.t()
    def row(resource, event) do
      owner = owner(event)
      named = Ash.Query.filter(resource, provider == ^event.provider and event_id == ^event.id)

      case text(event.tenant) do
        nil -> Ash.Query.filter(named, keys_owner == ^owner or is_nil(tenant))
        tenant -> Ash.Query.filter(named, keys_owner == ^owner or tenant == ^tenant)
      end
    end

    @doc false
    def store(resource, event, state) do
      owner = owner(event)

      kept_under_another =
        resource
        |> row(event)
        |> Ash.Query.filter(is_nil(keys_owner) or keys_owner != ^owner)
        |> Ash.exists(authorize?: false)

      case kept_under_another do
        {:ok, true} -> state
        {:ok, false} -> keep(resource, event, owner, state)
        {:error, error} -> %{state | failed: MishkaPay.Ash.message(error)}
      end
    end

    defp owner(%MishkaPay.Event{keys_owner: nil, tenant: tenant}),
      do: MishkaPay.Credentials.owner_named(tenant)

    defp owner(%MishkaPay.Event{keys_owner: owner}), do: owner

    defp text(nil), do: nil
    defp text(tenant), do: to_string(tenant)

    defp keep(resource, event, owner, state) do
      attrs = %{
        provider: event.provider,
        tenant: text(event.tenant),
        keys_owner: owner,
        event_id: event.id,
        type: event.type,
        object_id: event.object_id,
        object_type: event.object_type,
        payment_id: event.payment_id,
        subscription_id: event.subscription_id,
        dispute_id: event.dispute_id,
        customer_id: event.customer_id,
        livemode: event.livemode,
        account: event.account,
        provider_created_at: event.created_at,
        received_at: event.received_at
      }

      case Ash.create(resource, attrs, action: :receive, authorize?: false) do
        {:ok, _stored} -> state
        {:error, error} -> %{state | failed: MishkaPay.Ash.message(error)}
      end
    end
  end
end
