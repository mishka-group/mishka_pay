# SPDX-FileCopyrightText: 2026 Mishka Group contributors <https://github.com/mishka-group/mishka_pay/graphs/contributors>
#
# SPDX-License-Identifier: Apache-2.0

defmodule MishkaPay.Providers.Offline do
  @moduledoc """
  Payment not made by card online, as a provider: cash on delivery, a bank transfer, paid at
  pickup. The payment waits, and a person of the shop marks it paid, cancels it or gives money back.
  A mishka_installer plugin like Stripe and PayPal, with the same calls, statuses, idempotency and
  events. It asks nothing of the network and needs no key.

      children = [MishkaPay.Providers.Offline]

  ## Setup

  No provider on the network holds these payments, so the host's database does: a
  `MishkaPay.Providers.Offline.Store`. With Ash it is a resource of kind `:offline_payment`:

      defmodule MyApp.Pay.OfflinePayment do
        use Ash.Resource, domain: MyApp.Pay, data_layer: AshPostgres.DataLayer,
          extensions: [MishkaPay.Ash.Resource]

        mishka_pay do
          kind :offline_payment
        end
      end

      config :mishka_pay, MishkaPay.Providers.Offline, store: MyApp.Pay.OfflinePayment

  A site takes such payments when its keys plugin answers a map for `"offline"`, an empty one too;
  `nil` leaves it off for that site. The map may set `:refunds` (`:once` or `:many`), `:mode`
  (`:test` marks the payments as tests, the default; say `:live` on a live site) and
  `extra: %{store: MyApp.Pay.OfflinePayment}`, the store of that site alone:

      def credentials("offline", site_id), do: if(pays_offline?(site_id), do: %{mode: :live})

  ## How a payment goes

    * `MishkaPay.checkout/1` opens it for the items' total, with the tax a line carries
      (`:tax_percentage`) as on a PayPal Order. `payment_methods: ["cash_on_delivery"]` names the way
      the buyer picked (`"bank_transfer"`, `"pay_at_pickup"`, or a name of your own), read back as
      the payment's `:payment_method`. There is no page to pay on: the checkout's `:url` is the
      `:success_url` itself, with the checkout's id in it as Stripe puts it (in place of
      `{CHECKOUT_SESSION_ID}`, else as `checkout_id`). Say "waiting for your payment" there.
    * The checkout's id and the payment's are one, random and long (`off_...`). Whoever has it can
      only read, as with any provider. The checkout is `:open` and the payment `:pending` until
      everything is received.
    * `MishkaPay.mark_paid/1` records money a person took, all of it or a part, with who and when.
      Marking it twice counts once.
    * `MishkaPay.cancel_payment/4` ends one nothing was received for; it needs `by:`.
    * `MishkaPay.refund/1` records money a person gave back, whole or in part, as often as the site
      allows; it needs `:by`. Refunding moves no money: the person does.

  Those three are plain functions, and actions of the `:payment` kind under the host's own
  policies. No webhook reaches them: this provider has no `:webhook`, so a request to
  `/pay/webhooks/offline` is answered 404. Never call one from a page a buyer can open.

  ## Events

  Each change is announced as a provider's webhook would (`MishkaPay.Webhook.deliver/1`), so the
  inbox, the payment's row and `mishka_pay:payment:changed` work as for Stripe: `payment.created`,
  `payment.received` (a part), `payment.paid`, `payment.canceled` and `refund.created`. A listener
  that cannot take one never undoes the change: it is logged, `[:mishka_pay, :offline, :event_failed]`
  is emitted with the `:provider`, `:tenant`, `:type` and `:id`, and the same call sent again
  announces it again under the same id. Call it outside a database transaction of your own: the
  listeners read the payment on their own connection.

  ## What it refuses

  Whatever only a provider's page or books can do: discounts and promotion codes, automatic tax and
  tax rates, a price by a provider's id, an expiry, an invoice, questions to the buyer, selling as
  the merchant of record. Take a discount off the items' amounts before.
  """

  use MishkaPay.Provider,
    id: "offline",
    label: "Offline payment",
    capabilities: [:checkout, :refund, :refund_read, :by_hand]

  require Logger

  alias MishkaPay.{Checkout, Errors, Messages, MoneyReceived, Page, ProviderKit, Refund, Webhook}
  alias MishkaPay.Providers.Offline.{Ledger, Store}

  @options [
    merchant_of_record: "merchant of record",
    discounts: "discounts",
    allow_promotion_codes: "promotion codes",
    automatic_tax: "automatic tax",
    customer_creation: "customer creation",
    locale: "a page language",
    expires_at: "an expiry",
    billing_address: "billing address collection",
    tax_id_collection: "tax id collection",
    invoice: "an invoice",
    terms: "terms to accept",
    phone: "phone collection",
    fields: "questions",
    submit_type: "a pay button",
    statement_suffix: "a card statement"
  ]

  @impl MishkaPay.Provider
  def credential_fields, do: []

  @doc "Whether the site's store is there. It reads nothing."
  @impl MishkaPay.Provider
  def check_keys(keys), do: with({:ok, _store} <- store(keys), do: :ok)

  @impl MishkaPay.Provider
  def checkout(%Checkout{} = checkout, keys) do
    with :ok <- ProviderKit.refuse_options("offline", checkout, @options),
         :ok <- one_way(checkout.payment_methods),
         {:ok, store} <- store(keys),
         {:ok, new} <- Ledger.open(checkout, keys.mode == :live),
         {:ok, kept} <- store.open_payment(new) do
      announce(kept, 0)
      opened = Ledger.checkout(kept, checkout)
      {:ok, %{opened | url: return_url(checkout.success_url, kept.id)}}
    end
  end

  @impl MishkaPay.Provider
  def fetch_checkout(checkout_id, keys) do
    with {:ok, ledger} <- read(checkout_id, :checkout_id, keys),
         do: {:ok, Ledger.checkout(ledger)}
  end

  @impl MishkaPay.Provider
  def return_checkout_id(params) do
    case params |> Map.values() |> Enum.find(&Ledger.id?/1) do
      nil -> ProviderKit.invalid(:checkout_id, Messages.text(:return_no_checkout))
      id -> {:ok, id}
    end
  end

  @impl MishkaPay.Provider
  def fetch_payment(payment_id, keys) do
    with {:ok, ledger} <- read(payment_id, :payment_id, keys), do: Ledger.payment(ledger)
  end

  @impl MishkaPay.Provider
  def mark_paid(%MoneyReceived{} = money, keys) do
    with {:ok, ledger, number} <-
           change(money.payment_id, keys, &Ledger.received(&1, money)) do
      announce(ledger, number)
      Ledger.payment(ledger)
    end
  end

  @impl MishkaPay.Provider
  def cancel_payment(payment_id, opts, keys) do
    with {:ok, by} <- person(opts[:by]),
         {:ok, note} <- note(opts[:note]),
         {:ok, ledger, number} <- change(payment_id, keys, &Ledger.canceled(&1, by, note)) do
      announce(ledger, number)
      Ledger.payment(ledger)
    end
  end

  @impl MishkaPay.Provider
  def refund(%Refund{} = refund, keys) do
    with {:ok, _by} <- person(refund.by),
         {:ok, ledger, number} <-
           change(refund.payment_id, keys, &Ledger.refunded(&1, refund, keys)) do
      announce(ledger, number)
      made = Ledger.refund(ledger, number)
      {:ok, %{made | tenant: refund.tenant}}
    end
  end

  @impl MishkaPay.Provider
  def fetch_refund(refund_id, keys) do
    with {:ok, payment_id, number} <- refund_id(refund_id),
         {:ok, ledger} <- read(payment_id, :refund_id, keys) do
      case Ledger.refund(ledger, number) do
        nil -> missing()
        refund -> {:ok, refund}
      end
    end
  end

  @impl MishkaPay.Provider
  def list_refunds(opts, keys) do
    case opts[:payment_id] do
      nil ->
        unsupported("listing refunds without a payment_id")

      payment_id ->
        with {:ok, ledger} <- read(payment_id, :payment_id, keys),
             do: {:ok, page(Ledger.refunds(ledger), opts)}
    end
  end

  # One payment of the keys' own tenant.
  defp read(payment_id, field, keys) do
    with :ok <- payment_id(payment_id, field),
         {:ok, store} <- store(keys),
         {:ok, %Ledger{} = ledger} <- store.fetch_payment(Ledger.text(keys.tenant), payment_id) do
      {:ok, ledger}
    else
      {:ok, nil} -> missing()
      error -> error
    end
  end

  # Runs `rule` inside the store's lock, and answers the payment after with the movement it made or
  # found.
  defp change(payment_id, keys, rule) do
    with :ok <- payment_id(payment_id, :payment_id),
         {:ok, store} <- store(keys),
         {:ok, nil} <- store.change_payment(Ledger.text(keys.tenant), payment_id, rule),
         do: missing()
  end

  # The change is kept whatever the listeners say; the same call sent again tells them again.
  defp announce(ledger, number) do
    event = Ledger.event(ledger, number)

    case Webhook.deliver(event) do
      :ok ->
        :ok

      {:error, _reason} ->
        Logger.warning(
          "mishka_pay: a listener could not take #{event.type} (#{event.id}) of an offline " <>
            "payment; the change itself is kept"
        )

        :telemetry.execute([:mishka_pay, :offline, :event_failed], %{count: 1}, %{
          provider: event.provider,
          tenant: event.tenant,
          type: event.type,
          id: event.id
        })
    end
  end

  defp store(keys) do
    configured = :mishka_pay |> Application.get_env(__MODULE__, []) |> Keyword.get(:store)
    store = Map.get(keys.extra || %{}, :store) || configured

    case Store.store?(store) do
      true -> {:ok, store}
      false -> ProviderKit.invalid(:store, Messages.text(:offline_store))
    end
  end

  defp one_way([_first, _second | _rest]), do: unsupported("checkout with several ways to pay")
  defp one_way(_one_or_none), do: :ok

  defp person(by) when is_binary(by) do
    case String.trim(by) do
      name when name != "" and byte_size(name) <= 200 -> {:ok, name}
      _none_or_long -> person(nil)
    end
  end

  defp person(_none), do: ProviderKit.invalid(:by, Messages.text(:by_needed))

  defp note(nil), do: {:ok, nil}

  defp note(note) when is_binary(note) and byte_size(note) <= 2_000,
    do: {:ok, String.slice(String.trim(note), 0, 500)}

  defp note(_other), do: ProviderKit.invalid(:note, Messages.text(:note_text))

  # An id this provider never made is refused before the store is asked.
  defp payment_id(id, field) do
    case Ledger.id?(id) do
      true -> :ok
      false -> ProviderKit.invalid(field, Messages.text(:offline_id, field: field))
    end
  end

  defp refund_id(id) do
    with :error <- Ledger.refund_id(id),
         do: ProviderKit.invalid(:refund_id, Messages.text(:offline_id, field: :refund_id))
  end

  defp missing do
    {:error,
     Errors.Rejected.exception(provider: "offline", status: 404, code: "resource_missing")}
  end

  defp unsupported(operation),
    do: {:error, Errors.Unsupported.exception(provider: "offline", operation: operation)}

  defp page(refunds, opts) do
    rest =
      case opts[:after] do
        nil -> refunds
        last -> refunds |> Enum.drop_while(&(&1.id != last)) |> Enum.drop(1)
      end

    {shown, more} = Enum.split(rest, opts[:limit] || 10)
    %Page{items: shown, has_more: more != [], next: if(more != [], do: List.last(shown).id)}
  end

  # The page the buyer goes to is the shop's own, told which checkout it is as Stripe tells it.
  defp return_url(url, id) do
    case String.contains?(url, "{CHECKOUT_SESSION_ID}") do
      true -> String.replace(url, "{CHECKOUT_SESSION_ID}", id)
      false -> url |> URI.parse() |> URI.append_query("checkout_id=" <> id) |> URI.to_string()
    end
  end
end
