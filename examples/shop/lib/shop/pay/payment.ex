defmodule Shop.Pay.Payment do
  @moduledoc """
  One row per payment, kept in sync with its provider by Mishka Pay's `:payment` kind.

  Its policies: a buyer sees their own payments, staff those of their site, and only staff settle one
  (`:mark_paid`, `:cancel`, `:refund`). `:sync` and `:resync` are for Mishka Pay's own listeners,
  which run without an actor; nobody else may.

  The demo's front page is a console over a Stripe sandbox for the developer who runs it. It passes
  the policies by with `authorize?: false`; a page a buyer can open must not.
  """

  use Ash.Resource,
    domain: Shop.Pay,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    extensions: [MishkaPay.Ash.Resource]

  mishka_pay do
    kind :payment
    belongs_to_user Shop.Accounts.Member
  end

  postgres do
    table "payments"
    repo Shop.Repo
  end

  policies do
    policy action_type(:read) do
      authorize_if expr(user_id == ^actor(:id))
      authorize_if expr(tenant == ^actor(:tenant))
    end

    policy action(:start_checkout) do
      authorize_if actor_present()
    end

    policy action([:mark_paid, :cancel, :refund]) do
      authorize_if Shop.Accounts.StaffOfSite
    end
  end
end
