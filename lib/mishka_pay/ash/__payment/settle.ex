# SPDX-FileCopyrightText: 2026 Mishka Group contributors <https://github.com/mishka-group/mishka_pay/graphs/contributors>
#
# SPDX-License-Identifier: Apache-2.0

if Code.ensure_loaded?(Ash) do
  defmodule MishkaPay.Ash.Payment.Settle do
    @moduledoc """
    The `:mark_paid` and `:cancel` actions of the `:payment` kind (`MishkaPay.Ash.Resource`): a
    person records money taken for a payment that is not paid online (`MishkaPay.mark_paid/1`), or
    ends one (`MishkaPay.cancel_payment/4`), before the transaction starts; the row is then written as
    the provider answered and `mishka_pay:payment:changed` fires. `by/2` is who did it; a provider
    whose payments a person settles refuses when it is nobody.
    """

    use Ash.Resource.Change

    alias MishkaPay.Ash.Payment.Sync

    @impl true
    def change(changeset, opts, context) do
      by = by(changeset, context)
      operation = Keyword.fetch!(opts, :operation)
      MishkaPay.Ash.provider_change(changeset, opts, &settle(&1, operation, by), &Sync.announce/2)
    end

    @doc """
    Who runs the action: the actor's `:id`, so nobody signs with another's name, else the `:by`
    argument of a call without an actor, else `nil`.
    """
    @spec by(Ash.Changeset.t(), Ash.Resource.Change.Context.t()) :: String.t() | nil
    def by(changeset, context) do
      case context.actor do
        %{id: id} when not is_nil(id) -> to_string(id)
        _nobody -> Ash.Changeset.get_argument(changeset, :by)
      end
    end

    defp settle(%{data: row} = changeset, operation, by) do
      case ask(operation, row, changeset, by) do
        {:ok, payment} ->
          changeset
          |> Ash.Changeset.force_change_attributes(Sync.attributes(payment, row.tenant))
          |> Ash.Changeset.put_context(:mishka_pay_payment, payment)

        {:error, error} ->
          Ash.Changeset.add_error(changeset, MishkaPay.Ash.to_ash_error(error))
      end
    end

    defp ask(:cancel, row, changeset, by) do
      opts = [by: by, note: Ash.Changeset.get_argument(changeset, :note)]
      MishkaPay.cancel_payment(row.provider, row.provider_id, row.tenant, opts)
    end

    defp ask(:mark_paid, row, changeset, by) do
      [:amount, :reference, :note, :received_at]
      |> Map.new(&{&1, Ash.Changeset.get_argument(changeset, &1)})
      |> Map.reject(fn {_name, value} -> is_nil(value) end)
      |> Map.merge(%{provider: row.provider, tenant: row.tenant, payment_id: row.provider_id})
      |> then(&if(by, do: Map.put(&1, :by, by), else: &1))
      |> MishkaPay.mark_paid()
    end
  end
end
