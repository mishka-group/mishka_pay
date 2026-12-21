# SPDX-FileCopyrightText: 2026 Mishka Group contributors <https://github.com/mishka-group/mishka_pay/graphs/contributors>
#
# SPDX-License-Identifier: Apache-2.0

defmodule MishkaPay.ProviderKit do
  @moduledoc """
  What every provider adapter needs the same way, so each one keeps the same rules: idempotency
  keys from a caller's own ids, the site's refund rule (`MishkaPay.Credentials`, `:refunds`), and
  an `:invalid` error on a field, a checkout's options a provider cannot honour, and the tax a line
  carries. Stripe and PayPal use it; a provider a project writes can too.
  """

  alias MishkaPay.{Checkout, Errors, Messages, Payment, Price, Refund}

  @doc """
  The idempotency key of `operation` for `material` (a reference, or anything that names one
  request) and `tenant`: the same inputs always give the same key, so a request sent again is the
  same request at the provider. `nil` material gives `nil`: no key.
  """
  @spec idempotency_key(String.t(), term(), term()) :: String.t() | nil
  def idempotency_key(_operation, _tenant, nil), do: nil

  def idempotency_key(operation, tenant, material) do
    digest = :crypto.hash(:sha256, :erlang.term_to_binary({tenant, material}))
    "mishka_pay-#{operation}-" <> Base.url_encode64(digest, padding: false)
  end

  @doc """
  The idempotency key of a request named by `reference` whose body is `params`: the same reference
  with the same params gives the same key, so a request sent twice (a double click, a retry after a
  lost answer) is one request at the provider; the same reference with other params (another
  customer after the provider refused the first) gives another key, so the provider takes it as a
  new request instead of refusing it as a reused key. `nil` reference gives `nil`: no key.
  """
  @spec request_key(String.t(), term(), term(), term()) :: String.t() | nil
  def request_key(_operation, _tenant, nil, _params), do: nil

  def request_key(operation, tenant, reference, params) do
    body = :crypto.hash(:sha256, :erlang.term_to_binary(params, [:deterministic]))
    idempotency_key(operation, tenant, {reference, body})
  end

  @doc """
  The idempotency key of a refund under the site's rule: a site that refunds once has one refund
  per payment, so the payment names it; one that refunds many times names each refund by its
  `:reference`, which it then needs.
  """
  @spec refund_key(Refund.t(), map()) :: {:ok, String.t()} | {:error, Splode.Error.t()}
  def refund_key(refund, %{refunds: :once}),
    do: {:ok, idempotency_key("refund", refund.tenant, refund.payment_id)}

  def refund_key(%Refund{reference: nil}, _many),
    do: invalid(:reference, Messages.text(:refund_reference))

  def refund_key(refund, _many),
    do: {:ok, idempotency_key("refund", refund.tenant, {refund.payment_id, refund.reference})}

  @doc """
  Whether `refund` may go to the provider for `payment` as it is now: refused when the site
  refunds once and the payment has a refund, when nothing is left, or when a part refund is in
  another currency or over what is left. What is left counts from what the provider took, a part
  when a held payment was captured in part.
  """
  @spec refundable(Refund.t(), Payment.t(), map()) :: :ok | {:error, Splode.Error.t()}
  def refundable(%Refund{amount: amount}, %Payment{} = payment, keys) do
    refunded = payment.amount_refunded || Money.new(payment.amount.currency, 0)
    left = Decimal.sub(taken(payment).amount, refunded.amount)

    cond do
      keys.refunds == :once and Money.positive?(refunded) ->
        invalid(:payment_id, Messages.text(:refund_once))

      not Decimal.positive?(left) ->
        invalid(:payment_id, Messages.text(:refund_nothing_left))

      is_nil(amount) ->
        :ok

      amount.currency != payment.amount.currency ->
        invalid(:amount, Messages.text(:refund_currency, currency: payment.amount.currency))

      Decimal.gt?(amount.amount, left) ->
        invalid(:amount, Messages.text(:refund_left))

      true ->
        :ok
    end
  end

  defp taken(%Payment{amount_captured: %Money{} = captured}), do: captured
  defp taken(%Payment{amount: amount}), do: amount

  @doc """
  Refuses a one-time `checkout` that asks `provider` (its id) for what it cannot do, never leaves
  it out: an option of `options` (a checkout's field and how the error names it) that is set, a
  price by the provider's own id, tax rates, and a tax behavior on a line with no `:tax_percentage`.
  For a provider that sells the caller's own prices and counts no tax itself.
  """
  @spec refuse_options(String.t(), Checkout.t(), keyword(String.t())) ::
          :ok | {:error, Splode.Error.t()}
  def refuse_options(provider, %Checkout{items: items} = checkout, options) do
    case Enum.find(options, fn {field, _label} -> set?(Map.get(checkout, field)) end) do
      nil -> refuse_lines(provider, items)
      {_field, label} -> unsupported(provider, "checkout with #{label}")
    end
  end

  defp refuse_lines(provider, items) do
    cond do
      Enum.any?(items, &(not is_nil(&1.tax_behavior) and is_nil(&1.tax_percentage))) ->
        unsupported(provider, "checkout with a tax behavior")

      Enum.any?(items, &set?(&1.tax_rate_ids)) ->
        unsupported(provider, "checkout with tax rates")

      Enum.any?(items, &is_binary(&1.id)) ->
        unsupported(provider, "checkout by a provider price id")

      true ->
        :ok
    end
  end

  defp set?(value), do: value not in [nil, false, []]

  defp unsupported(provider, operation),
    do: {:error, Errors.Unsupported.exception(provider: provider, operation: operation)}

  @doc """
  One unit of a line whose price carries the seller's own tax (`:tax_percentage`): the amount
  before tax and the tax on it, each rounded to the currency; no tax (`nil`) for a line without a
  percentage. An `:inclusive` price holds its tax, any other has it on top.
  """
  @spec line_tax(Price.t()) :: {Decimal.t(), Decimal.t() | nil}
  def line_tax(%Price{tax_percentage: nil, amount: amount}), do: {amount.amount, nil}

  def line_tax(%Price{tax_percentage: percentage, amount: amount} = price) do
    rate = Decimal.div(percentage, 100)

    case price.tax_behavior do
      :inclusive ->
        unit = amount.amount |> Decimal.div(Decimal.add(1, rate)) |> rounded(amount.currency)
        {unit, Decimal.sub(amount.amount, unit)}

      _exclusive ->
        {amount.amount, amount.amount |> Decimal.mult(rate) |> rounded(amount.currency)}
    end
  end

  @doc "`amount` rounded to the decimal places `currency` has."
  @spec rounded(Decimal.t(), atom()) :: Decimal.t()
  def rounded(amount, currency) do
    {_currency, _minor, exponent, _remainder} =
      currency |> Money.new(amount) |> Money.to_integer_exp()

    Decimal.round(amount, -exponent)
  end

  @doc "An `:invalid` class error on `field` with `message`, as a builder error would be."
  @spec invalid(atom(), String.t()) :: {:error, Splode.Error.t()}
  def invalid(field, message),
    do: Errors.from_builder({:error, [%{field: field, action: :provider, message: message}]})
end
