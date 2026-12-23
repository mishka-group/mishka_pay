# SPDX-FileCopyrightText: 2026 Mishka Group contributors <https://github.com/mishka-group/mishka_pay/graphs/contributors>
#
# SPDX-License-Identifier: Apache-2.0

defmodule MishkaPay.MoneyReceived do
  @moduledoc """
  Money a person took for a payment that is not paid online (cash on delivery, a bank transfer,
  paid at pickup), recorded with `MishkaPay.mark_paid/1`. A guarded_struct.

  What the caller gives:

    * `:provider`, `:tenant`: as for a checkout; the provider needs `:by_hand`.
    * `:payment_id`: the payment it was for.
    * `:amount`: how much, a `Money`; left out, everything still owed.
    * `:reference`: the caller's own id for this money (the number of a bank transfer, a receipt).
      The same reference counts once, however often it is sent. A part of the money needs one;
      everything still owed does not, since a payment received in full takes nothing more.
    * `:by`: who took it, any id the host gives, such as the signed-in user's. Required.
    * `:note`: what the person adds, up to 500 characters.
    * `:received_at`: when they took it, a `DateTime`; now when left out.

  Read back in a payment's `:received` (`MishkaPay.Payment`), `:id` is the provider's id of it.
  """

  use GuardedStruct

  guardedstruct authorized_fields: true do
    field :provider, String.t(),
      enforce: true,
      derives: "sanitize(trim) validate(not_nil_value, string, not_empty)"

    field :tenant, term()

    field :payment_id, String.t(),
      enforce: true,
      derives: "sanitize(trim) validate(not_nil_value, string, not_empty)"

    field :amount, Money.t(), validator: {MishkaPay.Refund, :amount}

    field :reference, String.t(),
      derives: "sanitize(trim) validate(string, not_empty, max_len=200)"

    field :by, String.t(),
      enforce: true,
      derives: "sanitize(trim) validate(not_nil_value, string, not_empty, max_len=200)"

    field :note, String.t(), derives: "sanitize(trim) validate(string, max_len=500)"
    field :received_at, DateTime.t(), derives: "validate(struct)"
    field :id, String.t(), derives: "validate(string)"
  end
end
