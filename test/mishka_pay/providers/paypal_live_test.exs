# SPDX-FileCopyrightText: 2026 Mishka Group contributors <https://github.com/mishka-group/mishka_pay/graphs/contributors>
#
# SPDX-License-Identifier: Apache-2.0

defmodule MishkaPay.Providers.PayPalLiveTest do
  @moduledoc """
  Against PayPal's sandbox, the truth the stand-in (`MishkaPay.Support.PayPalStub`) copies. It
  runs only with a sandbox app's keys:

      PAYPAL_CLIENT_ID=... PAYPAL_CLIENT_SECRET=... mix test --only paypal_live

  A sandbox Order cannot be approved without a buyer in a browser, so these check what a server
  does alone: the token, creating an Order or a subscription with its plan, reading them back, a
  plan's new price, and PayPal's own refusals.
  """

  use ExUnit.Case, async: false

  alias MishkaPay.{Checkout, Errors, Page, Payment, Plan, Price, Subscription}
  alias MishkaPay.Providers.PayPal
  alias MishkaPay.Providers.PayPal.WebhookEndpoint

  @moduletag :paypal_live

  setup do
    MishkaPay.Test.start_plugin!(PayPal)

    MishkaPay.Test.put_keys("paypal", %{
      publishable_key: System.fetch_env!("PAYPAL_CLIENT_ID"),
      secret_key: System.fetch_env!("PAYPAL_CLIENT_SECRET"),
      mode: :test
    })

    MishkaPay.Test.stub_http(
      &MishkaPay.Support.StripeMock.forward(&1, "https://api-m.sandbox.paypal.com")
    )

    :ok
  end

  test "an Order opens on PayPal's sandbox and reads back as an open checkout and a waiting payment" do
    reference = "live-#{run_id()}"

    assert {:ok, %Checkout{id: id, status: :open, url: "https://www.sandbox.paypal.com/" <> _}} =
             MishkaPay.checkout(%{
               provider: "paypal",
               items: [%{name: "Ebook", amount: %{amount: "19.99", currency: "USD"}, quantity: 2}],
               success_url: "https://shop.test/thanks",
               cancel_url: "https://shop.test/cart",
               reference: reference
             })

    assert {:ok, %Checkout{id: ^id, status: :open, reference: ^reference, payment_id: nil}} =
             MishkaPay.fetch_checkout("paypal", id)

    assert {:ok, %Payment{id: ^id, status: :pending, amount: amount}} =
             MishkaPay.fetch_payment("paypal", id)

    assert amount == Money.new(:USD, "39.98")
  end

  test "a subscription with a trial opens on PayPal's sandbox, waiting for the buyer to approve it" do
    reference = "live-sub-#{run_id()}"

    assert {:ok, %Checkout{id: "I-" <> _ = id, status: :open, url: url}} =
             MishkaPay.checkout(%{
               provider: "paypal",
               mode: :subscription,
               trial_days: 7,
               items: [
                 %{
                   name: "Mishka Pro",
                   amount: %{amount: "9", currency: "USD"},
                   interval: :month,
                   quantity: 2
                 }
               ],
               success_url: "https://shop.test/thanks",
               cancel_url: "https://shop.test/cart",
               reference: reference
             })

    assert url =~ "https://www.sandbox.paypal.com/webapps/billing/subscriptions?ba_token="

    assert {:ok, %Checkout{status: :open, reference: ^reference, subscription_id: nil}} =
             MishkaPay.fetch_checkout("paypal", id)

    assert {:ok,
            %Subscription{
              status: :incomplete,
              reference: ^reference,
              items: [%Price{amount: amount, quantity: 2, interval: :month, interval_count: 1}]
            }} = MishkaPay.fetch_subscription("paypal", id)

    assert amount == Money.new(:USD, "9.00")
    assert {:ok, %Page{items: []}} = MishkaPay.list_invoices("paypal", nil, subscription_id: id)
    assert {:error, %Errors.Invalid{}} = MishkaPay.upcoming_invoice("paypal", id)
  end

  test "a page with Stripe's session placeholder opens an Order, and the site's webhook is made, checked and deleted" do
    run = run_id()

    assert {:ok, %Checkout{id: id, status: :open}} =
             MishkaPay.checkout(%{
               provider: "paypal",
               items: [%{name: "Ebook", amount: %{amount: "19.99", currency: "USD"}}],
               success_url: "https://shop.test/thanks?session_id={CHECKOUT_SESSION_ID}",
               cancel_url: "https://shop.test/cart",
               reference: "live-return-#{run}"
             })

    assert {:ok, ^id} = MishkaPay.return_checkout_id("paypal", %{"token" => id})

    url = "https://shop.test/pay/webhooks/paypal/live-#{run}"

    assert {:ok, %WebhookEndpoint{id: webhook, enabled_events: events}} =
             WebhookEndpoint.ensure(nil, url)

    assert webhook =~ ~r/\A[A-Z0-9]{10,40}\z/

    try do
      assert Enum.sort(events) == Enum.sort(PayPal.handled_events())
      assert {:ok, %{endpoint: %{id: ^webhook}, missing: []}} = WebhookEndpoint.check(nil, url)
    after
      assert :ok = WebhookEndpoint.delete(nil, webhook)
    end
  end

  test "a plan's new price goes on its regular cycle after the trial, an inactive plan's too" do
    {:ok, %Checkout{id: id}} =
      MishkaPay.checkout(%{
        provider: "paypal",
        mode: :subscription,
        trial_days: 7,
        items: [%{name: "Mishka Pro", amount: %{amount: "9", currency: "USD"}, interval: :month}],
        success_url: "https://shop.test/thanks",
        cancel_url: "https://shop.test/cart",
        reference: "live-plan-#{run_id()}"
      })

    {:ok, %Subscription{items: [%Price{id: "P-" <> _ = plan_id}]}} =
      MishkaPay.fetch_subscription("paypal", id)

    new_price = %{provider: "paypal", plan_id: plan_id, amount: %{amount: "12", currency: "USD"}}

    assert {:ok, %Plan{id: ^plan_id, status: :active, billing_cycle_sequence: 2, amount: amount}} =
             MishkaPay.update_plan_price(new_price)

    assert amount == Money.new(:USD, "12.00")

    assert {:ok, %Subscription{items: [%Price{id: ^plan_id, amount: read}]}} =
             MishkaPay.fetch_subscription("paypal", id)

    assert read == Money.new(:USD, "12.00")

    assert {:error, %Errors.Invalid{errors: [%{field: :amount}]}} =
             MishkaPay.update_plan_price(%{new_price | amount: %{amount: "12", currency: "EUR"}})

    assert {:ok, _no_content} =
             MishkaPay.request(%{
               provider: "paypal",
               method: :post,
               path: "/v1/billing/plans/#{plan_id}/deactivate",
               reference: "deactivate-#{plan_id}"
             })

    assert {:ok, %Plan{status: :inactive, amount: changed}} =
             MishkaPay.update_plan_price(%{new_price | amount: %{amount: "13", currency: "USD"}})

    assert changed == Money.new(:USD, "13.00")

    assert {:error, %Errors.Rejected{code: "resource_missing"}} =
             MishkaPay.update_plan_price(%{new_price | plan_id: "P-0000000000000000000000AA"})
  end

  test "an Order that does not exist is PayPal's own rejection" do
    assert {:error, %Errors.Rejected{provider: "paypal", status: 404}} =
             MishkaPay.fetch_payment("paypal", "0000000000000000X")
  end

  # Stripe and PayPal keep codes, lookup keys and idempotency keys between runs; a counter alone
  # starts again each run, so the run's time makes every name new.
  defp run_id, do: "#{System.os_time(:millisecond)}#{System.unique_integer([:positive])}"
end
