# SPDX-FileCopyrightText: 2026 Mishka Group contributors <https://github.com/mishka-group/mishka_pay/graphs/contributors>
#
# SPDX-License-Identifier: Apache-2.0

defmodule MishkaPay.Plan do
  @moduledoc """
  A billing plan as the provider keeps it: what each of its subscriptions is charged, how often.
  A provider whose subscriptions follow a plan of their own (PayPal) answers it after
  `MishkaPay.update_plan_price/1`. A guarded_struct the provider fills in.

    * `:id`: the provider's id (`P-...` at PayPal).
    * `:product_id`: the catalog product it sells (`PROD-...` at PayPal).
    * `:name`: the plan's name.
    * `:status`: `:created` (no subscription can start on it yet), `:active` or `:inactive`.
    * `:amount`: what one period of its regular billing cycle costs, for one of its quantity.
    * `:billing_cycle_sequence`: the place of that regular cycle among the plan's cycles: 1, or 2
      after a trial.
    * `:interval`, `:interval_count`: every `:interval_count` `:day`, `:week`, `:month` or
      `:year`.
    * `:price_updated_at`: when the regular cycle's price was last changed, empty when never.
    * `:created_at`, `:updated_at`: when the provider made it and last changed it.

  ## A new price for a plan

  `MishkaPay.Plan.PriceUpdate`, a sub_field of this struct, is what `MishkaPay.update_plan_price/1`
  takes:

    * `:provider`, `:tenant`: which provider, with whose keys.
    * `:plan_id`: the plan whose price changes.
    * `:amount`: the new price of one period, in the plan's own currency.
    * `:billing_cycle_sequence`: the cycle whose price changes, 1 to 99; left out, the plan's
      regular cycle (the one after its trial).
  """

  use GuardedStruct

  guardedstruct authorized_fields: true do
    field :provider, String.t(), enforce: true, derives: "validate(not_nil_value, string)"
    field :id, String.t(), enforce: true, derives: "validate(not_nil_value, string, not_empty)"
    field :product_id, String.t(), derives: "validate(string)"
    field :name, String.t(), derives: "validate(string)"

    field :status, :created | :active | :inactive,
      derives: "validate(enum=Atom[created::active::inactive])"

    field :amount, Money.t(), validator: {MishkaPay.Money, :field}
    field :billing_cycle_sequence, pos_integer(), derives: "validate(integer, min_len=1)"

    field :interval, :day | :week | :month | :year,
      derives: "validate(enum=Atom[day::week::month::year])"

    field :interval_count, pos_integer(), derives: "validate(integer, min_len=1)"
    field :price_updated_at, DateTime.t(), derives: "validate(struct)"
    field :created_at, DateTime.t(), derives: "validate(struct)"
    field :updated_at, DateTime.t(), derives: "validate(struct)"

    sub_field :price_update, struct(),
      authorized_fields: true,
      doc: """
      A new price for a provider's plan, given to `MishkaPay.update_plan_price/1`: `:provider`,
      `:tenant`, `:plan_id`, `:amount` and, optionally, `:billing_cycle_sequence` (1 to 99; left
      out, the plan's regular cycle).
      """ do
      field :provider, String.t(),
        enforce: true,
        derives: "sanitize(trim) validate(not_nil_value, string, not_empty)"

      field :tenant, term()

      field :plan_id, String.t(),
        enforce: true,
        derives: "sanitize(trim) validate(not_nil_value, string, not_empty)"

      field :amount, Money.t(), enforce: true, validator: {MishkaPay.Money, :field}

      field :billing_cycle_sequence, pos_integer(),
        derives: "validate(integer, min_len=1, max_len=99)"
    end
  end
end
