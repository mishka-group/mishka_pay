# SPDX-FileCopyrightText: 2026 Mishka Group contributors <https://github.com/mishka-group/mishka_pay/graphs/contributors>
#
# SPDX-License-Identifier: Apache-2.0

defmodule MishkaPay.Support.StaffPayment do
  @moduledoc "The payments table under a host's policies: only staff of a payment's site settle it."

  use Ash.Resource,
    domain: MishkaPay.Support.Domain,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    extensions: [MishkaPay.Ash.Resource]

  postgres do
    table "pay_payments"
    repo MishkaPay.Support.Repo
    migrate? false
  end

  mishka_pay do
    kind :payment
    listen? false
  end

  policies do
    policy action_type(:read) do
      authorize_if always()
    end

    policy action([:mark_paid, :cancel, :refund]) do
      authorize_if expr(tenant == ^actor(:site))
    end
  end
end
