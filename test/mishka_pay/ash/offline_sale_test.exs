# SPDX-FileCopyrightText: 2026 Mishka Group contributors <https://github.com/mishka-group/mishka_pay/graphs/contributors>
#
# SPDX-License-Identifier: Apache-2.0

defmodule MishkaPay.Ash.OfflineSaleTest do
  # A sale paid by hand, end to end like the Stripe and PayPal ones: checkout, the inbox, the
  # payment's row, and a person who settles it through the row's actions.
  use MishkaPay.DataCase, async: false

  alias MishkaPay.Providers.Offline

  alias MishkaPay.Support.{
    OfflinePayment,
    Payment,
    PaymentWatcher,
    RefundWatcher,
    StaffPayment,
    WebhookEvent
  }

  setup do
    for plugin <- [
          Offline,
          WebhookEvent.MishkaPayListener,
          WebhookEvent.MishkaPayChangesListener,
          Payment.MishkaPayListener,
          PaymentWatcher,
          RefundWatcher
        ],
        do: MishkaPay.Test.start_plugin!(plugin)

    keys = %{refunds: :many, extra: %{store: OfflinePayment}}
    MishkaPay.Test.put_keys("offline", keys, "site-a")
    :ok
  end

  defp work, do: Oban.drain_queue(queue: :mishka_pay_inbox, with_recursion: true)

  defp sold do
    {:ok, _checkout} =
      MishkaPay.checkout(%{
        provider: "offline",
        tenant: "site-a",
        items: [%{name: "Tea", amount: %{amount: "30.00", currency: "USD"}, quantity: 1}],
        success_url: "https://shop.test/thanks",
        cancel_url: "https://shop.test/cart",
        reference: "order-1"
      })

    assert %{failure: 0} = work()
    [row] = Ash.read!(Payment, authorize?: false)
    assert_received {:payment_changed, %{status: :pending}, _record}
    row
  end

  defp run(row, action, input, opts \\ []) do
    row
    |> Ash.Changeset.for_update(action, input, [authorize?: false] ++ opts)
    |> Ash.update()
  end

  test "a sale waits on its row, is paid in parts by a person, and refunded" do
    row = sold()
    assert %{status: :pending, provider: "offline", tenant: "site-a", reference: "order-1"} = row

    part = %{amount: %{amount: "10", currency: "USD"}, reference: "wire-1"}
    assert {:ok, %{status: :pending} = row} = run(row, :mark_paid, Map.put(part, :by, "clerk-1"))
    assert Decimal.equal?(row.amount_captured, 10)

    assert {:ok, %{status: :paid} = row} = run(row, :mark_paid, %{}, actor: %{id: 7})
    assert_received {:payment_changed, %{status: :paid, received: [%{by: "7"}, _part]}, _record}

    give = %{amount: %{amount: "5", currency: "USD"}, reference: "r1", by: "clerk-1"}
    assert {:ok, %{status: :partially_refunded} = row} = run(row, :refund, give)
    assert %{by: "clerk-1", status: :succeeded} = row.__metadata__.refund

    row_id = row.id
    assert_received {:refund_changed, %{reference: "r1", tenant: "site-a"}, %{id: ^row_id}}

    assert %{failure: 0} = work()
    assert_received {:refund_changed, %{reference: "r1", tenant: "site-a"}, %{id: ^row_id}}
    assert [%{status: :partially_refunded}] = Ash.read!(Payment, authorize?: false)
    assert Enum.all?(Ash.read!(WebhookEvent, authorize?: false), &(&1.status == :processed))
  end

  test "who the policies refuse, and nobody at all, moves no money at the provider" do
    row = sold()
    staffed = Ash.get!(StaffPayment, row.id, authorize?: false)

    for actor <- [nil, %{id: 1}, %{id: 2, site: "site-b"}],
        action <- [:mark_paid, :cancel, :refund] do
      assert {:error, %Ash.Error.Forbidden{}} =
               staffed
               |> Ash.Changeset.for_update(action, %{by: "me"}, actor: actor)
               |> Ash.update()
    end

    for action <- [:mark_paid, :cancel, :refund],
        do: assert({:error, _by} = run(row, action, %{}))

    assert {:ok, %{status: :pending, received: [], refunds: []}} =
             MishkaPay.fetch_payment("offline", row.provider_id, "site-a")
  end

  test "the actor is who did it, whatever name the input gives" do
    assert {:ok, %{status: :paid} = row} =
             run(sold(), :mark_paid, %{by: "somebody-else"}, actor: %{id: 7})

    assert {:ok, %{received: [%{by: "7"}]}} =
             MishkaPay.fetch_payment("offline", row.provider_id, "site-a")
  end

  test "a person cancels a sale nobody paid; without one the action is refused" do
    row = sold()

    assert {:error, error} = run(row, :cancel, %{})
    assert Exception.message(error) =~ "Say who does it"

    assert {:ok, %{status: :canceled}} = run(row, :cancel, %{by: "clerk-1"})
    assert {:error, error} = run(row, :mark_paid, %{by: "clerk-1"})
    assert Exception.message(error) =~ "The payment is canceled"
  end
end
