# SPDX-FileCopyrightText: 2026 Mishka Group contributors <https://github.com/mishka-group/mishka_pay/graphs/contributors>
#
# SPDX-License-Identifier: Apache-2.0

defmodule MishkaPay.Event do
  @moduledoc """
  A provider's webhook message after its signature was checked, as `MishkaPay.Webhook` hands it
  to the `mishka_pay:webhook:received` listeners. A guarded_struct the provider fills in.

    * `:provider`, `:tenant`: whose message, with whose keys it was checked: the tenant the keys say
      they are of (`MishkaPay.Credentials`), else the one the webhook's path named.
    * `:id`: the provider's event id (`evt_...` at Stripe). A provider may send one event more
      than once: a listener keeps what it did by `:provider`, `:keys_owner` and this id.
    * `:keys_owner`: whose keys checked it, as text, the same for every path the same keys answer to
      (`MishkaPay.Credentials.event_owner/1`). The signature does not cover the path, so never tell
      two events apart by their `:tenant`. Left out of an event built by hand, its tenant is the
      owner.
    * `:type`: the provider's own name for what happened, such as `"checkout.session.completed"`.
    * `:object_id`, `:object_type`: what it is about (`"pi_..."`, `"payment_intent"`); an
      entitlement summary has no id of its own.
    * `:payment_id`: the payment it concerns, when it concerns one: the object itself for a
      payment, or the payment a checkout, charge, refund or dispute belongs to. The id
      `MishkaPay.fetch_payment/3` takes.
    * `:subscription_id`: the subscription it concerns, when it concerns one: the object itself
      for a subscription, or the subscription an invoice belongs to. The id
      `MishkaPay.fetch_subscription/3` takes.
    * `:dispute_id`: the dispute it concerns, for a `charge.dispute.*` event
      (`MishkaPay.fetch_dispute/3`).
    * `:customer_id`: the customer it changes: the customer itself, or the one a tax id, a saved
      payment method, a setup or an entitlement summary belongs to (`customer.*`,
      `customer.tax_id.*`, `payment_method.*`, `setup_intent.*`,
      `entitlements.active_entitlement_summary.updated` on Stripe). The id
      `MishkaPay.fetch_customer/3` takes.
    * `:livemode`: whether it came from live or test mode.
    * `:account`: the connected account it is for, when the provider has those.
    * `:created_at`: when the provider made it.
    * `:received_at`: when `MishkaPay.Webhook` took the request in, for an event that came by
      webhook; `nil` for one read back with `MishkaPay.list_events/3`.

  Only the ids matter: a listener reads the object again from the provider
  (`MishkaPay.fetch_payment/3`), which stays the source of truth, and never trusts the order
  events arrive in.
  """

  use GuardedStruct

  guardedstruct authorized_fields: true do
    field :provider, String.t(), enforce: true, derives: "validate(not_nil_value, string)"
    field :tenant, term()
    field :keys_owner, String.t(), derives: "validate(string)"
    field :id, String.t(), enforce: true, derives: "validate(not_nil_value, string, not_empty)"
    field :type, String.t(), enforce: true, derives: "validate(not_nil_value, string, not_empty)"
    field :object_id, String.t(), derives: "validate(string)"
    field :object_type, String.t(), derives: "validate(string)"
    field :payment_id, String.t(), derives: "validate(string)"
    field :subscription_id, String.t(), derives: "validate(string)"
    field :dispute_id, String.t(), derives: "validate(string)"
    field :customer_id, String.t(), derives: "validate(string)"
    field :livemode, boolean(), default: false, derives: "validate(boolean)"
    field :account, String.t(), derives: "validate(string)"
    field :created_at, DateTime.t(), derives: "validate(struct)"
    field :received_at, DateTime.t(), derives: "validate(struct)"
  end
end
