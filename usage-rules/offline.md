# Rules for payments not made by card online

`MishkaPay.Providers.Offline` (id `"offline"`) takes cash on delivery, bank transfers and payment at
pickup: a payment that waits until a person of the shop says the money came. No key, no network.

## Setup

```elixir
defmodule MyApp.Pay.OfflinePayment do
  use Ash.Resource, domain: MyApp.Pay, data_layer: AshPostgres.DataLayer,
    extensions: [MishkaPay.Ash.Resource]

  mishka_pay do
    kind :offline_payment
  end

  postgres do
    table "pay_offline_payments"
    repo MyApp.Repo
  end
end
```

```elixir
# config/config.exs, or `extra: %{store: MyApp.Pay.OfflinePayment}` in the keys plugin's answer
config :mishka_pay, MishkaPay.Providers.Offline, store: MyApp.Pay.OfflinePayment
```

```elixir
# the keys plugin: a map turns it on for the site, nil leaves it off
def credentials("offline", site_id), do: %{tenant: site_id, mode: :live, refunds: :many}
```

Then `mix ash.codegen offline_payments`. Without Ash, write a
`MishkaPay.Providers.Offline.Store` over your own table.

## The calls

```elixir
{:ok, checkout} = MishkaPay.checkout(%{provider: "offline", tenant: site.id, items: items,
  payment_methods: ["cash_on_delivery"], reference: order.id, success_url: ..., cancel_url: ...})

MishkaPay.mark_paid(%{provider: "offline", tenant: site.id, payment_id: checkout.payment_id, by: user.id})
MishkaPay.mark_paid(%{provider: "offline", tenant: site.id, payment_id: id, by: user.id,
  amount: %{amount: "20.00", currency: "USD"}, reference: "receipt-812"})
MishkaPay.cancel_payment("offline", id, site.id, by: user.id, note: "never picked up")
MishkaPay.refund(%{provider: "offline", tenant: site.id, payment_id: id, by: user.id})
```

- Keep the payment's row right after the checkout (`:sync` with `checkout.payment_id`), or let the
  inbox do it: `payment.created` is delivered like a webhook.
- `payment_methods` names one way: `"cash_on_delivery"`, `"bank_transfer"`, `"pay_at_pickup"` or your
  own. It comes back as the payment's `:payment_method`.
- The payment is `:pending` until everything is received, then `:paid`. `:amount_captured` is what
  came so far; `:received` lists each part with `:by` and `:received_at`.
- A part needs a `reference` (a receipt or transfer number): the same one counts once. All that is
  still owed needs none.
- `cancel_payment/4` is refused once money came; give it back with `refund/1`.
- With Ash, use the `:payment` row's `:mark_paid`, `:cancel` and `:refund` with the signed-in staff
  member as the actor: `by` is then the actor's id, whatever the input says. With no actor and no `by`
  the call is refused.
- **Only staff may settle.** Nothing public reaches these calls: there is no webhook path for
  `"offline"` (404). Never call them from a buyer's page, never with `authorize?: false`, and look the
  payment up as the actor, not by a bare id from the page. The package cannot know who your staff are:

```elixir
policy action([:mark_paid, :cancel, :refund]) do
  authorize_if MyApp.Checks.StaffOfSite   # an Ash.Policy.SimpleCheck: decided before the provider acts
end
```

- The buyer has no page to pay on: `checkout.url` is your `success_url` with the checkout's id. It
  proves nothing; say "waiting for your payment".
- Do not call them inside a database transaction of your own: the listeners read the payment on
  their own connection.
