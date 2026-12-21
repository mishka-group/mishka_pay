# SPDX-FileCopyrightText: 2026 Mishka Group contributors <https://github.com/mishka-group/mishka_pay/graphs/contributors>
#
# SPDX-License-Identifier: Apache-2.0

if Code.ensure_loaded?(Ash) do
  defmodule MishkaPay.Ash.Offline.Store do
    @moduledoc """
    What makes a resource of kind `:offline_payment` a `MishkaPay.Providers.Offline.Store`: its rows
    read as `MishkaPay.Providers.Offline.Ledger`s, and each change made under a row lock
    (`SELECT ... FOR UPDATE`) in one transaction, so two people who settle one payment at the same
    time are taken one after the other.

    `MishkaPay.Ash.Resource` defines the store's functions on the resource, each calling the one here
    with the resource. They run without the host's policies: who may settle a payment is decided
    where the call starts, on the `:payment` kind's actions.
    """

    require Ash.Query

    alias MishkaPay.Ash.Tenant
    alias MishkaPay.Errors
    alias MishkaPay.Providers.Offline.Ledger

    @same [
      :tenant,
      :request_key,
      :reference,
      :owner,
      :method,
      :description,
      :customer_id,
      :customer_email,
      :customer_name,
      :metadata,
      :items,
      :movements,
      :livemode,
      :opened_at
    ]

    @doc false
    def open(resource, %Ledger{} = ledger) do
      opts = Tenant.opts(resource, ledger.tenant)

      with {:ok, _new_or_kept} <-
             resource
             |> Ash.Changeset.new()
             |> Ash.Changeset.set_context(%{mishka_pay_ledger: ledger})
             |> Ash.Changeset.for_create(:open, %{tenant: ledger.tenant}, opts)
             |> Ash.create(),
           {:ok, row} <-
             resource
             |> of_tenant(ledger.tenant)
             |> Ash.Query.filter(request_key == ^ledger.request_key)
             |> Ash.read_one([not_found_error?: true] ++ opts) do
        {:ok, ledger(row)}
      else
        {:error, error} -> unkept(error)
      end
    end

    @doc false
    def fetch(resource, tenant, payment_id) do
      case row(resource, tenant, payment_id) do
        {:ok, nil} -> {:ok, nil}
        {:ok, row} -> {:ok, ledger(row)}
        {:error, error} -> unkept(error)
      end
    end

    @doc false
    def change(resource, tenant, payment_id, change) do
      changed =
        Ash.transact(resource, fn ->
          case row(resource, tenant, payment_id, &Ash.Query.lock(&1, :for_update)) do
            {:ok, nil} -> nil
            {:ok, row} -> written(resource, tenant, row, change.(ledger(row)))
            {:error, error} -> unkept(error)
          end
        end)

      case changed do
        {:ok, {:refused, error}} -> {:error, error}
        {:ok, {ledger, number}} -> {:ok, ledger, number}
        {:ok, nil} -> {:ok, nil}
        {:error, error} -> {:error, Errors.to_error(error)}
      end
    end

    # A refusal wrote nothing, so it is no error to the transaction: one of the caller's own goes on.
    defp written(_resource, _tenant, _row, {:error, error}), do: {:refused, error}

    defp written(resource, tenant, row, {:ok, ledger, number}) do
      case ledger == ledger(row) do
        true ->
          {ledger, number}

        false ->
          row
          |> Ash.Changeset.new()
          |> Ash.Changeset.set_context(%{mishka_pay_ledger: ledger})
          |> Ash.Changeset.for_update(:write, %{}, Tenant.opts(resource, tenant))
          |> Ash.update()
          |> case do
            {:ok, _row} -> {ledger, number}
            {:error, error} -> unkept(error)
          end
      end
    end

    defp row(resource, tenant, payment_id, also \\ & &1) do
      resource
      |> of_tenant(tenant)
      |> Ash.Query.filter(payment_id == ^payment_id)
      |> also.()
      |> Ash.read_one(Tenant.opts(resource, tenant))
    end

    defp of_tenant(resource, nil), do: Ash.Query.filter(resource, is_nil(tenant))
    defp of_tenant(resource, tenant), do: Ash.Query.filter(resource, tenant == ^tenant)

    @doc "What a row keeps of `ledger`, by its attributes."
    @spec attributes(Ledger.t()) :: map()
    def attributes(%Ledger{} = ledger) do
      ledger
      |> Map.take(@same)
      |> Map.merge(%{
        payment_id: ledger.id,
        status: Ledger.status(ledger),
        amount: ledger.amount.amount,
        amount_tax: ledger.amount_tax && ledger.amount_tax.amount,
        amount_received: Ledger.sum(ledger, "received").amount,
        amount_refunded: Ledger.sum(ledger, "refunded").amount,
        currency: to_string(ledger.amount.currency)
      })
    end

    defp ledger(row) do
      row
      |> Map.take(@same)
      |> Map.merge(%{
        id: row.payment_id,
        amount: Money.new(row.currency, row.amount),
        amount_tax: row.amount_tax && Money.new(row.currency, row.amount_tax)
      })
      |> then(&struct!(Ledger, &1))
    end

    # The words of a database error stay out of what a caller shows.
    defp unkept(error), do: {:error, Errors.to_error(error)}

    defmodule Write do
      @moduledoc """
      Writes the ledger `MishkaPay.Ash.Offline.Store` put in the changeset into the row. An action
      run without one, from outside the store, is refused.
      """

      use Ash.Resource.Change

      alias MishkaPay.Ash.Offline.Store

      @impl true
      def change(
            %{context: %{mishka_pay_ledger: %Ledger{} = ledger}} = changeset,
            _opts,
            _context
          ),
          do: Ash.Changeset.force_change_attributes(changeset, Store.attributes(ledger))

      def change(changeset, _opts, _context) do
        Ash.Changeset.add_error(
          changeset,
          Ash.Error.Changes.InvalidChanges.exception(
            message: MishkaPay.Messages.text(:offline_write)
          )
        )
      end
    end
  end
end
