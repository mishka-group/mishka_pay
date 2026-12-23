# SPDX-FileCopyrightText: 2026 Mishka Group contributors <https://github.com/mishka-group/mishka_pay/graphs/contributors>
#
# SPDX-License-Identifier: Apache-2.0

defmodule MishkaPay.Providers.Offline.Store do
  @moduledoc """
  Where `MishkaPay.Providers.Offline` keeps its payments: no provider on the network has them, so
  the host's own database is the source of truth. A project with Ash uses a resource of kind
  `:offline_payment` (`MishkaPay.Ash.Resource`), which is a store; another one writes a module with
  these callbacks.

  Every rule of the money (what is still owed, counted once, how much may go back) is
  `MishkaPay.Providers.Offline.Ledger`'s, run inside `c:change_payment/3`. The store keeps one
  promise: **two changes of one payment never run at the same time**, each sees what the one before
  it wrote. Hold a row lock (`SELECT ... FOR UPDATE`) around the read, `change` and the write.

  Keep every field of the struct as it is; `:movements`, `:items` and `:metadata` are plain JSON.
  The tenant is text or `nil`, and a payment of another tenant, or of none, is never found.
  """

  alias MishkaPay.Providers.Offline.Ledger

  @typedoc "A rule of the ledger: the payment after, and the number of the movement it made or found."
  @type change :: (Ledger.t() ->
                     {:ok, Ledger.t(), non_neg_integer()} | {:error, Splode.Error.t()})

  @doc """
  Keeps a new payment, or answers the one this tenant already has under the same `:request_key`,
  unchanged, so a checkout sent twice is one payment.
  """
  @callback open_payment(Ledger.t()) :: {:ok, Ledger.t()} | {:error, Splode.Error.t()}

  @doc "The tenant's payment by its `:id`, or `nil`."
  @callback fetch_payment(tenant :: String.t() | nil, payment_id :: String.t()) ::
              {:ok, Ledger.t() | nil} | {:error, Splode.Error.t()}

  @doc """
  Reads the tenant's payment, runs `change` on it and keeps what it answers, one change of a
  payment at a time. Answers what `change` answered: an error too, with nothing written. `{:ok, nil}`
  when the tenant has no such payment.
  """
  @callback change_payment(tenant :: String.t() | nil, payment_id :: String.t(), change()) ::
              {:ok, Ledger.t(), non_neg_integer()} | {:ok, nil} | {:error, Splode.Error.t()}

  @doc "Whether `module` is loaded and has every callback of a store."
  @spec store?(term()) :: boolean()
  def store?(module) when is_atom(module) and not is_nil(module) do
    Code.ensure_loaded?(module) and
      Enum.all?(__MODULE__.behaviour_info(:callbacks), fn {name, arity} ->
        function_exported?(module, name, arity)
      end)
  end

  def store?(_other), do: false
end
