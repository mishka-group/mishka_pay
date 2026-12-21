# SPDX-FileCopyrightText: 2026 Mishka Group contributors <https://github.com/mishka-group/mishka_pay/graphs/contributors>
#
# SPDX-License-Identifier: Apache-2.0

defmodule MishkaPay.Events do
  @moduledoc """
  Every mishka_installer event Mishka Pay fires, in one place. Code and `use` macros call these
  functions and never write an event name by hand.

  | Event | Who listens | What it is for |
  |---|---|---|
  | `mishka_pay:providers` | each provider | says which providers are installed |
  | `mishka_pay:credentials` | the host | gives the keys of a provider for one site |
  | `mishka_pay:checkout:before` | the host | changes or refuses a checkout before the provider sees it |
  | `mishka_pay:webhook:received` | the Ash inbox, or the host | a provider event whose signature was checked |
  | `mishka_pay:webhook:answered` | the Ash inbox and rejection counter, or the host | a webhook request after it was answered: how long it took, or why it was refused |
  | `mishka_pay:event:process` | the host, or a payment resource | works one event the Ash inbox stored |
  | `mishka_pay:payment:changed` | the host | a payment's state after it was synced from the provider |
  | `mishka_pay:subscription:changed` | the host | a subscription's state after it was synced, cancelled or resumed |
  | `mishka_pay:customer:changed` | the host | a customer after it was registered, synced or edited |
  | `mishka_pay:dispute:changed` | the host | a dispute after it was synced, answered or accepted |
  | `mishka_pay:refund:changed` | the host | a refund after it was made, or after its webhook |
  | `mishka_pay:payout:changed` | the host | a payout after its webhook |

  """

  @doc "Every provider listens here and adds itself to the `providers` list the event carries."
  @spec providers() :: String.t()
  def providers, do: "mishka_pay:providers"

  @doc "The host listens here and answers a provider's keys for one site."
  @spec credentials() :: String.t()
  def credentials, do: "mishka_pay:credentials"

  @doc """
  Hosts listen here to change or refuse a checkout before the provider sees it. A plugin gets
  `%{checkout: %MishkaPay.Checkout{}, refused: nil}` and answers it with a changed `:checkout`, or
  with `:refused` set to a reason. See `MishkaPay.checkout/1`.
  """
  @spec checkout_before() :: String.t()
  def checkout_before, do: "mishka_pay:checkout:before"

  @doc """
  Listeners get every provider event whose signature was checked, as `%{event:
  %MishkaPay.Event{}, failed: nil}`, and answer it with `:failed` set to a reason when they could
  not take it, so the provider sends it again. See `MishkaPay.Webhook`.
  """
  @spec webhook_received() :: String.t()
  def webhook_received, do: "mishka_pay:webhook:received"

  @doc """
  Fired once a webhook request was answered, after the answer went out, so nothing here slows it
  down. Listeners get `%{provider: id, tenant: tenant, event: event, status: status, outcome:
  outcome, answer_ms: ms, received_at: time}`: `:event` is the checked `MishkaPay.Event` (`nil`
  for a refused message), `:status` the HTTP status sent, `:outcome` `:ok`, `:failed` or why
  it was refused (`:mismatch`, `:too_old`, `:missing_credentials`, `:too_large`...), and
  `:answer_ms` the milliseconds from taking the request in to answering it. `:provider` is
  `nil` when the path names no installed provider with webhooks, and `:tenant` is set only
  when the tenant has keys, so a stranger cannot make up either. Never a body. The inbox records
  the answer time on its row, and the `:webhook_rejection` kind counts the refused messages
  (`MishkaPay.Ash.Resource`). Answer `{:reply, state}`.
  """
  @spec webhook_answered() :: String.t()
  def webhook_answered, do: "mishka_pay:webhook:answered"

  @doc """
  The inbox (the `:inbox` kind of `MishkaPay.Ash.Resource`) fires this to work one stored event,
  once per try. Listeners get `%{event: %MishkaPay.Event{}, failed: nil}` and answer it with
  `:failed` set to a reason when the work did not finish, so the inbox tries again later.
  """
  @spec event_process() :: String.t()
  def event_process, do: "mishka_pay:event:process"

  @doc """
  Fired after a payment resource (the `:payment` kind of `MishkaPay.Ash.Resource`) synced a
  payment from its provider, with `%{payment: %MishkaPay.Payment{}, record: record}`. A host
  listens here to act on a paid or refunded payment, or to push the change to the screens that
  show it.
  """
  @spec payment_changed() :: String.t()
  def payment_changed, do: "mishka_pay:payment:changed"

  @doc """
  Fired after a subscription resource (the `:subscription` kind of `MishkaPay.Ash.Resource`)
  synced, cancelled or resumed a subscription, with `%{subscription: %MishkaPay.Subscription{},
  record: record}`. A host listens here to give or take access, or to push the change to the
  screens that show it.
  """
  @spec subscription_changed() :: String.t()
  def subscription_changed, do: "mishka_pay:subscription:changed"

  @doc """
  Fired after a customer resource (the `:customer` kind of `MishkaPay.Ash.Resource`) registered,
  synced or edited a customer, with `%{customer: %MishkaPay.Customer{}, record: record}`. A host
  listens here to link the customer to its user, or to push the change to the screens that show
  it.
  """
  @spec customer_changed() :: String.t()
  def customer_changed, do: "mishka_pay:customer:changed"

  @doc """
  Fired after a dispute resource (the `:dispute` kind of `MishkaPay.Ash.Resource`) synced,
  answered or accepted a dispute, with `%{dispute: %MishkaPay.Dispute{}, record: record}`. A host
  listens here to take back what the payment gave while it is open, and give it again when it is
  won.
  """
  @spec dispute_changed() :: String.t()
  def dispute_changed, do: "mishka_pay:dispute:changed"

  @doc """
  Fired after a refund changed, with `%{refund: %MishkaPay.Refund{}, record: record}`: `record` is
  the payment's row, or `nil` when the project keeps none. The `:payment` kind's `:refund` action
  fires it once the refund is made, and the inbox once a refund's webhook was worked, after the
  payment was synced: a refund that was `:pending` and is now `:succeeded` or `:failed`, or one made
  on the provider's own pages. One refund may be told more than once: go by its `:id` and `:status`.
  """
  @spec refund_changed() :: String.t()
  def refund_changed, do: "mishka_pay:refund:changed"

  @doc """
  Fired after the inbox worked a payout's webhook, with `%{payout: %MishkaPay.Balance.Payout{},
  record: nil}`: money on its way to the seller's bank, there, failed or canceled. No resource keeps
  payouts. One may be told more than once: go by its `:id` and `:status`.
  """
  @spec payout_changed() :: String.t()
  def payout_changed, do: "mishka_pay:payout:changed"

  @doc """
  The event fired after a resource of `kind` wrote what its provider answered:
  `"mishka_pay:<kind>:changed"`, with `%{<kind> => struct, record: record}`. For the payment,
  subscription, customer and dispute kinds, a refund and a payout it is the event of their own
  function above; for the
  catalog, coupons, promotion codes, payment links and bills (`MishkaPay.Ash.Object.Spec`) it is
  the only one.
  """
  @spec changed(atom()) :: String.t()
  def changed(kind) when is_atom(kind), do: "mishka_pay:#{kind}:changed"
end
