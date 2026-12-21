# SPDX-FileCopyrightText: 2026 Mishka Group contributors <https://github.com/mishka-group/mishka_pay/graphs/contributors>
#
# SPDX-License-Identifier: Apache-2.0

defmodule MishkaPay.Providers.Offline.Ledger do
  @moduledoc """
  One payment taken by hand and every movement of its money, with the rules they follow. Pure: no
  database and no event here; `MishkaPay.Providers.Offline` runs these inside its store's lock.

  `:movements` are what people did, oldest first, each a map that never changes once written:
  `"kind"` (`"received"`, `"refunded"` or `"canceled"`), `"amount"`, `"reference"`, `"reason"`,
  `"by"`, `"note"` and `"at"`. What was received, what went back and the status are counted from
  them every time, so they cannot disagree.

    * Waiting (`:pending`) until everything is received; then `:paid`.
    * Once money went back it takes no more: `:partially_refunded`, then `:refunded` when all of
      what was received is back, also when only a part had been received.
    * `:canceled` only while nothing was received: money that came in is given back with a refund.
  """

  alias MishkaPay.{Checkout, Errors, Event, Messages, MoneyReceived, Payment, Price}
  alias MishkaPay.{ProviderKit, Refund}

  @provider "offline"

  @enforce_keys [:id, :request_key, :amount, :opened_at]
  defstruct [
    :id,
    :tenant,
    :request_key,
    :reference,
    :owner,
    :amount,
    :amount_tax,
    :method,
    :description,
    :customer_id,
    :customer_email,
    :customer_name,
    :opened_at,
    metadata: %{},
    items: [],
    movements: [],
    livemode: false
  ]

  @type t :: %__MODULE__{
          id: String.t(),
          tenant: String.t() | nil,
          request_key: String.t(),
          reference: String.t() | nil,
          owner: String.t() | nil,
          amount: Money.t(),
          amount_tax: Money.t() | nil,
          method: String.t() | nil,
          description: String.t() | nil,
          customer_id: String.t() | nil,
          customer_email: String.t() | nil,
          customer_name: String.t() | nil,
          opened_at: DateTime.t(),
          metadata: map(),
          items: [map()],
          movements: [map()],
          livemode: boolean()
        }

  @doc """
  A new payment for `checkout`, with a random id nobody can guess. Its `:request_key` comes from the
  tenant, the reference and what is sold, so the same checkout sent twice has the same key; without
  a reference every one is new.
  """
  @spec open(Checkout.t(), boolean()) :: {:ok, t()} | {:error, Splode.Error.t()}
  def open(%Checkout{} = checkout, livemode) do
    {total, tax} = totals(checkout.items)

    case Money.positive?(total) do
      false ->
        ProviderKit.invalid(:items, Messages.text(:offline_total))

      true ->
        tenant = text(checkout.tenant)
        customer = checkout.customer || %{}

        sold = %{
          reference: checkout.reference,
          owner: checkout.owner,
          amount: total,
          amount_tax: tax,
          method: checkout.payment_methods |> List.wrap() |> List.first(),
          description: checkout.description,
          customer_id: Map.get(customer, :id),
          customer_email: Map.get(customer, :email),
          customer_name: Map.get(customer, :name),
          metadata: checkout.metadata || %{},
          items: Enum.map(checkout.items, &item/1),
          livemode: livemode
        }

        id = "off_" <> random()
        key = ProviderKit.request_key("checkout", tenant, checkout.reference, sold) || id
        made = %{id: id, tenant: tenant, request_key: key, opened_at: DateTime.utc_now()}
        {:ok, struct!(__MODULE__, Map.merge(sold, made))}
    end
  end

  @doc "Whether `id` has the shape of a payment's id."
  @spec id?(term()) :: boolean()
  def id?(id), do: is_binary(id) and Regex.match?(~r/\Aoff_[a-z2-7]{26}\z/, id)

  @doc "The payment's id and the movement's number inside a refund's id, or `:error`."
  @spec refund_id(term()) :: {:ok, String.t(), pos_integer()} | :error
  def refund_id(id) when is_binary(id) do
    case Regex.run(~r/\A(off_[a-z2-7]{26})-([1-9][0-9]{0,5})\z/, id) do
      [_id, payment_id, number] -> {:ok, payment_id, String.to_integer(number)}
      nil -> :error
    end
  end

  def refund_id(_id), do: :error

  @doc """
  The payment with `money` received, and the number of the movement that holds it.

  Counted once: a reference already there, or a payment already received in full, changes nothing
  and answers the movement that was. The same reference with another amount, a part without a
  reference, more than what is owed, another currency, and money for a canceled payment or one that
  was refunded are refused.
  """
  @spec received(t(), MoneyReceived.t()) ::
          {:ok, t(), pos_integer()} | {:error, Splode.Error.t()}
  def received(%__MODULE__{} = ledger, %MoneyReceived{} = money) do
    owed = Money.sub!(ledger.amount, sum(ledger, "received"))

    case {find(ledger, "received", money.reference), Money.zero?(owed)} do
      {{number, movement}, _all?} -> same(ledger, number, movement, money.amount)
      {nil, true} when is_nil(money.reference) -> {:ok, ledger, last(ledger, "received")}
      {nil, _all?} -> take(ledger, money, owed)
    end
  end

  defp take(ledger, money, owed) do
    with :ok <- open_to_money(ledger, owed),
         :ok <- fits(ledger, money, owed) do
      add(ledger, "received", %{
        "amount" => plain(money.amount || owed),
        "reference" => money.reference,
        "by" => money.by,
        "note" => money.note,
        "at" => iso(money.received_at)
      })
    end
  end

  defp open_to_money(ledger, owed) do
    cond do
      canceled?(ledger) -> ProviderKit.invalid(:payment_id, Messages.text(:received_canceled))
      refunded?(ledger) -> ProviderKit.invalid(:payment_id, Messages.text(:received_refunded))
      Money.zero?(owed) -> ProviderKit.invalid(:payment_id, Messages.text(:received_all))
      true -> :ok
    end
  end

  defp fits(_ledger, %MoneyReceived{amount: nil}, _owed), do: :ok

  defp fits(ledger, %MoneyReceived{amount: amount, reference: reference}, owed) do
    currency = ledger.amount.currency

    cond do
      amount.currency != currency ->
        ProviderKit.invalid(:amount, Messages.text(:refund_currency, currency: currency))

      Decimal.gt?(amount.amount, owed.amount) ->
        ProviderKit.invalid(:amount, Messages.text(:received_over))

      is_nil(reference) and Decimal.lt?(amount.amount, owed.amount) ->
        ProviderKit.invalid(:reference, Messages.text(:received_reference))

      true ->
        :ok
    end
  end

  @doc """
  The payment with `refund` given back under the site's rule (`MishkaPay.ProviderKit.refundable/3`),
  and the number of its movement. A reference already there answers the refund that was; with another
  amount it is refused.
  """
  @spec refunded(t(), Refund.t(), map()) ::
          {:ok, t(), pos_integer()} | {:error, Splode.Error.t()}
  def refunded(%__MODULE__{} = ledger, %Refund{} = refund, keys) do
    case find(ledger, "refunded", refund.reference) do
      {number, movement} -> same(ledger, number, movement, refund.amount)
      nil -> give_back(ledger, refund, keys)
    end
  end

  defp give_back(ledger, refund, keys) do
    with {:ok, _key} <- ProviderKit.refund_key(refund, keys),
         {:ok, payment} <- payment(ledger),
         :ok <- ProviderKit.refundable(refund, payment, keys) do
      left = Money.sub!(sum(ledger, "received"), sum(ledger, "refunded"))

      add(ledger, "refunded", %{
        "amount" => plain(refund.amount || left),
        "reference" => refund.reference,
        "reason" => text(refund.reason),
        "by" => refund.by,
        "note" => refund.note,
        "at" => iso(nil)
      })
    end
  end

  @doc """
  The payment canceled, and the number of the movement that says so. Canceling again changes
  nothing; a payment that money was received for is refused.
  """
  @spec canceled(t(), String.t(), String.t() | nil) ::
          {:ok, t(), pos_integer()} | {:error, Splode.Error.t()}
  def canceled(%__MODULE__{} = ledger, by, note) do
    case {canceled?(ledger), Money.zero?(sum(ledger, "received"))} do
      {true, _none} ->
        {:ok, ledger, last(ledger, "canceled")}

      {false, false} ->
        ProviderKit.invalid(:payment_id, Messages.text(:cancel_received))

      {false, true} ->
        add(ledger, "canceled", %{"by" => by, "note" => note, "at" => iso(nil)})
    end
  end

  # A reference sent again is the movement it made; with another amount it is another request.
  defp same(ledger, number, movement, amount) do
    case is_nil(amount) or Money.equal?(amount, money(ledger, movement)) do
      true ->
        {:ok, ledger, number}

      false ->
        {:error,
         Errors.Rejected.exception(provider: @provider, status: 409, code: "idempotency_error")}
    end
  end

  defp add(ledger, kind, movement) do
    movement = movement |> Map.reject(&match?({_key, nil}, &1)) |> Map.put("kind", kind)
    movements = ledger.movements ++ [movement]
    {:ok, %{ledger | movements: movements}, length(movements)}
  end

  @doc "The payment's status, from its movements."
  @spec status(t()) :: atom()
  def status(%__MODULE__{} = ledger) do
    received = sum(ledger, "received")

    cond do
      canceled?(ledger) -> :canceled
      refunded?(ledger) and Money.equal?(sum(ledger, "refunded"), received) -> :refunded
      refunded?(ledger) -> :partially_refunded
      Money.equal?(received, ledger.amount) -> :paid
      true -> :pending
    end
  end

  @doc ~s|The money of every movement of `kind` (`"received"` or `"refunded"`) together.|
  @spec sum(t(), String.t()) :: Money.t()
  def sum(%__MODULE__{} = ledger, kind) do
    for {%{"kind" => ^kind} = movement, _number} <- numbered(ledger),
        reduce: Money.new(ledger.amount.currency, 0),
        do: (sum -> Money.add!(sum, money(ledger, movement)))
  end

  @doc "It as a `MishkaPay.Payment`, with what was received and refunded, newest first."
  @spec payment(t()) :: {:ok, Payment.t()} | {:error, Splode.Error.t()}
  def payment(%__MODULE__{} = ledger) do
    %{
      provider: @provider,
      id: ledger.id,
      checkout_id: ledger.id,
      amount: ledger.amount,
      amount_captured: sum(ledger, "received"),
      amount_refunded: sum(ledger, "refunded"),
      status: status(ledger),
      reference: ledger.reference,
      owner: ledger.owner,
      customer_id: ledger.customer_id,
      customer_email: ledger.customer_email,
      customer_name: ledger.customer_name,
      description: ledger.description,
      metadata: ledger.metadata,
      payment_method: ledger.method,
      items: Enum.map(ledger.items, &price(&1, ledger.amount.currency)),
      created_at: ledger.opened_at
    }
    |> Payment.builder()
    |> Errors.from_builder()
    |> with_movements(ledger)
  end

  defp with_movements({:ok, payment}, ledger),
    do: {:ok, %{payment | refunds: refunds(ledger), received: receipts(ledger)}}

  defp with_movements(error, _ledger), do: error

  @doc "Every refund of the payment, newest first."
  @spec refunds(t()) :: [Refund.t()]
  def refunds(%__MODULE__{} = ledger) do
    for {%{"kind" => "refunded"} = movement, number} <- Enum.reverse(numbered(ledger)),
        do: refund(ledger, movement, number)
  end

  @doc "The refund kept as movement `number`, or `nil`."
  @spec refund(t(), pos_integer()) :: Refund.t() | nil
  def refund(%__MODULE__{} = ledger, number),
    do: Enum.find(refunds(ledger), &(&1.id == movement_id(ledger, number)))

  defp refund(ledger, movement, number) do
    %Refund{
      provider: @provider,
      tenant: ledger.tenant,
      payment_id: ledger.id,
      id: movement_id(ledger, number),
      amount: money(ledger, movement),
      reason: reason(movement["reason"]),
      reference: movement["reference"],
      by: movement["by"],
      note: movement["note"],
      status: :succeeded,
      created_at: time(movement["at"])
    }
  end

  defp receipts(ledger) do
    for {%{"kind" => "received"} = movement, number} <- Enum.reverse(numbered(ledger)) do
      %MoneyReceived{
        provider: @provider,
        tenant: ledger.tenant,
        payment_id: ledger.id,
        id: movement_id(ledger, number),
        amount: money(ledger, movement),
        reference: movement["reference"],
        by: movement["by"],
        note: movement["note"],
        received_at: time(movement["at"])
      }
    end
  end

  @doc "It as the checkout that opened it, read back: its status, total and payment."
  @spec checkout(t()) :: Checkout.t()
  def checkout(%__MODULE__{} = ledger) do
    read_back = struct(Checkout, provider: @provider, tenant: ledger.tenant, items: [])
    checkout(ledger, read_back)
  end

  @doc "`checkout` with what the payment made of it: its id, status, payment and total."
  @spec checkout(t(), Checkout.t()) :: Checkout.t()
  def checkout(%__MODULE__{} = ledger, %Checkout{} = checkout) do
    %{
      checkout
      | id: ledger.id,
        payment_id: ledger.id,
        status: checkout_status(status(ledger)),
        reference: ledger.reference,
        owner: ledger.owner,
        amount_total: ledger.amount,
        amount_tax: ledger.amount_tax
    }
  end

  defp checkout_status(:pending), do: :open
  defp checkout_status(:canceled), do: :expired
  defp checkout_status(_paid_or_refunded), do: :complete

  @doc """
  What movement `number` did (`0` is the payment being opened), as the `MishkaPay.Event` a
  provider's webhook would have brought. Its id is always the same for one movement, so an event
  told again is kept once.
  """
  @spec event(t(), non_neg_integer()) :: Event.t()
  def event(%__MODULE__{} = ledger, number) do
    {type, object_type, object_id} = happened(ledger, number)
    now = DateTime.utc_now()

    %Event{
      provider: @provider,
      tenant: ledger.tenant,
      id: "#{ledger.id}.#{number}",
      type: type,
      object_id: object_id,
      object_type: object_type,
      payment_id: ledger.id,
      livemode: ledger.livemode,
      created_at: now,
      received_at: now
    }
  end

  defp happened(ledger, 0), do: {"payment.created", "payment", ledger.id}

  defp happened(ledger, number) do
    movements = Enum.take(ledger.movements, number)

    case {List.last(movements)["kind"], status(%{ledger | movements: movements})} do
      {"refunded", _status} -> {"refund.created", "refund", movement_id(ledger, number)}
      {"canceled", _status} -> {"payment.canceled", "payment", ledger.id}
      {"received", :paid} -> {"payment.paid", "payment", ledger.id}
      {"received", _waiting} -> {"payment.received", "payment", ledger.id}
    end
  end

  defp canceled?(ledger), do: last(ledger, "canceled") > 0
  defp refunded?(ledger), do: last(ledger, "refunded") > 0

  defp numbered(ledger), do: Enum.with_index(ledger.movements, 1)

  defp last(ledger, kind) do
    for {%{"kind" => ^kind}, number} <- numbered(ledger), reduce: 0, do: (_before -> number)
  end

  defp find(_ledger, _kind, nil), do: nil

  defp find(ledger, kind, reference) do
    Enum.find_value(numbered(ledger), fn
      {%{"kind" => ^kind, "reference" => ^reference} = movement, number} -> {number, movement}
      _other -> nil
    end)
  end

  defp movement_id(ledger, number), do: "#{ledger.id}-#{number}"
  defp money(ledger, movement), do: Money.new(ledger.amount.currency, movement["amount"])

  defp totals([%Price{amount: %Money{currency: currency}} | _rest] = items) do
    none = {Money.new(currency, 0), Money.new(currency, 0)}

    {before_tax, tax} =
      Enum.reduce(items, none, fn %Price{quantity: quantity} = price, {sum, taxes} ->
        {unit, tax} = ProviderKit.line_tax(price)

        {add_times(sum, unit, quantity), add_times(taxes, tax || 0, quantity)}
      end)

    taxed? = Enum.any?(items, &(not is_nil(&1.tax_percentage)))
    {Money.add!(before_tax, tax), if(taxed?, do: tax)}
  end

  defp add_times(%Money{currency: currency} = sum, unit, quantity),
    do: Money.add!(sum, Money.new(currency, Decimal.mult(unit, quantity)))

  defp item(%Price{} = price) do
    %{
      "name" => price.name,
      "amount" => plain(price.amount),
      "quantity" => price.quantity,
      "product_id" => price.product_id,
      "tax_code" => price.tax_code,
      "tax_percentage" =>
        price.tax_percentage && Decimal.to_string(price.tax_percentage, :normal),
      "tax_behavior" => text(price.tax_behavior),
      "metadata" => price.metadata
    }
    |> Map.reject(fn {_key, value} -> value in [nil, %{}] end)
  end

  defp price(item, currency) do
    %{
      name: item["name"],
      amount: Money.new(currency, item["amount"]),
      quantity: item["quantity"],
      product_id: item["product_id"],
      tax_code: item["tax_code"],
      tax_percentage: item["tax_percentage"],
      tax_behavior: item["tax_behavior"],
      metadata: item["metadata"]
    }
    |> Map.reject(fn {_key, value} -> is_nil(value) end)
  end

  defp plain(%Money{amount: amount}), do: Decimal.to_string(amount, :normal)

  defp iso(%DateTime{} = at), do: DateTime.to_iso8601(at)
  defp iso(nil), do: iso(DateTime.utc_now())

  defp time(text) do
    {:ok, at, _offset} = DateTime.from_iso8601(text)
    at
  end

  @reasons Map.new(~w(requested_by_customer duplicate fraudulent)a, &{Atom.to_string(&1), &1})

  defp reason(text), do: Map.get(@reasons, text)

  @doc "A tenant or a choice as the text it is kept as; `nil` stays `nil`."
  @spec text(term()) :: String.t() | nil
  def text(nil), do: nil
  def text(value), do: to_string(value)

  defp random,
    do: 16 |> :crypto.strong_rand_bytes() |> Base.encode32(case: :lower, padding: false)
end
