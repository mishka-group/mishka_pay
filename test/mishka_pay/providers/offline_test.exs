# SPDX-FileCopyrightText: 2026 Mishka Group contributors <https://github.com/mishka-group/mishka_pay/graphs/contributors>
#
# SPDX-License-Identifier: Apache-2.0

defmodule MishkaPay.Providers.OfflineTest do
  # The offline provider on its Ash store: it is a plugin on an event every test sees.
  use MishkaPay.DataCase, async: false

  import Plug.Conn
  import Plug.Test

  alias MishkaPay.{Checkout, Errors, MoneyReceived, Payment, Refund, Webhook}
  alias MishkaPay.Providers.Offline
  alias MishkaPay.Support.{EventListener, OfflinePayment}

  setup do
    MishkaPay.Test.start_plugin!(Offline)
    for site <- ["site-a", "site-b"], do: keys(%{}, site)
    :ok
  end

  defp keys(keys, site \\ "site-a"),
    do:
      MishkaPay.Test.put_keys(
        "offline",
        Map.merge(%{extra: %{store: OfflinePayment}}, keys),
        site
      )

  defp usd(amount), do: %{amount: amount, currency: "USD"}

  defp open(changes \\ %{}) do
    MishkaPay.checkout(
      Map.merge(
        %{
          provider: "offline",
          tenant: "site-a",
          items: [%{name: "Tea", amount: usd("10.00"), quantity: 3, product_id: "tea"}],
          payment_methods: ["cash_on_delivery"],
          success_url: "https://shop.test/thanks",
          cancel_url: "https://shop.test/cart",
          reference: "order-1"
        },
        changes
      )
    )
  end

  defp open!(changes \\ %{}) do
    {:ok, checkout} = open(changes)
    checkout.payment_id
  end

  defp take(id, changes \\ %{}) do
    MishkaPay.mark_paid(
      Map.merge(%{provider: "offline", tenant: "site-a", payment_id: id, by: "clerk-1"}, changes)
    )
  end

  defp give(id, changes) do
    MishkaPay.refund(
      Map.merge(%{provider: "offline", tenant: "site-a", payment_id: id, by: "clerk-1"}, changes)
    )
  end

  defp read(id, site \\ "site-a"), do: MishkaPay.fetch_payment("offline", id, site)
  defp fields({:error, %Errors.Invalid{errors: errors}}), do: Enum.map(errors, & &1.field)

  describe "a checkout" do
    test "opens a payment that waits, for the items' total, and sends the buyer to the shop's page" do
      assert {:ok, %Checkout{status: :open, id: id, payment_id: id} = checkout} = open()
      assert checkout.amount_total == Money.new(:USD, "30.00")
      assert checkout.url == "https://shop.test/thanks?checkout_id=" <> id

      assert {:ok, %Payment{} = payment} = read(id)
      assert payment.status == :pending
      assert payment.reference == "order-1"
      assert payment.payment_method == "cash_on_delivery"
      assert Money.zero?(payment.amount_captured)
      assert [%{name: "Tea", quantity: 3, product_id: "tea"}] = payment.items

      assert {:ok, ^id} = MishkaPay.return_checkout_id("offline", %{"checkout_id" => id})
      assert {:ok, %{status: :open}} = MishkaPay.fetch_checkout("offline", id, "site-a")
    end

    test "puts its id where the success page asks for it" do
      page = "https://shop.test/thanks?s={CHECKOUT_SESSION_ID}"
      assert {:ok, %{id: id, url: url}} = open(%{success_url: page})
      assert url == "https://shop.test/thanks?s=" <> id
    end

    test "sent twice is one payment; other details or another site are another" do
      id = open!()

      assert open!() == id
      refute open!(%{payment_methods: ["bank_transfer"]}) == id
      refute open!(%{tenant: "site-b"}) == id
      refute open!(%{reference: nil}) == open!(%{reference: nil})
    end

    test "counts the tax a line carries: on top, or already in the price" do
      line =
        &%{name: "Tea", amount: usd("11.00"), quantity: 2, tax_percentage: 10, tax_behavior: &1}

      assert {:ok, exclusive} = open(%{items: [line.(:exclusive)]})
      assert exclusive.amount_total == Money.new(:USD, "24.20")
      assert exclusive.amount_tax == Money.new(:USD, "2.20")

      assert {:ok, inclusive} = open(%{items: [line.(:inclusive)]})
      assert inclusive.amount_total == Money.new(:USD, "22.00")
      assert inclusive.amount_tax == Money.new(:USD, "2.00")
    end

    test "refuses what nobody would honour" do
      for asked <- [
            %{allow_promotion_codes: true},
            %{automatic_tax: true},
            %{phone: true},
            %{payment_methods: ["bank_transfer", "pay_at_pickup"]},
            %{items: [%{id: "price_1", quantity: 1}]},
            %{
              mode: :subscription,
              items: [%{name: "Pro", amount: usd("1"), quantity: 1, interval: :month}]
            }
          ],
          do: assert({:error, %Errors.Unsupported{}} = open(asked))

      assert fields(open(%{items: [%{name: "Free", amount: usd("0"), quantity: 1}]})) == [:items]

      assert fields(open(%{items: [%{name: "Dust", amount: usd("0.001"), quantity: 1}]})) == [
               :items
             ]
    end
  end

  describe "marking paid" do
    test "everything owed pays it, with who, how and when" do
      id = open!()
      at = ~U[2026-11-20 10:00:00.000000Z]

      assert {:ok, %Payment{status: :paid} = payment} = take(id, %{note: "cash", received_at: at})
      assert payment.amount_captured == Money.new(:USD, "30.00")

      assert [%MoneyReceived{by: "clerk-1", note: "cash", received_at: ^at, tenant: "site-a"}] =
               payment.received

      assert {:ok, %{status: :complete}} = MishkaPay.fetch_checkout("offline", id, "site-a")
      assert {:ok, ^payment} = read(id)
    end

    test "twice counts once" do
      id = open!()
      {:ok, once} = take(id)
      assert {:ok, ^once} = take(id, %{by: "clerk-2"})
    end

    test "a part waits for the rest, and the same reference counts once" do
      id = open!()

      assert {:ok, %{status: :pending} = part} =
               take(id, %{amount: usd("10"), reference: "wire-1"})

      assert {:ok, ^part} = take(id, %{amount: usd("10"), reference: "wire-1"})
      assert Money.equal?(part.amount_captured, Money.new(:USD, 10))

      assert {:error, %Errors.Rejected{code: "idempotency_error"}} =
               take(id, %{amount: usd("11"), reference: "wire-1"})

      assert {:ok, %{status: :paid, received: [rest, _part]}} = take(id)
      assert rest.amount == Money.new(:USD, "20.00")
    end

    test "at the same moment counts once" do
      id = open!()

      answers =
        1..6
        |> Task.async_stream(fn _click -> take(id, %{amount: usd("10"), reference: "wire-1"}) end)
        |> Enum.map(fn {:ok, answer} -> answer end)

      assert Enum.all?(answers, &match?({:ok, %{status: :pending}}, &1))
      assert {:ok, %{received: [_one]}} = read(id)
    end

    test "changes the payment under a row lock" do
      id = open!()

      ref =
        :telemetry_test.attach_event_handlers(self(), [[:mishka_pay, :support, :repo, :query]])

      {:ok, _paid} = take(id)

      assert_received {_event, ^ref, _measured, %{query: "SELECT" <> _ = first}}
      assert first =~ "FOR UPDATE"
    end

    test "refuses more than is owed, nothing, a part without a reference and other money" do
      id = open!()

      assert fields(take(id, %{amount: usd("30.01"), reference: "a"})) == [:amount]
      assert fields(take(id, %{amount: usd("0"), reference: "a"})) == [:amount]
      assert fields(take(id, %{amount: usd("0.001"), reference: "a"})) == [:amount]
      assert fields(take(id, %{amount: usd("5")})) == [:reference]

      assert fields(take(id, %{amount: %{amount: "5", currency: "EUR"}, reference: "a"})) == [
               :amount
             ]

      assert fields(take(id, %{by: nil})) == [:by]
      assert {:ok, %{status: :pending, received: []}} = read(id)

      {:ok, _paid} = take(id)
      assert fields(take(id, %{amount: usd("1"), reference: "b"})) == [:payment_id]
    end
  end

  describe "canceling" do
    test "ends a payment nothing came in for, says who, and is done once" do
      id = open!()

      assert {:ok, %Payment{status: :canceled} = canceled} =
               MishkaPay.cancel_payment("offline", id, "site-a", by: "clerk-1", note: "no answer")

      assert {:ok, ^canceled} =
               MishkaPay.cancel_payment("offline", id, "site-a", by: "clerk-2")

      assert {:ok, %{status: :expired}} = MishkaPay.fetch_checkout("offline", id, "site-a")
      assert fields(take(id)) == [:payment_id]
      assert [%{movements: [%{"kind" => "canceled", "by" => "clerk-1"}]}] = rows()
    end

    test "needs who, and is refused once money came in" do
      id = open!()
      assert fields(MishkaPay.cancel_payment("offline", id, "site-a")) == [:by]

      {:ok, _part} = take(id, %{amount: usd("1"), reference: "a"})

      assert fields(MishkaPay.cancel_payment("offline", id, "site-a", by: "clerk-1")) ==
               [:payment_id]
    end
  end

  describe "refunding" do
    test "gives back in parts where the site allows, each reference once, never more than came in" do
      keys(%{refunds: :many})
      id = open!()
      {:ok, _paid} = take(id)

      assert {:ok, %Refund{status: :succeeded, id: refund_id, by: "clerk-1"} = first} =
               give(id, %{amount: usd("10"), reference: "r1", note: "broken"})

      assert {:ok, ^first} = give(id, %{amount: usd("10"), reference: "r1"})

      assert {:error, %Errors.Rejected{code: "idempotency_error"}} =
               give(id, %{amount: usd("9"), reference: "r1"})

      assert {:ok, %{status: :partially_refunded}} = read(id)
      assert {:ok, ^first} = MishkaPay.fetch_refund("offline", refund_id, "site-a")
      assert fields(give(id, %{amount: usd("20.01"), reference: "r2"})) == [:amount]

      assert {:ok, second} = give(id, %{reference: "r2"})
      assert second.amount == Money.new(:USD, "20.00")
      assert {:ok, %{status: :refunded, refunds: [^second, ^first]}} = read(id)

      assert {:ok, %{items: [^second], has_more: true, next: next}} =
               MishkaPay.list_refunds("offline", "site-a", payment_id: id, limit: 1)

      assert {:ok, %{items: [^first], has_more: false}} =
               MishkaPay.list_refunds("offline", "site-a", payment_id: id, after: next)
    end

    test "is once by default, needs who, and gives back nothing that never came in" do
      id = open!()
      assert fields(give(id, %{})) == [:payment_id]

      {:ok, _part} = take(id, %{amount: usd("12"), reference: "a"})
      assert fields(give(id, %{by: nil})) == [:by]
      assert {:ok, %{amount: amount}} = give(id, %{})
      assert Money.equal?(amount, Money.new(:USD, 12))

      assert {:ok, %{status: :refunded}} = read(id)
      assert fields(give(id, %{})) == [:payment_id]
      assert fields(take(id)) == [:payment_id]
    end
  end

  describe "sites" do
    test "none reads or settles another's payment" do
      id = open!()

      for answer <- [
            read(id, "site-b"),
            take(id, %{tenant: "site-b"}),
            give(id, %{tenant: "site-b"}),
            MishkaPay.cancel_payment("offline", id, "site-b", by: "clerk-1"),
            MishkaPay.fetch_checkout("offline", id, "site-b")
          ],
          do: assert({:error, %Errors.Rejected{code: "resource_missing"}} = answer)

      assert {:ok, %{status: :pending}} = read(id)
    end

    test "one without keys, or without a store, takes no such payment" do
      assert {:error, %Errors.MissingCredentials{}} = open(%{tenant: "site-z"})

      MishkaPay.Test.put_keys("offline", %{}, "site-c")
      assert fields(open(%{tenant: "site-c"})) == [:store]
    end
  end

  test "an id this provider never made is refused before anything is read" do
    assert fields(read("pi_1")) == [:payment_id]
    assert fields(take("off_' OR 1=1")) == [:payment_id]
    assert fields(MishkaPay.fetch_refund("offline", "off_x-1", "site-a")) == [:refund_id]
  end

  describe "events" do
    @describetag :capture_log

    test "each change is told like a webhook, and told again under the same id" do
      MishkaPay.Test.start_plugin!(EventListener)
      id = open!()
      {:ok, _paid} = take(id)
      {:ok, _paid} = take(id)

      assert_received {:webhook_event, %{type: "payment.created", payment_id: ^id}}
      assert_received {:webhook_event, %{type: "payment.paid", id: told, tenant: "site-a"}}
      assert_received {:webhook_event, %{type: "payment.paid", id: ^told}}
    end

    test "no request from outside can settle a payment" do
      id = open!()

      body = JSON.encode!(%{"id" => "evt_1", "type" => "payment.paid", "payment_id" => id})

      conn =
        conn(:post, "/pay/webhooks/offline/site-a", body)
        |> put_req_header("content-type", "application/json")
        |> Webhook.call(Webhook.init(at: "/pay/webhooks"))

      assert conn.status == 404
      assert {:ok, %{status: :pending}} = read(id)
    end
  end

  test "the store's rows are written by the provider alone" do
    open!()
    [row] = rows()

    assert {:error, %Ash.Error.Invalid{}} =
             row
             |> Ash.Changeset.for_update(:write, %{}, authorize?: false)
             |> Ash.update()

    assert {:error, %Ash.Error.Invalid{}} =
             row
             |> Ash.Changeset.for_update(:write, %{status: :paid}, authorize?: false)
             |> Ash.update()
  end

  defp rows, do: Ash.read!(OfflinePayment, authorize?: false)
end
