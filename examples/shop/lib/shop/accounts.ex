defmodule Shop.Accounts do
  @moduledoc """
  Who uses the demo shop. A member signs in by email only (a demo) to buy as themselves and read the
  members-only post; payments and subscriptions belong to a member through `belongs_to_user` in
  their `mishka_pay` block. A staff member signs in with the shop's staff code and settles the
  payments made by hand.
  """

  use Ash.Domain, otp_app: :shop

  resources do
    resource Shop.Accounts.Member
    resource Shop.Accounts.Staff
  end
end
