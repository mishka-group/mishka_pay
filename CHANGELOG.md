# Changelog

## 0.0.5

- Inbox: an event is kept once per owner of the keys that checked it, instead of once per provider account, so two sites on one account, each with its own endpoint and webhook secret, no longer swallow each other's events. The `:provider_event` identity now holds the new `:keys_owner`: run `mix ash.codegen` and migrate (every row kept so far fits it)
- Keys: a plugin's answer may say whose the keys are (`tenant:`, `nil` for one set of keys), and a webhook's event carries that tenant instead of the path's. A signature does not cover the path, so one signed message sent to another path of the same keys is one event, also when the plugin does not say. The one-site example and `mix mishka_pay.install` no longer answer the same keys for every name: change `credentials("stripe", _tenant)` to `credentials("stripe", nil)`
- Payments not made by card online: `MishkaPay.Providers.Offline` (`"offline"`) takes cash on delivery, a bank transfer or pay at pickup, with no key and no network. The payment waits until a person marks it paid, whole or in parts (`MishkaPay.mark_paid/1`, who and when kept), cancels it (`cancel_payment/4` with `by:`) or gives money back (`refund/1`). The same money recorded twice counts once, and no webhook reaches it. Its payments live in the host's database: a resource of the new kind `:offline_payment`. The `:payment` kind gains `:mark_paid` and `:cancel`
- Keys: `MishkaPay.credential_fields/1` lists the credential fields a provider needs (label, help, secret or not, required, how a value shows test or live), so a host draws the form of any provider and hands it to `MishkaPay.Credentials.from_fields/2`. A provider without the new optional `credential_fields/0` callback gets a usual list
- Events: `mishka_pay:refund:changed` and `mishka_pay:payout:changed` tell a refund and a payout that changed, read again from the provider, as the payment's change is told; `MishkaPay.PubSub` broadcasts both (`:refund`, `:payout`), so a page subscribed to every kind needs a clause for them
- Keys: `secret_key` is no longer required of a provider that has none; Stripe and PayPal answer without it as before
- Stripe: a customer made on Accounts v2 (`acct_...`) buys through a checkout with Managed Payments (merchant of record) on. Stripe refused it before and takes it now, so `MishkaPay.checkout/1` no longer answers `Errors.Invalid` on `:customer` for it.

## 0.0.4

- Inside Mishka CMS, Mishka Pay needs no Gettext config: with no `:gettext_backend` of its own it translates through `MishkaCmsCore.Gettext` once the site names its catalog with `config :mishka_cms_core, :gettext_backend`, and through `MishkaPay.Gettext` otherwise (`MishkaPay.Messages.backend_for/2`). Its own `:gettext_backend` still wins
- Stripe: a code or id already taken is `Errors.Rejected` with `code: "already_exists"` whether Stripe says `resource_already_exists` or only its words, with the field it names as `param`; `list_promotion_codes/3` documents that `code:` matches without case and that a code is unique among the active ones only.
- PayPal: a webhook's id is taken in the shape PayPal gives it (capital letters and digits, such as `8FK42612TG051112F`; a `WH-...` id kept from before still works), so `WebhookEndpoint.delete/2` no longer refuses a real webhook. `WH-...` is the shape of PayPal's event ids, and the stand-in now makes webhook ids as PayPal does.
- PayPal: `MishkaPay.update_plan_price/1` changes a billing plan's price for every subscription on it (`:plan_price_update`, answered as the `MishkaPay.Plan` after): on its regular cycle in its own currency, with each site's own keys; PayPal tells each subscriber and bills the new price from the first cycle more than ten days away. Other providers answer `Unsupported`. Each subscription checkout makes its own plan (its idempotency key names the checkout's reference), so a plan's new price moves only the subscriber of that checkout.
- PayPal: a checkout line takes the seller's own tax as a percentage (`tax_percentage`, held in the amount with `tax_behavior: :inclusive`): a one-time Order sends it on each item with its `tax_total` and reads it back as the checkout's `amount_tax`, and a subscription's plan carries it. Stripe refuses it and keeps taking rates (`tax_rate_ids`).
- PayPal: a reversed capture and a buyer's dispute make the payment `disputed`, so a shop takes the access back as for a Stripe chargeback; the dispute webhooks (`CUSTOMER.DISPUTE.*`) name the Order of the capture they hold.
- PayPal: a webhook signed more than 300 seconds from now (`webhook_tolerance`), or naming a certificate off PayPal's own API hosts, is refused with 400 before PayPal is asked.
- Stripe: a payment says how risky Radar found it (`risk_level`, `risk_score`) and carries its charge's open or closed review (`fraud_review`).
- Stripe: a checkout's own `metadata` goes on its PaymentIntent and subscription too, so it comes back on the payment (`MishkaPay.Payment` `:metadata`).
- Stripe: a coupon takes the products it is for (`product_ids`, Stripe's `applies_to.products`), so Stripe keeps a code to them on its own page too.
- Stripe: a read-back checkout names the discounts it applied (`discounts`), a code the buyer typed in the page's box included.
- Stripe: an invoice read or listed names the PaymentIntent that paid it (`payment_id`; Stripe leaves `payments` out unless asked), and `list_invoices/3` takes `status:`, so `status: :paid, limit: 1` is a subscription's latest paid bill.

- The optional Ash needs 3.39.1 or newer: Ash 3.38.1 and older have security advisories (EEF-CVE-2026-135701, EEF-CVE-2026-126333, EEF-CVE-2026-137159); the lock is on the newest Hex releases: `ash` 3.39.1, `ash_sql` 0.9.1, `ecto` 3.15.0, `ecto_sql` 3.15.0, `gettext` 1.1.0, `igniter` 0.9.0, `localize` 1.11.0, `yaml_elixir` 2.13.0

## 0.0.3

- A subscription says when its card expires (`card_exp_month`, `card_exp_year`), read from the provider and kept on the synced row, so a host can warn a buyer before the card stops working.
- Built and tested against the newest Ash (3.38) and the newest of every other dependency.
- Needs mishka_installer 0.1.18, which checks an extension archive before it unpacks it

## 0.0.2

- Payouts: pay the balance out now, read and set the payout schedule, and read the bank accounts payouts go to.
- A payment names its charge, balance movement and fee, and each balance movement names its payment.
- Webhooks record how long each answer took and count refused messages without their bodies; every answer but 200 logs one plain line saying why.
- Tax: a registration starting earlier today is sent as Stripe's `now`; one from an earlier day is refused before any request.
- PayPal: a sale goes end to end like a Stripe one, from one return page to its refund's webhook.
- Checkout: the idempotency key comes from the reference and the params, so a checkout asked again with other details is a new request; a Stripe line with its own amount names a product Stripe already has, so its tax code applies; a checkout may name the only ways to pay it offers (`allowed_payment_method_types`), which PayPal refuses.
- A subscription carries the card of its default payment method; the subscription kind keeps its brand and last four.
- A price keeps its amount in other currencies (`currency_options`), and a checkout charges the currency it names.
- Inbox: an event that failed can be skipped with who and why, is never tried again, and can be brought back as failed (`:skip`, `:bring_back`).

## 0.0.1

- Initial version: [mishka.tools/pay](https://mishka.tools/pay)
