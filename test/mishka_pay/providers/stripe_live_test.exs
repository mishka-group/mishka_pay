# SPDX-FileCopyrightText: 2026 Mishka Group contributors <https://github.com/mishka-group/mishka_pay/graphs/contributors>
#
# SPDX-License-Identifier: Apache-2.0

defmodule MishkaPay.Providers.StripeLiveTest do
  @moduledoc """
  Against a real Stripe account in test mode, the truth the mock server stands in for. It runs only
  with `STRIPE_SECRET_KEY` set to a test key (`sk_test_...`):

      STRIPE_SECRET_KEY=sk_test_... mix test --only stripe_live

  It pays with Stripe's test cards, so nothing is charged.
  """

  use ExUnit.Case, async: false

  alias MishkaPay.{Checkout, Client, Errors, Invoice, Payment, Refund, Subscription}
  alias MishkaPay.Providers.Stripe
  alias MishkaPay.Providers.Stripe.{TestClock, WebhookEndpoint}
  alias MishkaPay.Support.StripeMock

  @moduletag :stripe_live

  setup do
    key = System.fetch_env!("STRIPE_SECRET_KEY")

    # A sandbox or test key only, full (sk_test_) or restricted (rk_test_): never a live key.
    assert String.starts_with?(key, ["sk_test_", "rk_test_"]),
           "STRIPE_SECRET_KEY must be a Stripe test key"

    MishkaPay.Test.start_plugin!(Stripe)
    MishkaPay.Test.put_keys("stripe", %{secret_key: key})
    MishkaPay.Test.stub_http(&StripeMock.forward_live/1)
    %{key: key}
  end

  # A payment the way a buyer's browser makes one, with a Stripe test card; `extra` params such as
  # a manual capture.
  defp pay(key, card, extra \\ %{}) do
    {:ok, %{status: status, body: body}} =
      Client.request(%{
        provider: "stripe",
        method: :post,
        base_url: "https://api.stripe.com",
        path: "/v1/payment_intents",
        auth: {:bearer, key},
        headers: %{"stripe-version" => Stripe.version()},
        form:
          %{
            "amount" => 1999,
            "currency" => "usd",
            "payment_method" => card,
            "confirm" => "true",
            "automatic_payment_methods" => %{"enabled" => "true", "allow_redirects" => "never"}
          }
          |> Map.merge(extra)
          |> Stripe.form()
      })

    {status, body}
  end

  test "a checkout opens a real Checkout Session" do
    assert {:ok,
            %Checkout{
              id: "cs_test_" <> _ = id,
              url: "https://checkout.stripe.com/" <> _,
              status: :open,
              reference: reference
            }} =
             MishkaPay.checkout(%{
               provider: "stripe",
               items: [
                 %{
                   name: "Ebook",
                   amount: %{amount: "19.99", currency: "USD"},
                   tax_code: "txcd_10302000"
                 }
               ],
               success_url: "https://shop.test/thanks",
               cancel_url: "https://shop.test/cart",
               reference: "live-#{run_id()}"
             })

    assert {:ok, %Checkout{id: ^id, status: :open, reference: ^reference, payment_id: nil}} =
             MishkaPay.fetch_checkout("stripe", id)
  end

  test "an embedded checkout answers the client secret its page needs, and may hold the money" do
    embedded = %{
      provider: "stripe",
      ui_mode: :embedded,
      items: [
        %{name: "Ebook", amount: %{amount: "19.99", currency: "USD"}, tax_code: "txcd_10302000"}
      ],
      return_url: "https://shop.test/return?session_id={CHECKOUT_SESSION_ID}"
    }

    assert {:ok,
            %Checkout{
              id: "cs_test_" <> _ = id,
              ui_mode: :embedded,
              client_secret: "cs_test_" <> _,
              url: nil,
              status: :open
            }} = MishkaPay.checkout(embedded)

    assert {:ok, %Checkout{id: ^id, ui_mode: :embedded, return_url: "https://shop.test/" <> _}} =
             MishkaPay.fetch_checkout("stripe", id)

    # This account sells with Managed Payments by default, which makes an invoice after payment.
    held = Map.put(embedded, :capture, :manual)

    assert {:error, %Errors.Rejected{code: "capture_invoice", param: "capture"}} =
             MishkaPay.checkout(held)

    assert {:ok, %Checkout{ui_mode: :embedded, capture: :manual, client_secret: "cs_test_" <> _}} =
             MishkaPay.checkout(Map.put(held, :merchant_of_record, false))
  end

  test "a held payment is authorized, captured in part and read as paid; another is let go",
       %{key: key} do
    manual = %{"capture_method" => "manual"}
    {200, %{"id" => id, "status" => "requires_capture"}} = pay(key, "pm_card_mastercard", manual)

    assert {:ok, %Payment{status: :authorized, amount_captured: nil}} =
             MishkaPay.fetch_payment("stripe", id)

    assert {:ok, %Payment{status: :paid, amount_captured: part}} =
             MishkaPay.capture_payment("stripe", id, nil,
               amount: %{amount: "12", currency: "USD"}
             )

    assert Money.equal?(part, Money.new(:USD, "12"))
    assert {:ok, %Payment{status: :paid, amount: asked}} = MishkaPay.fetch_payment("stripe", id)
    assert Money.equal?(asked, Money.new(:USD, "19.99"))

    # Only the part taken can go back.
    assert {:error, %Errors.Invalid{errors: [%{field: :amount}]}} =
             MishkaPay.refund(%{
               provider: "stripe",
               payment_id: id,
               amount: %{amount: "15", currency: "USD"}
             })

    {200, %{"id" => other}} = pay(key, "pm_card_mastercard", manual)

    assert {:ok, %Payment{id: ^other, status: :canceled}} =
             MishkaPay.cancel_payment("stripe", other)

    {200, %{"id" => whole}} = pay(key, "pm_card_mastercard", manual)

    assert {:ok, %Payment{status: :paid, amount_captured: all}} =
             MishkaPay.capture_payment("stripe", whole)

    assert Money.equal?(all, Money.new(:USD, "19.99"))
  end

  test "a checkout can turn Stripe Managed Payments off for itself" do
    assert {:ok, %Checkout{status: :open}} =
             MishkaPay.checkout(%{
               provider: "stripe",
               items: [%{name: "Ebook", amount: %{amount: "19.99", currency: "USD"}}],
               success_url: "https://shop.test/thanks",
               cancel_url: "https://shop.test/cart",
               merchant_of_record: false
             })
  end

  test "a paid payment is read as paid and refunded once, in part, or many times when allowed",
       %{key: key} do
    {200, %{"id" => id}} = pay(key, "pm_card_mastercard")

    assert {:ok,
            %Payment{status: :paid, card_brand: "mastercard", card_last4: "4444", refunds: []}} =
             MishkaPay.fetch_payment("stripe", id)

    assert {:ok, %Refund{status: :succeeded}} =
             MishkaPay.refund(%{
               provider: "stripe",
               payment_id: id,
               amount: %{amount: "5", currency: "USD"}
             })

    assert {:ok, %Payment{status: :partially_refunded, refunds: [%Refund{status: :succeeded}]}} =
             MishkaPay.fetch_payment("stripe", id)

    assert {:error, %MishkaPay.Errors.Invalid{errors: [%{field: :payment_id}]}} =
             MishkaPay.refund(%{provider: "stripe", payment_id: id})

    MishkaPay.Test.put_keys("stripe", %{secret_key: key, refunds: :many})

    assert {:ok, %Refund{id: rest_id}} =
             MishkaPay.refund(%{provider: "stripe", payment_id: id, reference: "rest-#{id}"})

    assert {:ok, %Payment{status: :refunded}} = MishkaPay.fetch_payment("stripe", id)

    since = DateTime.add(DateTime.utc_now(), -3600)

    assert {:ok, %MishkaPay.Page{items: [%MishkaPay.Event{type: "charge.refunded"} | _]}} =
             MishkaPay.list_events("stripe", nil,
               since: since,
               types: ["charge.refunded"],
               events: :snapshot
             )

    assert {:ok, %Refund{id: ^rest_id, payment_id: ^id, reference: "rest-" <> _, amount: rest}} =
             MishkaPay.fetch_refund("stripe", rest_id)

    assert Money.equal?(rest, Money.new(:USD, "14.99"))

    assert {:ok, %MishkaPay.Page{items: [%Refund{id: ^rest_id}, %Refund{payment_id: ^id}]}} =
             MishkaPay.list_refunds("stripe", nil, payment_id: id)
  end

  # A refund as fraudulent makes Stripe put the card's fingerprint on the account's Radar block list
  # (`card_fingerprint_blocklist`) at once, and every later charge with that card is blocked. So the
  # test pays with a card no other test uses, never the Visa 4242 or the Mastercard 4444 the rest
  # pay with, and takes the item off the list again, in the test and in `on_exit` when it fails
  # before that.
  @fraud_card "pm_card_mastercard_debit"

  test "a refund as fraudulent is sent and read back as fraudulent, and the card Stripe blocks for it is let go again",
       %{key: key} do
    {200, %{"id" => id}} = pay(key, @fraud_card)

    assert {:ok, %{"latest_charge" => %{"payment_method_details" => %{"card" => card}}}} =
             MishkaPay.request(%{
               provider: "stripe",
               path: "/v1/payment_intents/#{id}",
               options: %{expand: ["latest_charge"]}
             })

    %{"fingerprint" => fingerprint, "last4" => "8210"} = card
    on_exit(fn -> unblock(key, fingerprint) end)

    assert {:ok, %Refund{status: :succeeded, reason: :fraudulent}} =
             MishkaPay.refund(%{provider: "stripe", payment_id: id, reason: :fraudulent})

    assert {:ok, %Payment{status: :refunded, refunds: [%Refund{reason: :fraudulent}]}} =
             MishkaPay.fetch_payment("stripe", id)

    assert [%{"value" => ^fingerprint}] = blocked(key, fingerprint)

    unblock(key, fingerprint)
    assert blocked(key, fingerprint) == []
  end

  # The items of the Radar card block list that hold `fingerprint`.
  defp blocked(key, fingerprint) do
    {200, %{"data" => [%{"id" => list}]}} =
      radar(key, :get, "/v1/radar/value_lists", %{"alias" => "card_fingerprint_blocklist"})

    {200, %{"data" => items}} =
      radar(key, :get, "/v1/radar/value_list_items", %{
        "value_list" => list,
        "value" => fingerprint
      })

    items
  end

  # Takes `fingerprint` off the block list. It runs from `on_exit` too, a process of its own, so it
  # stubs the client there and sends the key itself.
  defp unblock(key, fingerprint) do
    MishkaPay.Test.stub_http(&StripeMock.forward_live/1)

    for %{"id" => item} <- blocked(key, fingerprint) do
      {200, %{"deleted" => true}} = radar(key, :delete, "/v1/radar/value_list_items/#{item}", %{})
    end

    :ok
  end

  defp radar(key, method, path, params) do
    {:ok, %{status: status, body: body}} =
      Client.request(%{
        provider: "stripe",
        method: method,
        base_url: "https://api.stripe.com",
        path: path,
        auth: {:bearer, key},
        headers: %{"stripe-version" => Stripe.version()},
        params: params
      })

    {status, body}
  end

  test "a paid payment names its charge, balance movement and fee, and its movements name it back",
       %{key: key} do
    # Captured at once, so the charge's balance movement is there in the answer; Stripe's
    # default (automatic_async) sets it a moment later and sends charge.updated.
    {200, %{"id" => id}} = pay(key, "pm_card_mastercard", %{"capture_method" => "automatic"})

    assert {:ok,
            %Payment{
              charge_id: "ch_" <> _ = charge,
              balance_transaction_id: "txn_" <> _ = movement,
              fee: %Money{} = fee
            }} = MishkaPay.fetch_payment("stripe", id)

    assert Money.positive?(fee)

    assert {:ok, %Refund{}} =
             MishkaPay.refund(%{
               provider: "stripe",
               payment_id: id,
               amount: %{amount: "5", currency: "USD"}
             })

    assert {:ok, %MishkaPay.Page{items: items, has_more: false}} =
             MishkaPay.list_balance_transactions("stripe", nil, payment_id: id)

    assert Enum.all?(items, &(&1.payment_id == id))
    assert Enum.sort(Enum.map(items, & &1.type)) == ["charge", "refund"]

    assert %MishkaPay.Balance.Transaction{id: ^movement, source_id: ^charge, fee: ^fee} =
             Enum.find(items, &(&1.type == "charge"))

    assert {:ok,
            %MishkaPay.Page{
              items: [%MishkaPay.Balance.Transaction{id: ^movement, payment_id: ^id}]
            }} = MishkaPay.list_balance_transactions("stripe", nil, source_id: charge)

    assert {:ok, %MishkaPay.Page{items: [_ | _] = recent}} =
             MishkaPay.list_balance_transactions("stripe", nil, type: "charge", limit: 5)

    assert Enum.any?(recent, &(&1.id == movement and &1.payment_id == id))
  end

  test "a declined card is Stripe's 402 with its decline code", %{key: key} do
    assert {402, %{"error" => %{"decline_code" => "generic_decline"}}} =
             pay(key, "pm_card_chargeDeclined")
  end

  test "a real event from the sandbox, signed as Stripe signs it, becomes an Event", %{key: key} do
    {:ok, %{status: 200, body: %{"data" => [event | _]}}} =
      Client.request(%{
        provider: "stripe",
        base_url: "https://api.stripe.com",
        path: "/v1/events",
        params: [limit: 1],
        auth: {:bearer, key},
        headers: %{"stripe-version" => Stripe.version()}
      })

    body = JSON.encode!(event)
    time = System.system_time(:second)

    {:ok, keys} =
      MishkaPay.Credentials.builder(%{
        provider: "stripe",
        secret_key: key,
        webhook_secret: "whsec_live_test"
      })

    assert {:ok, %MishkaPay.Event{id: id, type: type, livemode: false}} =
             Stripe.verify_webhook(
               body,
               [
                 {"stripe-signature",
                  "t=#{time},v1=#{Stripe.signature(body, time, "whsec_live_test")}"}
               ],
               keys
             )

    assert id == event["id"]
    assert type == event["type"]
  end

  test "a subscription checkout opens on Stripe with a trial and reads back as a subscription" do
    assert {:ok, %Checkout{id: "cs_test_" <> _ = id, mode: :subscription, status: :open}} =
             MishkaPay.checkout(%{
               provider: "stripe",
               mode: :subscription,
               trial_days: 7,
               items: [
                 %{
                   name: "Pro plan",
                   amount: %{amount: "9", currency: "USD"},
                   interval: :month,
                   tax_code: "txcd_10103001"
                 }
               ],
               success_url: "https://shop.test/thanks",
               cancel_url: "https://shop.test/cart",
               reference: "live-sub-#{run_id()}"
             })

    assert {:ok, %Checkout{id: ^id, status: :open, subscription_id: nil}} =
             MishkaPay.fetch_checkout("stripe", id)
  end

  # A subscription the way Stripe's own tests make one: a customer on a test clock, a card on file
  # and a monthly price. The clock is Stripe's: it moves on its own servers, so the test asks it
  # until it says it is done, as Stripe's docs do.
  test "a subscription renews on Stripe's test clock, then is cancelled at the period's end, resumed and cancelled now",
       %{key: key} do
    {:ok, %TestClock{id: clock, frozen_time: now}} = TestClock.create(nil, name: "live renewal")

    try do
      {200, %{"id" => customer}} =
        stripe(key, :post, "/v1/customers", %{
          "test_clock" => clock,
          "email" => "renew@example.com"
        })

      {200, %{"id" => card}} =
        stripe(key, :post, "/v1/payment_methods/pm_card_mastercard/attach", %{
          "customer" => customer
        })

      {200, _customer} =
        stripe(key, :post, "/v1/customers/#{customer}", %{
          "invoice_settings" => %{"default_payment_method" => card}
        })

      {200, %{"id" => product}} = stripe(key, :post, "/v1/products", %{"name" => "Pro plan"})

      {200, %{"id" => id}} =
        stripe(key, :post, "/v1/subscriptions", %{
          "customer" => customer,
          "metadata" => %{"mishka_pay_reference" => "pro-live"},
          "items" => [
            %{
              "price_data" => %{
                "currency" => "usd",
                "product" => product,
                "unit_amount" => 900,
                "recurring" => %{"interval" => "month"}
              }
            }
          ]
        })

      assert {:ok, %Subscription{status: :active, reference: "pro-live", items: [plan]}} =
               MishkaPay.fetch_subscription("stripe", id)

      assert {plan.name, plan.interval, plan.amount} ==
               {"Pro plan", :month, Money.new(:USD, "9.00")}

      assert {:ok, %Invoice{total: next_total}} = MishkaPay.upcoming_invoice("stripe", id)
      assert Money.equal?(next_total, Money.new(:USD, "9.00"))

      # Past the renewal (day 30) and Stripe's 72-hour wait: an account with webhook endpoints has
      # each new bill finalized once its webhook is delivered, or 72 hours later at most.
      {:ok, %TestClock{}} = TestClock.advance(nil, clock, DateTime.add(now, 34, :day))
      :ready = clock_ready(clock, 60)

      assert {:ok, %MishkaPay.Page{items: [%Invoice{status: :paid}, %Invoice{status: :paid} | _]}} =
               MishkaPay.list_invoices("stripe", nil, subscription_id: id)

      assert {:ok, %Subscription{status: :active, cancel_at_period_end: true}} =
               MishkaPay.cancel_subscription("stripe", id)

      assert {:ok, %Subscription{cancel_at_period_end: false}} =
               MishkaPay.resume_subscription("stripe", id)

      assert {:ok, %Subscription{status: :canceled}} =
               MishkaPay.cancel_subscription("stripe", id, nil, at: :now)
    after
      TestClock.delete(nil, clock)
    end
  end

  @tag timeout: 300_000
  test "a plan change and a quantity change bill what their preview said, on a test clock", %{
    key: key
  } do
    {:ok, %TestClock{id: clock, frozen_time: start}} = TestClock.create(nil, name: "live change")

    try do
      {200, %{"id" => customer}} =
        stripe(key, :post, "/v1/customers", %{
          "test_clock" => clock,
          "email" => "change@example.com"
        })

      {200, %{"id" => card}} =
        stripe(key, :post, "/v1/payment_methods/pm_card_mastercard/attach", %{
          "customer" => customer
        })

      {200, _customer} =
        stripe(key, :post, "/v1/customers/#{customer}", %{
          "invoice_settings" => %{"default_payment_method" => card}
        })

      {:ok, %MishkaPay.Product{id: product}} =
        MishkaPay.create_product(%{provider: "stripe", name: "Plans #{clock}"})

      {:ok, %MishkaPay.Price{id: pro}} =
        MishkaPay.create_price(%{
          provider: "stripe",
          product_id: product,
          amount: %{amount: "9.00", currency: "USD"},
          interval: :month
        })

      {:ok, %MishkaPay.Price{id: team}} =
        MishkaPay.create_price(%{
          provider: "stripe",
          product_id: product,
          amount: %{amount: "29.00", currency: "USD"},
          interval: :month
        })

      {200, %{"id" => id}} =
        stripe(key, :post, "/v1/subscriptions", %{
          "customer" => customer,
          "items" => [%{"price" => pro}]
        })

      {:ok, %TestClock{}} = TestClock.advance(nil, clock, DateTime.add(start, 10, :day))
      :ready = clock_ready(clock, 60)
      {:ok, %TestClock{frozen_time: day_ten}} = TestClock.fetch(nil, clock)

      for change <- [
            %{price_id: team, proration: :always_invoice},
            %{quantity: 3, proration: :always_invoice}
          ] do
        change =
          Map.merge(change, %{provider: "stripe", subscription_id: id, proration_date: day_ten})

        assert {:ok, %Invoice{amount_due: due, lines: lines}} =
                 MishkaPay.preview_subscription_change(change)

        assert Enum.any?(lines, & &1.proration)
        assert Enum.any?(lines, &Decimal.negative?(&1.amount.amount))

        assert {:ok, %Subscription{latest_invoice_id: invoice_id, items: [item]}} =
                 MishkaPay.change_subscription(change)

        assert item.id == team

        assert {:ok, %Invoice{amount_due: billed, status: :paid}} =
                 MishkaPay.fetch_invoice("stripe", invoice_id)

        assert Money.equal?(billed, due)
      end

      assert {:ok, %Subscription{items: [%{quantity: 3}]}} =
               MishkaPay.fetch_subscription("stripe", id)

      later = DateTime.add(day_ten, 40, :day)

      assert {:ok, %Subscription{pause_behavior: :keep_as_draft, resumes_at: ^later}} =
               MishkaPay.pause_collection("stripe", id, nil,
                 behavior: :keep_as_draft,
                 resumes_at: later
               )

      assert {:ok, %Subscription{pause_behavior: nil}} = MishkaPay.resume_collection("stripe", id)
    after
      TestClock.delete(nil, clock)
    end
  end

  test "a payment with Stripe's dispute card gets a dispute, which is read, answered and listed",
       %{
         key: key
       } do
    {200, %{"id" => payment_id, "status" => "succeeded"}} = pay(key, "pm_card_createDispute")

    assert {:ok, %MishkaPay.Dispute{id: id, payment_id: ^payment_id, status: status}} =
             first_dispute(payment_id, 30)

    assert status in [:needs_response, :warning_needs_response]

    assert {:ok, %Payment{disputed: true}} = MishkaPay.fetch_payment("stripe", payment_id)

    assert {:ok, %MishkaPay.File{id: file_id}} = MishkaPay.upload_file(upload("download-log.png"))

    assert {:ok, %MishkaPay.Dispute{has_evidence: true}} =
             MishkaPay.update_dispute(%{
               provider: "stripe",
               dispute_id: id,
               evidence: %{
                 "uncategorized_text" => "winning_evidence",
                 "uncategorized_file" => file_id
               },
               submit: false
             })

    assert {:ok, %MishkaPay.Dispute{id: ^id}} = MishkaPay.fetch_dispute("stripe", id)
  end

  test "a dispute evidence file is uploaded to Stripe's files host, read back and linked" do
    assert {:ok,
            %MishkaPay.File{
              id: "file_" <> _ = id,
              purpose: :dispute_evidence,
              type: "png",
              size: size,
              expires_at: %DateTime{}
            }} = MishkaPay.upload_file(upload("screenshot.png"))

    # Stripe stores an image as it encodes it again, so its size is Stripe's, not the upload's.
    assert size > 0

    assert {:ok, %MishkaPay.File{id: ^id, filename: filename, purpose: :dispute_evidence}} =
             MishkaPay.fetch_file("stripe", id)

    assert filename =~ "screenshot"

    at = DateTime.add(DateTime.utc_now(), 3600)

    assert {:ok,
            %MishkaPay.File.Link{
              id: "link_" <> _,
              file_id: ^id,
              url: "https://files.stripe.com/links/" <> _,
              expired: false,
              expires_at: %DateTime{} = ends
            }} = MishkaPay.file_link("stripe", id, nil, expires_at: at)

    assert DateTime.to_unix(ends) == DateTime.to_unix(at)

    assert {:error, %Errors.Rejected{status: 404}} =
             MishkaPay.fetch_file("stripe", "file_doesnotexist")
  end

  defp upload(filename),
    do: %{
      provider: "stripe",
      purpose: :dispute_evidence,
      filename: filename,
      content_type: "image/png",
      content: png()
    }

  # A one-pixel PNG, made here: its header, one compressed row and its end, each chunk with its
  # CRC.
  defp png do
    chunk = fn type, data ->
      <<byte_size(data)::32, type::binary, data::binary, :erlang.crc32(type <> data)::32>>
    end

    <<0x89, "PNG\r\n", 0x1A, "\n">> <>
      chunk.("IHDR", <<1::32, 1::32, 8, 2, 0, 0, 0>>) <>
      chunk.("IDAT", :zlib.compress(<<0, 255, 0, 0>>)) <> chunk.("IEND", "")
  end

  # Stripe opens the test card's dispute a moment after the payment; ask until it is there.
  defp first_dispute(_payment_id, 0), do: :timeout

  defp first_dispute(payment_id, tries) do
    case MishkaPay.list_disputes("stripe", nil, payment_id: payment_id) do
      {:ok, %MishkaPay.Page{items: [dispute | _]}} ->
        {:ok, dispute}

      {:ok, %MishkaPay.Page{items: []}} ->
        Process.sleep(1_000)
        first_dispute(payment_id, tries - 1)
    end
  end

  defp clock_ready(_clock, 0), do: :timeout

  defp clock_ready(clock, tries) do
    case TestClock.fetch(nil, clock) do
      {:ok, %TestClock{status: :ready}} ->
        :ready

      _advancing ->
        Process.sleep(1_000)
        clock_ready(clock, tries - 1)
    end
  end

  defp stripe(key, method, path, params) do
    body = if method == :get, do: :params, else: :form

    {:ok, %{status: status, body: answer}} =
      Client.request(
        Map.put(
          %{
            provider: "stripe",
            method: method,
            base_url: "https://api.stripe.com",
            path: path,
            auth: {:bearer, key},
            headers: %{"stripe-version" => Stripe.version()}
          },
          body,
          Stripe.form(params)
        )
      )

    {status, answer}
  end

  test "a v1 customer is deleted on Stripe for good: it reads back deleted, and a second delete is refused" do
    run = run_id()

    {:ok, %MishkaPay.Customer{id: id}} =
      MishkaPay.create_customer(%{
        provider: "stripe",
        api: :v1,
        email: "erase-#{run}@example.com",
        reference: "erase-#{run}"
      })

    assert :ok = MishkaPay.delete_customer("stripe", id)

    assert {:error, %Errors.Rejected{code: "customer_deleted"}} =
             MishkaPay.fetch_customer("stripe", id)

    assert {:error, %Errors.Rejected{status: 404, code: "resource_missing"}} =
             MishkaPay.delete_customer("stripe", id)
  end

  test "a customer's subscriptions are listed by price and status, and searched, then ended",
       %{key: key} do
    run = run_id()

    {:ok, %MishkaPay.Customer{id: customer}} =
      MishkaPay.create_customer(%{provider: "stripe", email: "subs-#{run}@example.com"})

    {:ok, %MishkaPay.Product{id: product} = made} =
      MishkaPay.create_product(%{provider: "stripe", name: "Listed plan #{run}"})

    on_exit(fn ->
      archive(key, made)
      cleanup(key, &delete_customer(customer, &1))
    end)

    # A customer made on Accounts v2 (the default) is named as `customer_account`.
    {customer_param, ^customer} = Stripe.Mapper.customer_param(customer)

    {200, %{"id" => id, "items" => %{"data" => [%{"price" => %{"id" => price}}]}}} =
      stripe(key, :post, "/v1/subscriptions", %{
        customer_param => customer,
        "trial_period_days" => 7,
        "metadata" => %{"mishka_pay_reference" => "subs-#{run}"},
        "items" => [
          %{
            "price_data" => %{
              "currency" => "usd",
              "product" => product,
              "unit_amount" => 500,
              "recurring" => %{"interval" => "month"}
            }
          }
        ]
      })

    assert {:ok, %MishkaPay.Page{items: [%Subscription{id: ^id, status: :trialing} = listed]}} =
             MishkaPay.list_subscriptions("stripe", nil, customer_id: customer, price_id: price)

    assert {listed.reference, listed.customer_email} == {"subs-#{run}", "subs-#{run}@example.com"}
    assert [%{product_id: ^product, interval: :month}] = listed.items

    assert {:ok, %MishkaPay.Page{items: []}} =
             MishkaPay.list_subscriptions("stripe", nil, customer_id: customer, status: :active)

    assert {:ok, %MishkaPay.Page{}} =
             MishkaPay.search_subscriptions("stripe", nil,
               status: :trialing,
               reference: "subs-#{run}"
             )

    {:ok, %Subscription{status: :canceled}} =
      MishkaPay.cancel_subscription("stripe", id, nil, at: :now)

    assert {:ok, %MishkaPay.Page{items: []}} =
             MishkaPay.list_subscriptions("stripe", nil, customer_id: customer)

    assert {:ok, %MishkaPay.Page{items: [%Subscription{id: ^id, status: :canceled}]}} =
             MishkaPay.list_subscriptions("stripe", nil, customer_id: customer, status: :all)
  end

  test "a pending invoice item is added once per reference, changed, listed and removed",
       %{key: key} do
    run = run_id()

    {:ok, %MishkaPay.Customer{id: customer}} =
      MishkaPay.create_customer(%{provider: "stripe", email: "items-#{run}@example.com"})

    on_exit(fn -> cleanup(key, &delete_customer(customer, &1)) end)

    item = %{
      provider: "stripe",
      customer_id: customer,
      name: "Setup fee #{run}",
      amount: %{amount: "49.00", currency: "USD"},
      quantity: 2,
      reference: "setup-#{run}"
    }

    assert {:ok, %MishkaPay.Invoice.Item{id: "ii_" <> _ = id, invoice_id: nil} = made} =
             MishkaPay.create_invoice_item(item)

    assert {made.amount, made.total, made.reference} ==
             {Money.new(:USD, "49.00"), Money.new(:USD, "98.00"), "setup-#{run}"}

    assert {:ok, %MishkaPay.Invoice.Item{id: ^id}} = MishkaPay.create_invoice_item(item)

    assert {:ok, %MishkaPay.Invoice.Item{quantity: 3, total: total}} =
             MishkaPay.update_invoice_item(%{provider: "stripe", id: id, quantity: 3})

    assert total == Money.new(:USD, "147.00")

    assert {:ok, %MishkaPay.Page{items: [%MishkaPay.Invoice.Item{id: ^id}]}} =
             MishkaPay.list_invoice_items("stripe", nil, customer_id: customer, pending: true)

    assert :ok = MishkaPay.delete_invoice_item("stripe", id)

    assert {:ok, %MishkaPay.Page{items: []}} =
             MishkaPay.list_invoice_items("stripe", nil, customer_id: customer, pending: true)
  end

  test "a portal configuration is made, changed, read and listed, a session opens with it, and it is turned off",
       %{key: key} do
    run = run_id()

    {:ok, %MishkaPay.Customer{id: customer}} =
      MishkaPay.create_customer(%{provider: "stripe", email: "portal-#{run}@example.com"})

    {:ok, %MishkaPay.Product{id: product} = made} =
      MishkaPay.create_product(%{provider: "stripe", name: "Portal plan #{run}"})

    {:ok, %MishkaPay.Price{id: price}} =
      MishkaPay.create_price(%{
        provider: "stripe",
        product_id: product,
        amount: %{amount: "7.00", currency: "USD"},
        interval: :month
      })

    assert {:ok, %MishkaPay.PortalSession.Configuration{id: "bpc_" <> _ = id} = config} =
             MishkaPay.create_portal_configuration(%{
               provider: "stripe",
               name: "Live portal #{run}",
               headline: "Live billing",
               default_return_url: "https://shop.test/account",
               invoice_history: true,
               payment_method_update: true,
               customer_update: [:email, :name],
               subscription_cancel: :at_period_end,
               subscription_update: [:price, :quantity],
               plans: [%{product_id: product, price_ids: [price]}],
               proration: :create_prorations
             })

    on_exit(fn ->
      cleanup(
        key,
        &Stripe.update_portal_configuration(
          %MishkaPay.PortalSession.Configuration{provider: "stripe", id: id, active: false},
          &1
        )
      )

      archive(key, made)
      cleanup(key, &delete_customer(customer, &1))
    end)

    assert {config.active, config.default, config.customer_update, config.subscription_cancel} ==
             {true, false, [:email, :name], :at_period_end}

    assert [
             %MishkaPay.PortalSession.Configuration.Plans{
               product_id: ^product,
               price_ids: [^price]
             }
           ] = config.plans

    assert {:ok,
            %MishkaPay.PortalSession.Configuration{subscription_cancel: :off, customer_update: []}} =
             MishkaPay.update_portal_configuration(%{
               provider: "stripe",
               id: id,
               subscription_cancel: :off,
               customer_update: []
             })

    assert {:ok,
            %MishkaPay.PortalSession.Configuration{
              name: "Live portal " <> _,
              invoice_history: true
            }} =
             MishkaPay.fetch_portal_configuration("stripe", id)

    assert {:ok, %MishkaPay.Page{items: [_ | _]}} =
             MishkaPay.list_portal_configurations("stripe", nil, active: true, limit: 100)

    assert {:ok, %MishkaPay.PortalSession{url: "https://billing.stripe.com/" <> _}} =
             MishkaPay.portal_session(%{
               provider: "stripe",
               customer_id: customer,
               return_url: "https://shop.test/account",
               configuration: id
             })
  end

  defp delete_customer(id, keys) do
    with :ok <- Stripe.delete_customer(id, keys), do: {:ok, :deleted}
  end

  test "a refusal keeps Stripe's request id and error page, and its words show neither" do
    assert {:error,
            %Errors.Rejected{
              status: 404,
              code: "resource_missing",
              request_id: "req_" <> _ = request_id,
              doc_url: "https://" <> _ = doc_url
            } = error} = MishkaPay.fetch_payment("stripe", "pi_doesnotexist")

    refute Exception.message(error) =~ request_id
    refute Exception.message(error) =~ doc_url
  end

  test "a v1 customer is made, changed, found by email and read on Stripe, and its portal opens" do
    run = run_id()
    email = "live-#{run}@example.com"
    reference = "user-live-#{run}"

    assert {:ok, %MishkaPay.Customer{id: id, reference: ^reference}} =
             MishkaPay.create_customer(%{
               provider: "stripe",
               api: :v1,
               email: email,
               name: "Live Buyer",
               reference: reference
             })

    assert {:ok, %{name: "Live Buyer 2"}} =
             MishkaPay.update_customer(%{provider: "stripe", id: id, name: "Live Buyer 2"})

    assert {:ok, %MishkaPay.Page{items: [%MishkaPay.Customer{id: ^id}]}} =
             MishkaPay.list_customers("stripe", nil, email: email, api: :v1)

    assert {:ok, %MishkaPay.Customer{email: ^email}} = MishkaPay.fetch_customer("stripe", id)

    session = %{provider: "stripe", customer_id: id, return_url: "https://shop.test/account"}

    assert {:ok,
            %MishkaPay.PortalSession{id: "bps_" <> _, url: "https://billing.stripe.com/" <> _}} =
             MishkaPay.portal_session(session)
  end

  test "a customer is made on Accounts v2 once per reference, read, changed, listed and closed" do
    run = run_id()
    reference = "v2-buyer-#{run}"
    email = "v2-#{run}@example.com"

    customer = %{
      provider: "stripe",
      email: email,
      name: "V2 Buyer",
      phone: "+15125550100",
      address: %{
        country: "US",
        line1: "1 Main St",
        city: "Austin",
        state: "TX",
        postal_code: "78701"
      },
      reference: reference
    }

    assert {:ok,
            %MishkaPay.Customer{
              id: "acct_" <> _ = id,
              api: :v2,
              email: ^email,
              name: "V2 Buyer",
              phone: "+15125550100",
              address: %MishkaPay.Address{country: "US", city: "Austin", postal_code: "78701"},
              reference: ^reference
            }} = MishkaPay.create_customer(customer)

    assert {:ok, %MishkaPay.Customer{id: ^id}} = MishkaPay.create_customer(customer)

    assert {:ok, %MishkaPay.Customer{id: ^id, name: "V2 Buyer 2", email: ^email}} =
             MishkaPay.update_customer(%{provider: "stripe", id: id, name: "V2 Buyer 2"})

    assert {:ok, %MishkaPay.Customer{id: ^id, name: "V2 Buyer 2", reference: ^reference}} =
             MishkaPay.fetch_customer("stripe", id)

    assert %MishkaPay.Customer{api: :v2} =
             (&MishkaPay.list_customers("stripe", nil, &1))
             |> MishkaPay.Page.stream()
             |> Enum.take(100)
             |> Enum.find(&(&1.id == id))

    assert :ok = MishkaPay.delete_customer("stripe", id)

    assert {:error, %Errors.Rejected{code: "customer_deleted"}} =
             MishkaPay.fetch_customer("stripe", id)
  end

  test "a customer made on Accounts v2 buys through a checkout and a PaymentIntent by customer_account, and keeps the card",
       %{key: key} do
    run = run_id()

    {:ok, %MishkaPay.Customer{id: "acct_" <> _ = customer}} =
      MishkaPay.create_customer(%{provider: "stripe", email: "v2-buy-#{run}@example.com"})

    on_exit(fn -> cleanup(key, &delete_customer(customer, &1)) end)

    checkout = %{
      provider: "stripe",
      items: [
        %{name: "Ebook", amount: %{amount: "9.00", currency: "USD"}, tax_code: "txcd_10302000"}
      ],
      customer: %{id: customer},
      success_url: "https://shop.test/thanks",
      cancel_url: "https://shop.test/cart",
      reference: "v2-checkout-#{run}"
    }

    # This account sells as the merchant of record by default (Managed Payments).
    assert {:ok, %Checkout{id: "cs_test_" <> _ = default_id}} = MishkaPay.checkout(checkout)

    assert {:ok, %Checkout{id: "cs_test_" <> _ = managed_id}} =
             MishkaPay.checkout(
               Map.merge(checkout, %{merchant_of_record: true, reference: "v2-on-#{run}"})
             )

    for id <- [default_id, managed_id] do
      assert {:ok, %Checkout{customer: %MishkaPay.Customer{id: ^customer}}} =
               MishkaPay.fetch_checkout("stripe", id)
    end

    assert {:ok, %Checkout{id: "cs_test_" <> _ = checkout_id}} =
             MishkaPay.checkout(
               Map.merge(checkout, %{merchant_of_record: false, reference: "v2-off-#{run}"})
             )

    assert {:ok, %Checkout{customer: %MishkaPay.Customer{id: ^customer}}} =
             MishkaPay.fetch_checkout("stripe", checkout_id)

    assert {:ok, %MishkaPay.PaymentIntent{id: "pi_" <> _ = id, customer_id: ^customer}} =
             MishkaPay.create_payment_intent(%{
               provider: "stripe",
               amount: %{amount: "12.00", currency: "USD"},
               customer_id: customer,
               setup_future_usage: :off_session,
               reference: "v2-intent-#{run}"
             })

    assert {:ok, %MishkaPay.PaymentIntent{status: :succeeded, payment_method_id: "pm_" <> _ = pm}} =
             MishkaPay.confirm_payment_intent("stripe", id, nil,
               payment_method_id: "pm_card_mastercard",
               return_url: "https://shop.test/paid"
             )

    assert {:ok, %Payment{id: ^id, status: :paid, customer_id: ^customer}} =
             MishkaPay.fetch_payment("stripe", id)

    assert {:ok, %MishkaPay.Page{items: [%MishkaPay.Customer.PaymentMethod{id: ^pm}]}} =
             MishkaPay.list_payment_methods("stripe", nil, customer_id: customer)

    assert {:ok, %MishkaPay.Customer{id: ^customer, default_payment_method: ^pm}} =
             MishkaPay.set_default_payment_method("stripe", customer, pm)
  end

  test "a v1 Customer still buys by customer, and is deleted for good" do
    run = run_id()

    {:ok, %MishkaPay.Customer{id: "cus_" <> _ = customer, api: :v1}} =
      MishkaPay.create_customer(%{provider: "stripe", api: :v1, email: "v1-#{run}@example.com"})

    assert {:ok, %MishkaPay.PaymentIntent{id: id, customer_id: ^customer}} =
             MishkaPay.create_payment_intent(%{
               provider: "stripe",
               amount: %{amount: "7.00", currency: "USD"},
               customer_id: customer,
               reference: "v1-intent-#{run}"
             })

    assert {:ok, %MishkaPay.PaymentIntent{status: :succeeded}} =
             MishkaPay.confirm_payment_intent("stripe", id, nil,
               payment_method_id: "pm_card_mastercard",
               return_url: "https://shop.test/paid"
             )

    assert :ok = MishkaPay.delete_customer("stripe", customer)
  end

  test "a business buyer's VAT number is added to a new customer, listed and removed" do
    run = run_id()

    {:ok, %MishkaPay.Customer{id: customer_id}} =
      MishkaPay.create_customer(%{
        provider: "stripe",
        email: "vat-#{run}@example.com",
        reference: "vat-#{run}"
      })

    # Stripe's sandbox verifies an EU VAT number of 000000000.
    assert {:ok,
            %MishkaPay.Customer.TaxId{
              id: "txi_" <> _ = id,
              customer_id: ^customer_id,
              type: "eu_vat",
              value: "DE000000000",
              country: "DE",
              verification: check
            }} =
             MishkaPay.create_tax_id("stripe", customer_id, %{
               type: "eu_vat",
               value: "DE000000000"
             })

    assert check in [:pending, :verified]

    assert {:ok, %MishkaPay.Page{items: [%MishkaPay.Customer.TaxId{id: ^id}]}} =
             MishkaPay.list_tax_ids("stripe", customer_id)

    assert {:error, %Errors.Rejected{code: "tax_id_invalid"} = error} =
             MishkaPay.create_tax_id("stripe", customer_id, %{type: "eu_vat", value: "DE12"})

    assert Exception.message(error) =~ "tax id"

    assert :ok = MishkaPay.delete_tax_id("stripe", customer_id, id)
    assert {:ok, %MishkaPay.Page{items: []}} = MishkaPay.list_tax_ids("stripe", customer_id)
  end

  test "the tax on a sale outside Checkout is counted and recorded, or the account says Stripe Tax is off" do
    run = run_id()

    calculation = %{
      provider: "stripe",
      items: [
        %{
          reference: "ebook-#{run}",
          amount: %{amount: "20.00", currency: "EUR"},
          quantity: 2,
          tax_code: "txcd_10302000"
        }
      ],
      address: %{country: "DE", postal_code: "10115"},
      shipping: %{amount: "4.95", currency: "EUR"}
    }

    # The test account's own Stripe Tax settings decide which answer comes; they are never changed.
    case MishkaPay.calculate_tax(calculation) do
      {:ok,
       %MishkaPay.TaxCalculation{
         id: "taxcalc_" <> _ = id,
         amount_total: total,
         tax_amount_exclusive: tax,
         items: [%MishkaPay.TaxCalculation.Items{reference: reference, amount_tax: %Money{}}]
       }} ->
        assert reference == "ebook-#{run}"
        # The line's amount is its whole: 20.00 for the two, then 4.95 shipping and the tax.
        expected = Money.add!(Money.new(:EUR, "24.95"), tax)
        assert Money.equal?(total, expected)

        assert {:ok,
                %MishkaPay.TaxCalculation.Transaction{
                  id: "tax_" <> _ = recorded,
                  calculation_id: ^id,
                  reference: order
                }} = MishkaPay.record_tax("stripe", id, "order-#{run}")

        assert order == "order-#{run}"

        assert {:ok, %MishkaPay.TaxCalculation.Transaction{id: ^recorded}} =
                 MishkaPay.record_tax("stripe", id, "order-#{run}")

      {:error, %Errors.Rejected{code: "tax_not_set_up"} = error} ->
        assert Exception.message(error) =~ "tax service is not turned on"
    end
  end

  test "a shipping rate is made and listed, and a checkout that ships opens with it and an inline rate" do
    run = run_id()

    assert {:ok, %MishkaPay.ShippingRate{id: "shr_" <> _ = rate_id, min_days: 1, max_days: 2}} =
             MishkaPay.create_shipping_rate(%{
               provider: "stripe",
               name: "Express #{run}",
               amount: %{amount: "9.90", currency: "EUR"},
               min_days: 1,
               max_days: 2,
               tax_code: "txcd_92010001"
             })

    assert {:ok, %MishkaPay.Page{items: [_ | _] = rates}} =
             MishkaPay.list_shipping_rates("stripe", nil, active: true, limit: 100)

    assert Enum.any?(rates, &(&1.id == rate_id))

    assert {:ok, %Checkout{id: "cs_test_" <> _ = id, status: :open}} =
             MishkaPay.checkout(%{
               provider: "stripe",
               merchant_of_record: false,
               items: [%{name: "Mug", amount: %{amount: "15.00", currency: "EUR"}}],
               success_url: "https://shop.test/thanks",
               cancel_url: "https://shop.test/cart",
               reference: "ship-#{run}",
               shipping_countries: ["NL", "DE"],
               shipping_rates: [
                 rate_id,
                 %{name: "Post", amount: %{amount: "4.95", currency: "EUR"}, max_days: 5}
               ]
             })

    # Stripe picks the first rate until the buyer picks another.
    assert {:ok, %Checkout{shipping_rate_id: ^rate_id, amount_shipping: shipping}} =
             MishkaPay.fetch_checkout("stripe", id)

    assert Money.equal?(shipping, Money.new(:EUR, "9.90"))
  end

  test "a promotion code lowers a real checkout, and an expired checkout cannot be paid" do
    run = run_id()

    {:ok, %MishkaPay.Coupon{id: coupon_id, valid: true}} =
      MishkaPay.create_coupon(%{provider: "stripe", name: "Live 20", percent_off: 20})

    on_exit(fn -> MishkaPay.delete_coupon("stripe", coupon_id) end)

    assert {:ok,
            %MishkaPay.Coupon.PromotionCode{id: "promo_" <> _ = code_id, coupon_id: ^coupon_id}} =
             MishkaPay.create_promotion_code(%{
               provider: "stripe",
               coupon_id: coupon_id,
               code: "LIVE#{run}"
             })

    assert {:ok, %MishkaPay.Page{items: [%MishkaPay.Coupon.PromotionCode{id: ^code_id}]}} =
             MishkaPay.list_promotion_codes("stripe", nil, code: "LIVE#{run}")

    assert {:ok, %Checkout{id: id, status: :open, amount_total: total, amount_discount: discount}} =
             MishkaPay.checkout(%{
               provider: "stripe",
               items: [
                 %{
                   name: "Ebook",
                   amount: %{amount: "20.00", currency: "USD"},
                   tax_code: "txcd_10302000"
                 }
               ],
               success_url: "https://shop.test/thanks",
               cancel_url: "https://shop.test/cart",
               reference: "live-promo-#{run}",
               discounts: [%{promotion_code_id: code_id}],
               expires_at: DateTime.add(DateTime.utc_now(), 3600)
             })

    assert Money.equal?(discount, Money.new(:USD, "4.00"))
    assert Money.compare(total, Money.new(:USD, "20.00")) == :lt

    assert {:ok, %Checkout{status: :expired}} = MishkaPay.expire_checkout("stripe", id)
    assert {:ok, %Checkout{status: :expired, url: nil}} = MishkaPay.fetch_checkout("stripe", id)
    assert {:error, %Errors.Rejected{status: 400}} = MishkaPay.expire_checkout("stripe", id)

    assert {:ok, %MishkaPay.Coupon.PromotionCode{active: false}} =
             MishkaPay.update_promotion_code(%{provider: "stripe", id: code_id, active: false})
  end

  test "a product and its price live in Stripe's catalog, sell by price id, and lists page through" do
    run = run_id()

    assert {:ok, %MishkaPay.Product{id: product_id}} =
             MishkaPay.create_product(%{
               provider: "stripe",
               id: "live-#{run}",
               name: "Live ebook #{run}",
               tax_code: "txcd_10302000"
             })

    on_exit(fn -> MishkaPay.archive_product("stripe", product_id) end)

    assert {:ok, %MishkaPay.Price{id: price_id, product_id: ^product_id}} =
             MishkaPay.create_price(%{
               provider: "stripe",
               product_id: product_id,
               amount: %{amount: "12.00", currency: "USD"},
               lookup_key: "live-#{run}"
             })

    assert {:ok, %MishkaPay.Price{name: "Live ebook " <> _, amount: amount}} =
             MishkaPay.fetch_price("stripe", price_id)

    assert Money.equal?(amount, Money.new(:USD, "12.00"))

    assert {:ok, %MishkaPay.Page{items: [%MishkaPay.Price{id: ^price_id}]}} =
             MishkaPay.list_prices("stripe", nil, lookup_key: "live-#{run}")

    assert {:ok, %Checkout{id: checkout_id, status: :open, amount_total: total}} =
             MishkaPay.checkout(%{
               provider: "stripe",
               items: [%{id: price_id, quantity: 2}],
               success_url: "https://shop.test/thanks",
               cancel_url: "https://shop.test/cart",
               reference: "live-price-#{run}"
             })

    assert {:ok, %Checkout{items: [%MishkaPay.Price{} = sold]}} =
             MishkaPay.fetch_checkout("stripe", checkout_id)

    assert {sold.id, sold.product_id, sold.quantity, sold.name} ==
             {price_id, product_id, 2, "Live ebook #{run}"}

    assert Money.equal?(sold.amount, Money.new(:USD, "12.00"))

    assert Money.compare(total, Money.new(:USD, "12.00")) in [:eq, :gt]

    for list <- [
          &MishkaPay.list_products("stripe", nil, &1),
          &MishkaPay.list_payments("stripe", nil, &1),
          &MishkaPay.list_customers("stripe", nil, &1)
        ] do
      assert {:ok, %MishkaPay.Page{items: [first], has_more: true, next: next}} = list.(limit: 1)
      assert {:ok, %MishkaPay.Page{items: [second]}} = list.(limit: 1, after: next)
      assert first.id != second.id
      assert [_, _, _] = list |> MishkaPay.Page.stream() |> Enum.take(3)
    end

    assert {:ok, %MishkaPay.Price{active: false}} = MishkaPay.archive_price("stripe", price_id)
  end

  test "a price in other currencies opens a Checkout Session in EUR at its EUR amount, and a new price takes over its lookup key" do
    run = run_id()

    {:ok, %MishkaPay.Product{id: product_id}} =
      MishkaPay.create_product(%{
        provider: "stripe",
        name: "Live currencies #{run}",
        tax_code: "txcd_10302000"
      })

    price = %{
      provider: "stripe",
      product_id: product_id,
      amount: %{amount: "10.00", currency: "USD"},
      tax_behavior: :exclusive,
      lookup_key: "live-cur-#{run}",
      currency_options: [%{amount: "9.00", currency: "EUR"}, %{amount: "8.00", currency: "GBP"}]
    }

    assert {:ok, %MishkaPay.Price{id: price_id, currency_options: options}} =
             MishkaPay.create_price(price)

    on_exit(fn ->
      MishkaPay.archive_price("stripe", price_id)
      MishkaPay.archive_product("stripe", product_id)
    end)

    assert [{:EUR, eur}, {:GBP, gbp}] = options |> Enum.map(&{&1.currency, &1}) |> Enum.sort()
    assert Money.equal?(eur, Money.new(:EUR, "9.00"))
    assert Money.equal?(gbp, Money.new(:GBP, "8.00"))

    assert {:ok, %MishkaPay.Price{currency_options: [_, _]}} =
             MishkaPay.fetch_price("stripe", price_id)

    sale = %{
      provider: "stripe",
      items: [%{id: price_id, quantity: 1}],
      success_url: "https://shop.test/thanks",
      cancel_url: "https://shop.test/cart",
      reference: "live-cur-#{run}"
    }

    assert {:ok, %Checkout{id: checkout_id, amount_total: total}} =
             MishkaPay.checkout(Map.put(sale, :currency, "eur"))

    assert total.currency == :EUR
    assert Money.compare(total, Money.new(:EUR, "9.00")) in [:eq, :gt]

    assert {:ok, %Checkout{items: [%MishkaPay.Price{amount: sold}]}} =
             MishkaPay.fetch_checkout("stripe", checkout_id)

    assert Money.equal?(sold, Money.new(:EUR, "9.00"))

    assert {:error, %Errors.Rejected{}} =
             MishkaPay.checkout(
               %{sale | reference: "live-cur-jpy-#{run}"}
               |> Map.put(:currency, "jpy")
             )

    assert {:ok, %MishkaPay.Price{id: new_id}} =
             MishkaPay.create_price(
               %{
                 price
                 | currency_options: [%{amount: "9.50", currency: "EUR"}]
               }
               |> Map.put(:transfer_lookup_key, true)
             )

    on_exit(fn -> MishkaPay.archive_price("stripe", new_id) end)

    assert {:ok,
            %MishkaPay.Page{items: [%MishkaPay.Price{id: ^new_id, currency_options: [only]}]}} =
             MishkaPay.list_prices("stripe", nil, lookup_key: "live-cur-#{run}")

    assert Money.equal?(only, Money.new(:EUR, "9.50"))
  end

  # Some twenty Stripe calls in a row, against a sandbox that answers in seconds each.
  @tag timeout: 180_000
  test "a one-off bill is made with its items, opened, sent, paid by hand, and another voided or given up" do
    run = run_id()

    {:ok, %MishkaPay.Customer{id: customer_id}} =
      MishkaPay.create_customer(%{
        provider: "stripe",
        email: "bill-#{run}@example.com",
        reference: "bill-#{run}"
      })

    # Stripe's search index takes up to a minute; an older customer is found at once.
    assert {:ok, %MishkaPay.Page{}} =
             MishkaPay.search_customers("stripe", nil, email: "bill-#{run}@example.com")

    {:ok, %MishkaPay.Product{id: product_id}} =
      MishkaPay.create_product(%{provider: "stripe", name: "Live bill #{run}"})

    {:ok, %MishkaPay.Price{id: price_id}} =
      MishkaPay.create_price(%{
        provider: "stripe",
        product_id: product_id,
        amount: %{amount: "5.00", currency: "USD"}
      })

    on_exit(fn ->
      MishkaPay.archive_price("stripe", price_id)
      MishkaPay.archive_product("stripe", product_id)
    end)

    draft = fn reference ->
      %{
        provider: "stripe",
        customer_id: customer_id,
        collection: :send_invoice,
        days_until_due: 7,
        description: "Setup work",
        reference: reference,
        items: [
          %{name: "Setup", amount: %{amount: "120.00", currency: "USD"}, quantity: 2},
          %{id: price_id, quantity: 3}
        ]
      }
    end

    assert {:ok, %Invoice{id: invoice_id, status: :draft, total: total, reference: reference}} =
             MishkaPay.create_invoice(draft.("bill-#{run}-1"))

    assert reference == "bill-#{run}-1"
    assert Money.equal?(total, Money.new(:USD, "255.00"))

    assert {:ok, %Invoice{id: ^invoice_id}} = MishkaPay.create_invoice(draft.("bill-#{run}-1"))

    assert {:ok,
            %Invoice{status: :open, number: number, hosted_url: "https://" <> _, due_at: due}} =
             MishkaPay.finalize_invoice("stripe", invoice_id)

    assert number =~ ~r/\w+-\d+/
    assert %DateTime{} = due
    assert {:ok, %Invoice{status: :open}} = MishkaPay.send_invoice("stripe", invoice_id)

    assert {:ok, %Invoice{status: :paid}} =
             MishkaPay.pay_invoice("stripe", invoice_id, nil, out_of_band: true)

    {:ok, %Invoice{id: second}} = MishkaPay.create_invoice(draft.("bill-#{run}-2"))
    {:ok, _open} = MishkaPay.finalize_invoice("stripe", second)
    assert {:ok, %Invoice{status: :void}} = MishkaPay.void_invoice("stripe", second)

    {:ok, %Invoice{id: third}} = MishkaPay.create_invoice(draft.("bill-#{run}-3"))
    {:ok, _open} = MishkaPay.finalize_invoice("stripe", third)

    assert {:ok, %Invoice{status: :uncollectible}} =
             MishkaPay.mark_invoice_uncollectible("stripe", third)

    {:ok, %Invoice{id: fourth}} = MishkaPay.create_invoice(draft.("bill-#{run}-4"))
    assert :ok = MishkaPay.delete_invoice("stripe", fourth)
    assert {:error, %Errors.Rejected{}} = MishkaPay.fetch_invoice("stripe", fourth)
  end

  test "a schedule is made once per reference, changed, released, then made from its subscription and canceled with it",
       %{key: key} do
    run = run_id()

    {:ok, %MishkaPay.Customer{id: customer}} =
      MishkaPay.create_customer(%{provider: "stripe", email: "plan-#{run}@example.com"})

    {:ok, %MishkaPay.Product{id: product} = made} =
      MishkaPay.create_product(%{provider: "stripe", name: "Scheduled plan #{run}"})

    on_exit(fn ->
      archive(key, made)
      cleanup(key, &delete_customer(customer, &1))
    end)

    price = fn amount ->
      {:ok, %MishkaPay.Price{id: id}} =
        MishkaPay.create_price(%{
          provider: "stripe",
          product_id: product,
          amount: %{amount: amount, currency: "USD"},
          interval: :month
        })

      id
    end

    {intro, full} = {price.("5.00"), price.("19.00")}

    schedule = %{
      provider: "stripe",
      customer_id: customer,
      end_behavior: :cancel,
      reference: "plan-#{run}",
      phases: [
        %{items: [%{id: intro}], trial: true, iterations: 1, interval: :month},
        %{items: [%{id: full, quantity: 2}], iterations: 2, interval: :month}
      ]
    }

    assert {:ok,
            %MishkaPay.Subscription.Schedule{
              id: "sub_sched_" <> _ = id,
              status: :active,
              subscription_id: "sub_" <> _ = subscription,
              current_phase: 0,
              end_behavior: :cancel,
              reference: reference,
              phases: [first, second]
            }} = MishkaPay.create_subscription_schedule(schedule)

    assert reference == "plan-#{run}"
    assert {first.end_at, first.trial_end_at} == {second.start_at, second.start_at}
    assert [%{id: ^full, quantity: 2}] = second.items

    assert {:ok, %MishkaPay.Subscription.Schedule{id: ^id}} =
             MishkaPay.create_subscription_schedule(schedule)

    assert {:ok, %MishkaPay.Subscription.Schedule{id: ^id}} =
             MishkaPay.fetch_subscription_schedule("stripe", id)

    assert {:ok, %MishkaPay.Page{items: [%MishkaPay.Subscription.Schedule{id: ^id}]}} =
             MishkaPay.list_subscription_schedules("stripe", nil, customer_id: customer)

    assert {:ok, %MishkaPay.Subscription.Schedule{end_behavior: :release, phases: [kept, next]}} =
             MishkaPay.update_subscription_schedule(%{
               provider: "stripe",
               id: id,
               end_behavior: :release,
               phases: [
                 %{
                   items: [%{id: intro}],
                   start_at: first.start_at,
                   end_at: first.end_at,
                   trial_end_at: first.trial_end_at
                 },
                 %{items: [%{id: intro, quantity: 3}], iterations: 1, interval: :month}
               ]
             })

    assert kept.start_at == first.start_at
    assert [%{id: ^intro, quantity: 3}] = next.items

    assert {:ok,
            %MishkaPay.Subscription.Schedule{
              status: :released,
              released_subscription_id: ^subscription,
              released_at: %DateTime{}
            }} = MishkaPay.release_subscription_schedule("stripe", id)

    assert {:ok,
            %MishkaPay.Subscription.Schedule{
              id: from_id,
              status: :active,
              subscription_id: ^subscription,
              reference: "plan-from-" <> _,
              phases: [%{items: [%{id: ^intro}]} | _]
            }} =
             MishkaPay.create_subscription_schedule(%{
               provider: "stripe",
               subscription_id: subscription,
               reference: "plan-from-#{run}"
             })

    assert {:ok, %MishkaPay.Subscription.Schedule{id: ^from_id, status: :canceled}} =
             MishkaPay.cancel_subscription_schedule("stripe", from_id)

    assert {:ok, %Subscription{status: :canceled}} =
             MishkaPay.fetch_subscription("stripe", subscription)
  end

  test "subscriptions are made flexible with itemized proration discounts, or classic when asked",
       %{key: key} do
    run = run_id()

    {:ok, %MishkaPay.Customer{id: customer}} =
      MishkaPay.create_customer(%{provider: "stripe", email: "billing-#{run}@example.com"})

    {:ok, %MishkaPay.Product{id: product} = made} =
      MishkaPay.create_product(%{provider: "stripe", name: "Billing mode plan #{run}"})

    on_exit(fn ->
      archive(key, made)
      cleanup(key, &delete_customer(customer, &1))
    end)

    {:ok, %MishkaPay.Price{id: price}} =
      MishkaPay.create_price(%{
        provider: "stripe",
        product_id: product,
        amount: %{amount: "9.00", currency: "USD"},
        interval: :month
      })

    for billing <- [%{}, %{billing_mode: :classic}, %{proration_discounts: :included}] do
      assert {:ok, %Checkout{id: "cs_test_" <> _, status: :open}} =
               MishkaPay.checkout(
                 Map.merge(billing, %{
                   provider: "stripe",
                   mode: :subscription,
                   items: [%{id: price}],
                   success_url: "https://shop.test/welcome",
                   cancel_url: "https://shop.test/pricing",
                   merchant_of_record: false
                 })
               )
    end

    for {billing, read} <- [
          {%{}, %{"type" => "flexible", "flexible" => %{"proration_discounts" => "itemized"}}},
          {%{billing_mode: :classic}, %{"type" => "classic", "flexible" => nil}}
        ] do
      assert {:ok, %MishkaPay.Subscription.Schedule{id: id, subscription_id: subscription}} =
               MishkaPay.create_subscription_schedule(
                 Map.merge(billing, %{
                   provider: "stripe",
                   customer_id: customer,
                   end_behavior: :cancel,
                   phases: [
                     %{items: [%{id: price}], trial: true, iterations: 1, interval: :month}
                   ]
                 })
               )

      assert {:ok, %{"billing_mode" => schedule_mode}} =
               MishkaPay.request(%{provider: "stripe", path: "/v1/subscription_schedules/#{id}"})

      assert {:ok, %{"billing_mode" => subscription_mode}} =
               MishkaPay.request(%{provider: "stripe", path: "/v1/subscriptions/#{subscription}"})

      for mode <- [schedule_mode, subscription_mode],
          do: assert(Map.take(mode, ["type", "flexible"]) == read)

      assert {:ok, %MishkaPay.Subscription.Schedule{status: :canceled}} =
               MishkaPay.cancel_subscription_schedule("stripe", id)
    end
  end

  test "a credit note is previewed, made once per reference by line, listed and voided on an open bill, then made on a paid one",
       %{key: key} do
    run = run_id()

    {:ok, %MishkaPay.Customer{id: customer_id}} =
      MishkaPay.create_customer(%{provider: "stripe", email: "credit-#{run}@example.com"})

    on_exit(fn -> cleanup(key, &delete_customer(customer_id, &1)) end)

    {:ok, %Invoice{id: invoice_id}} =
      MishkaPay.create_invoice(%{
        provider: "stripe",
        customer_id: customer_id,
        collection: :send_invoice,
        reference: "credit-bill-#{run}",
        items: [
          %{name: "Seat", amount: %{amount: "30.00", currency: "USD"}, quantity: 2},
          %{name: "Setup", amount: %{amount: "50.00", currency: "USD"}}
        ]
      })

    {:ok, %Invoice{status: :open, lines: lines}} =
      MishkaPay.finalize_invoice("stripe", invoice_id)

    %{id: "il_" <> _ = seat_line} = Enum.find(lines, &(&1.description == "Seat"))

    note = %{
      provider: "stripe",
      invoice_id: invoice_id,
      lines: [%{invoice_line_id: seat_line, quantity: 1}],
      reason: :order_change,
      memo: "One seat less",
      reference: "credit-#{run}"
    }

    assert {:ok, %MishkaPay.CreditNote{amount: preview_amount, type: :pre_payment}} =
             MishkaPay.preview_credit_note(note)

    assert Money.equal?(preview_amount, Money.new(:USD, "30.00"))

    assert {:ok, %MishkaPay.CreditNote{id: "cn_" <> _ = id, status: :issued} = made} =
             MishkaPay.create_credit_note(note)

    assert {made.amount, made.reference, made.memo} ==
             {preview_amount, "credit-#{run}", "One seat less"}

    assert {:ok, %MishkaPay.CreditNote{id: ^id}} = MishkaPay.create_credit_note(note)

    assert {:ok, %MishkaPay.Page{items: [%MishkaPay.CreditNote{id: ^id}]}} =
             MishkaPay.list_credit_notes("stripe", nil, invoice_id: invoice_id)

    assert {:ok, %MishkaPay.Page{items: [%MishkaPay.CreditNote.Lines{} = line]}} =
             MishkaPay.list_credit_note_lines("stripe", id)

    assert {line.type, line.invoice_line_id, line.quantity, line.amount} ==
             {:invoice_line, seat_line, 1, Money.new(:USD, "30.00")}

    assert {:ok, %MishkaPay.CreditNote{id: ^id, status: :void, voided_at: %DateTime{}}} =
             MishkaPay.void_credit_note("stripe", id)

    assert {:ok, %Invoice{status: :paid}} =
             MishkaPay.pay_invoice("stripe", invoice_id, nil, out_of_band: true)

    ten = %{amount: "10.00", currency: "USD"}

    assert {:ok, %MishkaPay.CreditNote{type: :post_payment, out_of_band_amount: given} = paid} =
             MishkaPay.create_credit_note(%{
               provider: "stripe",
               invoice_id: invoice_id,
               amount: ten,
               out_of_band_amount: ten,
               reason: :product_unsatisfactory,
               reference: "credit-paid-#{run}"
             })

    assert {paid.status, given} == {:issued, Money.new(:USD, "10.00")}
  end

  test "a site's v1 webhook endpoint is made with every handled event, then checked and deleted" do
    url = "https://example.com/pay/webhooks/stripe/live-#{run_id()}"
    v1 = [api: :v1, events: :snapshot]

    assert {:ok,
            %WebhookEndpoint{id: "we_" <> _ = id, secret: "whsec_" <> _, api_version: version}} =
             WebhookEndpoint.ensure(nil, url, v1)

    on_exit(fn -> WebhookEndpoint.delete(nil, id) end)
    assert version == Stripe.version()
    assert {:ok, %{endpoint: %{id: ^id}, missing: []}} = WebhookEndpoint.check(nil, url, v1)
    assert {:ok, %WebhookEndpoint{id: ^id, secret: nil}} = WebhookEndpoint.ensure(nil, url, v1)
    assert :ok = WebhookEndpoint.delete(nil, id)
    assert {:ok, %{endpoint: nil}} = WebhookEndpoint.check(nil, url, v1)
  end

  test "a thin event destination is made with every thin event, read, turned off and on, and deleted" do
    url = "https://example.com/pay/webhooks/stripe/thin-#{run_id()}"

    assert {:ok,
            %WebhookEndpoint{
              id: "ed_" <> _ = id,
              api: :v2,
              events: :thin,
              url: ^url,
              status: :enabled,
              secret: "whsec_" <> _,
              events_from: ["@self"],
              api_version: nil
            }} = WebhookEndpoint.ensure(nil, url)

    on_exit(fn -> WebhookEndpoint.delete(nil, id) end)

    assert {:ok, %{endpoint: %WebhookEndpoint{id: ^id, secret: nil}, missing: []}} =
             WebhookEndpoint.check(nil, url)

    assert {:ok, %{endpoint: nil}} = WebhookEndpoint.check(nil, url, events: :snapshot)
    assert {:ok, %WebhookEndpoint{id: ^id, secret: nil}} = WebhookEndpoint.ensure(nil, url)
    assert {:ok, %WebhookEndpoint{id: ^id, status: :disabled}} = WebhookEndpoint.disable(nil, id)
    assert {:ok, %WebhookEndpoint{id: ^id, status: :enabled}} = WebhookEndpoint.enable(nil, id)
    assert :ok = WebhookEndpoint.delete(nil, id)
    assert {:ok, %{endpoint: nil}} = WebhookEndpoint.check(nil, url)
  end

  # Stripe keeps a snapshot destination made on API v2 as a webhook endpoint (`we_...`), changed
  # on either API.
  test "a snapshot event destination is rendered in the pinned API version" do
    url = "https://example.com/pay/webhooks/stripe/snapshot-#{run_id()}"

    assert {:ok, %WebhookEndpoint{id: "we_" <> _ = id, events: :snapshot, api_version: version}} =
             WebhookEndpoint.ensure(nil, url, events: :snapshot)

    on_exit(fn -> WebhookEndpoint.delete(nil, id) end)
    assert version == Stripe.version()

    assert {:ok, %{endpoint: %{id: ^id}, missing: []}} =
             WebhookEndpoint.check(nil, url, events: :snapshot)

    assert {:ok, %{endpoint: %{id: ^id}, missing: []}} =
             WebhookEndpoint.check(nil, url, events: :snapshot, api: :v1)

    assert :ok = WebhookEndpoint.delete(nil, id)
  end

  test "the account's thin events are listed from API v2, each the Event its webhook gives" do
    run = run_id()

    assert {:ok, %MishkaPay.Customer{id: customer_id}} =
             MishkaPay.create_customer(%{
               provider: "stripe",
               api: :v1,
               email: "thin-#{run}@example.com",
               reference: "thin-#{run}"
             })

    # Stripe's event list is eventually consistent: a new event may be missing for a moment, so
    # this checks how the day's listed events map, not that one just made is there yet.
    since = DateTime.add(DateTime.utc_now(), -86_400)

    assert {:ok, %MishkaPay.Page{items: [_ | _] = events}} =
             MishkaPay.list_events("stripe", nil, since: since, types: ["v1.customer.created"])

    # A customer made on Accounts v2 is named by its account; a v1 one by itself.
    assert Enum.all?(events, &listed_customer_event?/1)

    assert {:ok, %MishkaPay.Page{items: about}} =
             MishkaPay.list_events("stripe", nil, since: since, object_id: customer_id)

    assert Enum.all?(about, &(&1.object_id == customer_id))

    assert {:error, %MishkaPay.Errors.Invalid{}} =
             MishkaPay.list_events("stripe", nil, object_id: customer_id, events: :snapshot)

    assert {:ok, %MishkaPay.Page{items: [_ | _]}} =
             MishkaPay.list_events("stripe", nil, since: since, events: :snapshot)
  end

  defp listed_customer_event?(%MishkaPay.Event{
         id: "evt_" <> _,
         type: "customer.created",
         object_type: "customer",
         object_id: "cus_" <> _ = object_id,
         customer_id: customer_id
       }),
       do: customer_id == object_id or match?("acct_" <> _, customer_id)

  defp listed_customer_event?(_event), do: false

  test "currencies Stripe counts differently from ISO 4217 are priced and read back as given" do
    run = run_id()

    assert {:ok, %MishkaPay.Product{id: product_id}} =
             MishkaPay.create_product(%{provider: "stripe", name: "Live currencies #{run}"})

    on_exit(fn -> MishkaPay.archive_product("stripe", product_id) end)

    for {currency, amount} <- [
          {"ISK", "500"},
          {"UGX", "3000"},
          {"MGA", "10000"},
          {"HUF", "175.50"}
        ] do
      assert {:ok, %MishkaPay.Price{id: price_id, amount: made}} =
               MishkaPay.create_price(%{
                 provider: "stripe",
                 product_id: product_id,
                 amount: %{amount: amount, currency: currency}
               })

      assert {:ok, %MishkaPay.Price{amount: read}} = MishkaPay.fetch_price("stripe", price_id)
      assert Money.equal?(made, Money.new(currency, amount))
      assert Money.equal?(read, Money.new(currency, amount))
      MishkaPay.archive_price("stripe", price_id)
    end
  end

  test "a one-time payment link, a checkout with its invoice, and prices that hold or add the tax" do
    run = run_id()

    {:ok, %MishkaPay.Product{id: product_id}} =
      MishkaPay.create_product(%{
        provider: "stripe",
        id: "live-link-#{run}",
        name: "Live link #{run}",
        tax_code: "txcd_10302000"
      })

    on_exit(fn -> MishkaPay.archive_product("stripe", product_id) end)

    assert {:ok, %MishkaPay.Price{id: price_id, tax_behavior: :exclusive}} =
             MishkaPay.create_price(%{
               provider: "stripe",
               product_id: product_id,
               amount: %{amount: "15.00", currency: "USD"},
               tax_behavior: :exclusive
             })

    assert {:ok,
            %MishkaPay.PaymentLink{
              id: "plink_" <> _ = link_id,
              url: "https://buy.stripe.com/" <> _,
              active: true,
              max_purchases: 1,
              purchases: 0,
              inactive_message: "Sold out",
              invoice: true
            } = link} =
             MishkaPay.create_payment_link(%{
               provider: "stripe",
               items: [%{id: price_id, quantity: 1}],
               success_url: "https://shop.test/thanks",
               max_purchases: 1,
               inactive_message: "Sold out",
               quantity_max: 3,
               invoice: true,
               customer_creation: :always
             })

    assert MishkaPay.PaymentLink.url(link, reference: "order-#{run}") =~
             "client_reference_id=order-"

    assert {:ok,
            %MishkaPay.PaymentLink{
              items: [%MishkaPay.Price{id: ^price_id}],
              quantity_min: nil,
              quantity_max: 3
            }} = MishkaPay.fetch_payment_link("stripe", link_id)

    assert {:ok, %MishkaPay.PaymentLink{active: false, max_purchases: 5}} =
             MishkaPay.update_payment_link(%{
               provider: "stripe",
               id: link_id,
               active: false,
               max_purchases: 5
             })

    assert {:ok, %Checkout{status: :open, invoice: true}} =
             MishkaPay.checkout(%{
               provider: "stripe",
               items: [%{id: price_id}],
               success_url: "https://shop.test/thanks",
               cancel_url: "https://shop.test/cart",
               reference: "live-invoice-#{run}",
               invoice: true
             })

    MishkaPay.Test.put_keys("stripe", %{
      secret_key: System.fetch_env!("STRIPE_SECRET_KEY"),
      automatic_tax: true
    })

    assert {:ok, %Checkout{status: :open}} =
             MishkaPay.checkout(%{
               provider: "stripe",
               items: [
                 %{
                   name: "Tax included",
                   amount: %{amount: "20.00", currency: "EUR"},
                   tax_code: "txcd_10302000",
                   tax_behavior: :inclusive
                 }
               ],
               success_url: "https://shop.test/thanks",
               cancel_url: "https://shop.test/cart",
               reference: "live-inclusive-#{run}"
             })

    MishkaPay.archive_price("stripe", price_id)
  end

  test "a checkout asks for a phone and questions, with a description and statement suffix, and a trial may start without a card" do
    assert {:ok, %Checkout{id: id, status: :open}} =
             MishkaPay.checkout(%{
               provider: "stripe",
               items: [%{name: "Workshop seat", amount: %{amount: "30", currency: "USD"}}],
               success_url: "https://shop.test/thanks",
               cancel_url: "https://shop.test/cart",
               phone: true,
               description: "Workshop order",
               statement_suffix: "WORKSHOP",
               merchant_of_record: false,
               submit_type: :book,
               fields: [
                 %{key: "certname", label: "Name on the certificate"},
                 %{
                   key: "seat",
                   label: "Seat",
                   type: :dropdown,
                   options: [%{value: "front", label: "Front"}, %{value: "back", label: "Back"}]
                 }
               ]
             })

    assert {:ok, %Checkout{field_values: %{"certname" => nil, "seat" => nil}}} =
             MishkaPay.fetch_checkout("stripe", id)

    assert {:ok, %Checkout{status: :open}} =
             MishkaPay.checkout(%{
               provider: "stripe",
               mode: :subscription,
               items: [%{name: "Pro", amount: %{amount: "9", currency: "USD"}, interval: :month}],
               trial_days: 7,
               card_required: false,
               merchant_of_record: false,
               success_url: "https://shop.test/thanks",
               cancel_url: "https://shop.test/plans"
             })
  end

  test "a saved card is listed, read, made the default and taken off, and a setup checkout opens for one",
       %{key: key} do
    run = run_id()

    {:ok, %MishkaPay.Customer{id: customer_id}} =
      MishkaPay.create_customer(%{
        provider: "stripe",
        email: "cards-#{run}@example.com",
        reference: "cards-live-#{run}"
      })

    {200, %{"id" => "pm_" <> _ = card}} =
      stripe(
        key,
        :post,
        "/v1/payment_methods/pm_card_visa/attach",
        Map.new([Stripe.Mapper.customer_param(customer_id)])
      )

    assert {:ok,
            %MishkaPay.Page{
              items: [
                %MishkaPay.Customer.PaymentMethod{
                  id: ^card,
                  customer_id: ^customer_id,
                  type: "card",
                  card_brand: "visa",
                  card_last4: "4242"
                }
              ]
            }} = MishkaPay.list_payment_methods("stripe", nil, customer_id: customer_id)

    assert {:ok, %MishkaPay.Customer.PaymentMethod{id: ^card, card_exp_year: year}} =
             MishkaPay.fetch_payment_method("stripe", card)

    assert year > 2000

    assert {:ok, %MishkaPay.Customer{id: ^customer_id, default_payment_method: ^card}} =
             MishkaPay.set_default_payment_method("stripe", customer_id, card)

    assert {:ok, %MishkaPay.Customer.PaymentMethod{id: ^card, customer_id: nil}} =
             MishkaPay.detach_payment_method("stripe", card)

    assert {:ok, %MishkaPay.Page{items: []}} =
             MishkaPay.list_payment_methods("stripe", nil, customer_id: customer_id)

    setup = %{
      provider: "stripe",
      mode: :setup,
      currency: "usd",
      success_url: "https://shop.test/saved",
      cancel_url: "https://shop.test/account",
      reference: "card-live-#{run}"
    }

    assert {:ok, %Checkout{id: "cs_test_" <> _ = id, status: :open, url: "https://" <> _}} =
             MishkaPay.checkout(Map.put(setup, :customer, %{id: customer_id}))

    assert {:ok, %Checkout{id: ^id, status: :open, reference: "card-live-" <> _} = read} =
             MishkaPay.fetch_checkout("stripe", id)

    assert {read.customer.id, read.payment_method_id} == {customer_id, nil}

    assert {:ok, %Checkout{id: "cs_test_" <> _, status: :open}} =
             MishkaPay.checkout(%{setup | reference: "card-live-new-#{run}"})
  end

  # An on_exit callback runs in its own process, without the test's keys or HTTP stub: it calls
  # the adapter itself, with the test key and a stub of its own.
  defp cleanup(key, call) do
    MishkaPay.Test.stub_http(&StripeMock.forward(&1, "https://api.stripe.com"))
    assert {:ok, _done} = call.(%MishkaPay.Credentials{provider: "stripe", secret_key: key})
  end

  defp archive(key, %MishkaPay.Product{id: id}),
    do: cleanup(key, &Stripe.update_product(%MishkaPay.Product{id: id, active: false}, &1))

  test "a high-volume report is refused on a sandbox key, since Stripe's stream counts live usage only" do
    assert {:error, %Errors.Invalid{errors: [%{field: :stream}]}} =
             MishkaPay.report_usage(%{
               provider: "stripe",
               event_name: "mishka_pay_stream",
               customer_id: "cus_any",
               value: 2,
               stream: true
             })
  end

  test "a meter counts a customer's usage once per reference, a metered price bills it, and the meter is turned off",
       %{key: key} do
    run = run_id()
    event = "mishka_pay_live_#{run}"

    assert {:ok,
            %MishkaPay.Meter{
              id: "mtr_" <> _ = meter_id,
              event_name: ^event,
              aggregation: :sum,
              status: :active
            }} =
             MishkaPay.create_meter(%{provider: "stripe", name: "Live #{run}", event_name: event})

    # A meter is never deleted, only turned off.
    on_exit(fn ->
      cleanup(key, fn keys ->
        case Stripe.deactivate_meter(meter_id, keys) do
          {:error, %Errors.Rejected{message: "meter_already_deactivated"}} -> {:ok, :inactive}
          answer -> answer
        end
      end)
    end)

    assert %MishkaPay.Meter{id: ^meter_id} =
             (&MishkaPay.list_meters("stripe", nil, Keyword.merge([status: :active], &1)))
             |> MishkaPay.Page.stream()
             |> Enum.find(&(&1.id == meter_id))

    {:ok, %MishkaPay.Customer{id: customer_id}} =
      MishkaPay.create_customer(%{
        provider: "stripe",
        api: :v1,
        email: "usage-#{run}@example.com"
      })

    now = DateTime.utc_now()

    usage = %{
      provider: "stripe",
      event_name: event,
      customer_id: customer_id,
      value: 3,
      at: DateTime.add(now, -120),
      reference: "use-#{run}-1"
    }

    assert {:ok, %MishkaPay.Usage{id: "mishka_pay-usage-" <> _ = first}} =
             MishkaPay.report_usage(usage)

    assert {:ok, %MishkaPay.Usage{id: ^first}} = MishkaPay.report_usage(usage)

    assert {:ok, %MishkaPay.Usage{id: second}} =
             MishkaPay.report_usage(%{usage | value: "1.5", reference: "use-#{run}-2"})

    refute second == first

    # Stripe counts reports a little after they come in: the value is what it has counted so far.
    assert {:ok,
            %MishkaPay.Usage.Summary{
              meter_id: ^meter_id,
              customer_id: ^customer_id,
              value: value,
              from: %DateTime{},
              to: %DateTime{}
            }} =
             MishkaPay.usage_summary(
               "stripe",
               meter_id,
               customer_id,
               DateTime.add(now, -3600),
               DateTime.add(now, 60)
             )

    # None, the first report, or both; Stripe may answer a whole number as a float.
    assert Enum.any?([0, 3, 4.5], &(&1 == value)), inspect(value)

    {:ok, %MishkaPay.Product{id: product_id} = product} =
      MishkaPay.create_product(%{provider: "stripe", name: "Live usage #{run}"})

    on_exit(fn -> archive(key, product) end)

    assert {:ok, %MishkaPay.Price{id: price_id, meter_id: ^meter_id, interval: :month}} =
             MishkaPay.create_price(%{
               provider: "stripe",
               product_id: product_id,
               amount: %{amount: "0.05", currency: "USD"},
               interval: :month,
               meter_id: meter_id
             })

    on_exit(fn ->
      cleanup(key, &Stripe.update_price(%MishkaPay.Price{id: price_id, active: false}, &1))
    end)

    assert {:ok, %MishkaPay.Price{meter_id: ^meter_id}} =
             MishkaPay.fetch_price("stripe", price_id)

    assert {:ok, %MishkaPay.Meter{id: ^meter_id, status: :inactive}} =
             MishkaPay.deactivate_meter("stripe", meter_id)
  end

  test "a meter is read and renamed, a wrong report is taken back once, and the meter is turned off and on again",
       %{key: key} do
    run = run_id()
    event = "mishka_pay_fix_#{run}"

    {:ok, %MishkaPay.Meter{id: meter_id}} =
      MishkaPay.create_meter(%{provider: "stripe", name: "Fix #{run}", event_name: event})

    on_exit(fn ->
      cleanup(key, fn keys ->
        case Stripe.deactivate_meter(meter_id, keys) do
          {:error, %Errors.Rejected{}} -> {:ok, :inactive}
          answer -> answer
        end
      end)
    end)

    {:ok, %MishkaPay.Customer{id: customer_id}} =
      MishkaPay.create_customer(%{provider: "stripe", api: :v1, email: "fix-#{run}@example.com"})

    on_exit(fn -> cleanup(key, &delete_customer(customer_id, &1)) end)

    assert {:ok, %MishkaPay.Meter{id: ^meter_id, name: "Fix " <> _, event_name: ^event}} =
             MishkaPay.fetch_meter("stripe", meter_id)

    renamed = "Renamed #{run}"

    assert {:ok, %MishkaPay.Meter{id: ^meter_id, name: ^renamed, event_name: ^event}} =
             MishkaPay.update_meter(%{provider: "stripe", id: meter_id, name: renamed})

    {:ok, %MishkaPay.Usage{id: usage_id}} =
      MishkaPay.report_usage(%{
        provider: "stripe",
        event_name: event,
        customer_id: customer_id,
        value: 5,
        reference: "wrong-#{run}"
      })

    cancel = %{provider: "stripe", event_name: event, usage_id: usage_id}

    assert {:ok, %MishkaPay.Usage.Cancellation{status: status, usage_id: ^usage_id}} =
             MishkaPay.cancel_usage(cancel)

    assert status in [:pending, :complete]

    assert {:ok, %MishkaPay.Usage.Cancellation{usage_id: ^usage_id}} =
             MishkaPay.cancel_usage(cancel)

    assert {:ok, %MishkaPay.Meter{status: :inactive}} =
             MishkaPay.deactivate_meter("stripe", meter_id)

    assert {:ok, %MishkaPay.Meter{id: ^meter_id, status: :active}} =
             MishkaPay.reactivate_meter("stripe", meter_id)
  end

  # Stripe's API makes no early fraud warning or review on demand: a warning comes from a card
  # issuer, and a review only from a Radar rule the account must have. What can be checked live is
  # that both lists are read, and that a warning or review that is not there is refused plainly.
  test "early fraud warnings and open reviews are listed, and one that does not exist is a plain rejection" do
    assert {:ok, %MishkaPay.Page{items: warnings}} =
             MishkaPay.list_fraud_warnings("stripe", nil, limit: 5)

    assert Enum.all?(warnings, &match?(%MishkaPay.Payment.FraudWarning{id: "issfr_" <> _}, &1))

    assert {:ok, %MishkaPay.Page{items: reviews}} = MishkaPay.list_fraud_reviews("stripe", nil)

    assert Enum.all?(
             reviews,
             &match?(%MishkaPay.Payment.FraudReview{id: "prv_" <> _, open: true}, &1)
           )

    assert {:error, %Errors.Rejected{status: 404, code: "resource_missing"}} =
             MishkaPay.fetch_fraud_warning("stripe", "issfr_doesnotexist")

    assert {:error, %Errors.Rejected{status: 404, code: "resource_missing"}} =
             MishkaPay.approve_fraud_review("stripe", "prv_doesnotexist")
  end

  test "a feature is attached to a product, and a customer who bought nothing has no entitlements",
       %{key: key} do
    run = run_id()

    assert {:ok, %MishkaPay.Feature{id: "feat_" <> _ = feature_id, active: true}} =
             MishkaPay.create_feature(%{
               provider: "stripe",
               name: "Live #{run}",
               lookup_key: "mishka-pay-live-#{run}"
             })

    # A feature is never deleted, only turned off.
    on_exit(fn ->
      cleanup(key, fn keys ->
        path = "/v1/entitlements/features/#{feature_id}"
        Stripe.request(:post, path, %{"active" => false}, keys)
      end)
    end)

    {:ok, %MishkaPay.Product{id: product_id} = product} =
      MishkaPay.create_product(%{provider: "stripe", name: "Live feature #{run}"})

    on_exit(fn -> archive(key, product) end)

    assert {:ok, %MishkaPay.Feature{id: ^feature_id, lookup_key: "mishka-pay-live-" <> _}} =
             MishkaPay.attach_feature("stripe", product_id, feature_id)

    {:ok, %MishkaPay.Customer{id: customer_id}} =
      MishkaPay.create_customer(%{
        provider: "stripe",
        api: :v1,
        email: "feature-#{run}@example.com"
      })

    assert {:ok, %MishkaPay.Page{items: [], has_more: false}} =
             MishkaPay.list_entitlements("stripe", customer_id)
  end

  test "the balance is read, and its transactions page through, by type, with net as amount less fee" do
    assert {:ok, %MishkaPay.Balance{available: [_ | _] = available, pending: pending}} =
             MishkaPay.fetch_balance("stripe")

    assert Enum.all?(available ++ pending, &match?(%Money{}, &1))

    assert {:ok, %MishkaPay.Page{items: [_, _] = items, has_more: true, next: next}} =
             MishkaPay.list_balance_transactions("stripe", nil, limit: 2)

    for %MishkaPay.Balance.Transaction{id: "txn_" <> _} = txn <- items do
      assert Money.equal?(txn.net, Money.sub!(txn.amount, txn.fee))
      assert txn.status in [:available, :pending]
      assert %DateTime{} = txn.created_at
    end

    assert {:ok, %MishkaPay.Page{items: [%MishkaPay.Balance.Transaction{id: later} | _]}} =
             MishkaPay.list_balance_transactions("stripe", nil, limit: 2, after: next)

    refute later in Enum.map(items, & &1.id)

    assert {:ok, %MishkaPay.Page{items: [_ | _] = charges}} =
             MishkaPay.list_balance_transactions("stripe", nil, type: "charge", limit: 3)

    assert Enum.all?(charges, &(&1.type == "charge" and is_binary(&1.source_id)))
  end

  test "a customer's balance takes credit once per reference, then a debit, and lists both" do
    run = run_id()

    {:ok, %MishkaPay.Customer{id: customer_id}} =
      MishkaPay.create_customer(%{provider: "stripe", email: "credit-#{run}@example.com"})

    credit = fn ->
      MishkaPay.adjust_customer_balance(
        "stripe",
        customer_id,
        %{amount: "-5.00", currency: "USD"},
        nil,
        description: "Sorry for the outage",
        reference: "ticket-#{run}"
      )
    end

    assert {:ok,
            %MishkaPay.Customer.BalanceTransaction{
              id: "cbtxn_" <> _ = credit_id,
              customer_id: ^customer_id,
              amount: amount,
              ending_balance: after_credit,
              type: "adjustment",
              description: "Sorry for the outage",
              reference: "ticket-" <> _
            }} = credit.()

    assert Money.equal?(amount, Money.new(:USD, "-5.00"))
    assert Money.equal?(after_credit, Money.new(:USD, "-5.00"))
    assert {:ok, %MishkaPay.Customer.BalanceTransaction{id: ^credit_id}} = credit.()

    assert {:ok, %MishkaPay.Customer.BalanceTransaction{id: debit_id, ending_balance: ending}} =
             MishkaPay.adjust_customer_balance("stripe", customer_id, Money.new(:USD, "2.00"))

    assert Money.equal?(ending, Money.new(:USD, "-3.00"))

    assert {:ok,
            %MishkaPay.Page{
              items: [
                %MishkaPay.Customer.BalanceTransaction{id: ^debit_id},
                %MishkaPay.Customer.BalanceTransaction{id: ^credit_id}
              ]
            }} = MishkaPay.list_customer_balance("stripe", customer_id)
  end

  test "the setup check takes the sandbox keys" do
    assert {:keys_accepted, :ok} = List.keyfind(MishkaPay.Check.run([]), :keys_accepted, 0)
  end

  test "a payment that does not exist is a rejection" do
    assert {:error, %Errors.Rejected{status: 404, code: "resource_missing"}} =
             MishkaPay.fetch_payment("stripe", "pi_doesnotexist")
  end

  # Stripe and PayPal keep codes, lookup keys and idempotency keys between runs; a counter alone
  # starts again each run, so the run's time makes every name new.
  test "a raw call makes a customer once per reference in another API version, reads it expanded and deletes it",
       %{key: key} do
    run = run_id()

    made = %{
      provider: "stripe",
      method: :post,
      path: "/v1/customers",
      params: %{"email" => "raw-#{run}@example.com", "metadata" => %{"run" => run}},
      reference: "raw-#{run}",
      options: %{api_version: "2025-03-31.basil", expand: ["invoice_settings"]}
    }

    assert {:ok, %{"object" => "customer", "id" => "cus_" <> _ = id} = customer} =
             MishkaPay.request(made)

    on_exit(fn ->
      cleanup(key, fn keys ->
        case Stripe.delete_customer(id, keys) do
          {:error, %Errors.Rejected{code: "resource_missing"}} -> {:ok, :gone}
          answer -> with :ok <- answer, do: {:ok, :deleted}
        end
      end)
    end)

    assert customer["metadata"] == %{"run" => run}
    assert {:ok, %{"id" => ^id}} = MishkaPay.request(made)

    assert {:ok, %{"id" => ^id, "test_clock" => nil}} =
             MishkaPay.request(%{
               provider: "stripe",
               path: "/v1/customers/#{id}",
               options: %{expand: ["test_clock"]}
             })

    assert {:ok, %{"object" => "balance"}} =
             MishkaPay.request(%{provider: "stripe", path: "/v1/balance"})

    assert {:ok, %{"id" => ^id, "deleted" => true}} =
             MishkaPay.request(%{
               provider: "stripe",
               method: :delete,
               path: "/v1/customers/#{id}"
             })

    assert {:error, %Errors.Invalid{errors: [%{field: :path}]}} =
             MishkaPay.request(%{provider: "stripe", path: "//evil.example/v1/balance"})
  end

  # Mastercard, as every payment of this file: the test Visa card is the one a person refunds as
  # fraudulent by hand in a sandbox, which puts it on the Radar block list and blocks its charges.
  test "a payment intent is made once, changed, confirmed on the server with a test card and read as a payment; a held one is let go",
       %{key: key} do
    run = run_id()

    {:ok, %MishkaPay.Customer{id: customer}} =
      MishkaPay.create_customer(%{provider: "stripe", email: "intent-#{run}@example.com"})

    on_exit(fn -> cleanup(key, &delete_customer(customer, &1)) end)

    intent = %{
      provider: "stripe",
      amount: %{amount: "12.00", currency: "USD"},
      customer_id: customer,
      setup_future_usage: :off_session,
      reference: "intent-#{run}",
      owner: "user-#{run}"
    }

    assert {:ok,
            %MishkaPay.PaymentIntent{
              id: "pi_" <> _ = id,
              status: :requires_payment_method,
              client_secret: "pi_" <> _
            }} = MishkaPay.create_payment_intent(intent)

    assert {:ok, %MishkaPay.PaymentIntent{id: ^id}} = MishkaPay.create_payment_intent(intent)

    assert {:ok, %MishkaPay.PaymentIntent{id: ^id, amount: amount}} =
             MishkaPay.update_payment_intent(%{
               provider: "stripe",
               id: id,
               amount: %{amount: "15.00", currency: "USD"}
             })

    assert Money.equal?(amount, Money.new(:USD, "15.00"))

    assert {:ok,
            %MishkaPay.PaymentIntent{id: ^id, status: :succeeded, payment_method_id: "pm_" <> _}} =
             MishkaPay.confirm_payment_intent("stripe", id, nil,
               payment_method_id: "pm_card_mastercard",
               return_url: "https://shop.test/paid"
             )

    reference = "intent-#{run}"
    owner = "user-#{run}"

    assert {:ok, %Payment{id: ^id, status: :paid, reference: ^reference, owner: ^owner}} =
             MishkaPay.fetch_payment("stripe", id)

    assert {:ok, %MishkaPay.PaymentIntent{id: held, capture: :manual}} =
             MishkaPay.create_payment_intent(%{
               provider: "stripe",
               amount: %{amount: "5.00", currency: "USD"},
               capture: :manual,
               payment_method_id: "pm_card_mastercard"
             })

    assert {:ok, %MishkaPay.PaymentIntent{status: :requires_capture}} =
             MishkaPay.confirm_payment_intent("stripe", held, nil,
               return_url: "https://shop.test/paid"
             )

    assert {:ok, %MishkaPay.PaymentIntent{id: ^held, status: :canceled}} =
             MishkaPay.cancel_payment_intent("stripe", held)
  end

  test "a payment taken at once is Stripe's automatic_async, or its older automatic when asked, on an intent and a checkout, and reads back as automatic" do
    for {capture, sent} <- [{:automatic, "automatic_async"}, {:automatic_sync, "automatic"}] do
      assert {:ok, %MishkaPay.PaymentIntent{id: id, capture: :automatic}} =
               MishkaPay.create_payment_intent(%{
                 provider: "stripe",
                 amount: %{amount: "7.00", currency: "USD"},
                 capture: capture,
                 payment_method_id: "pm_card_mastercard"
               })

      assert {:ok, %{"capture_method" => ^sent}} =
               MishkaPay.request(%{provider: "stripe", path: "/v1/payment_intents/#{id}"})

      assert {:ok, %MishkaPay.PaymentIntent{id: ^id, status: :succeeded, capture: :automatic}} =
               MishkaPay.confirm_payment_intent("stripe", id, nil,
                 return_url: "https://shop.test/paid"
               )

      assert {:ok, %Payment{id: ^id, status: :paid}} = MishkaPay.fetch_payment("stripe", id)

      for invoice <- [false, true] do
        assert {:ok, %Checkout{id: "cs_test_" <> _, status: :open}} =
                 MishkaPay.checkout(%{
                   provider: "stripe",
                   items: [%{name: "Ebook", amount: %{amount: "19.99", currency: "USD"}}],
                   success_url: "https://shop.test/thanks",
                   cancel_url: "https://shop.test/cart",
                   capture: capture,
                   invoice: invoice,
                   merchant_of_record: false
                 })
      end
    end
  end

  test "a setup intent saves a test card on a customer without a charge; another is canceled",
       %{key: key} do
    run = run_id()

    {:ok, %MishkaPay.Customer{id: customer}} =
      MishkaPay.create_customer(%{provider: "stripe", email: "setup-#{run}@example.com"})

    on_exit(fn -> cleanup(key, &delete_customer(customer, &1)) end)

    assert {:ok,
            %MishkaPay.SetupIntent{
              id: "seti_" <> _ = id,
              status: :requires_payment_method,
              client_secret: "seti_" <> _,
              reference: "card-" <> _
            }} =
             MishkaPay.create_setup_intent(%{
               provider: "stripe",
               customer_id: customer,
               usage: :off_session,
               reference: "card-#{run}"
             })

    assert {:ok, %MishkaPay.SetupIntent{id: ^id, status: :succeeded, payment_method_id: method}} =
             MishkaPay.confirm_setup_intent("stripe", id, nil,
               payment_method_id: "pm_card_mastercard",
               return_url: "https://shop.test/saved"
             )

    assert {:ok, %MishkaPay.Page{items: [%MishkaPay.Customer.PaymentMethod{id: ^method}]}} =
             MishkaPay.list_payment_methods("stripe", nil, customer_id: customer)

    assert {:ok, %MishkaPay.SetupIntent{id: other}} =
             MishkaPay.create_setup_intent(%{provider: "stripe", customer_id: customer})

    assert {:ok, %MishkaPay.SetupIntent{id: ^other, status: :canceled}} =
             MishkaPay.cancel_setup_intent("stripe", other)
  end

  test "a tax rate is made once, put on a checkout's line and a pending charge, and archived; a registration is added and ended; the settings are read and set as they were",
       %{key: key} do
    run = run_id()

    rate = %{
      provider: "stripe",
      display_name: "Live VAT",
      percentage: "19",
      inclusive: false,
      country: "DE",
      jurisdiction: "DE",
      tax_type: "vat",
      reference: "rate-#{run}"
    }

    assert {:ok, %MishkaPay.TaxRate{id: "txr_" <> _ = id, active: true, inclusive: false} = made} =
             MishkaPay.create_tax_rate(rate)

    on_exit(fn ->
      cleanup(
        key,
        &Stripe.update_tax_rate(%MishkaPay.TaxRate{provider: "stripe", id: id, active: false}, &1)
      )
    end)

    assert Decimal.equal?(made.percentage, 19)

    assert {:ok, %MishkaPay.TaxRate{id: ^id, reference: "rate-" <> _}} =
             MishkaPay.create_tax_rate(rate)

    assert {:ok, %MishkaPay.TaxRate{id: ^id, description: "Made by a live test"}} =
             MishkaPay.update_tax_rate(%{
               provider: "stripe",
               id: id,
               description: "Made by a live test"
             })

    assert {:ok, %Checkout{status: :open}} =
             MishkaPay.checkout(%{
               provider: "stripe",
               items: [
                 %{name: "Ebook", amount: %{amount: "10", currency: "EUR"}, tax_rate_ids: [id]}
               ],
               success_url: "https://shop.test/thanks",
               cancel_url: "https://shop.test/cart",
               merchant_of_record: false,
               automatic_tax: false,
               reference: "rated-#{run}"
             })

    {:ok, %MishkaPay.Customer{id: customer}} =
      MishkaPay.create_customer(%{provider: "stripe", email: "rated-#{run}@example.com"})

    on_exit(fn -> cleanup(key, &delete_customer(customer, &1)) end)

    assert {:ok, %MishkaPay.Invoice.Item{tax_rate_ids: [^id]}} =
             MishkaPay.create_invoice_item(%{
               provider: "stripe",
               customer_id: customer,
               name: "Setup",
               amount: %{amount: "20", currency: "EUR"},
               tax_rate_ids: [id]
             })

    assert {:ok, %MishkaPay.TaxRate{id: ^id, active: false}} =
             MishkaPay.update_tax_rate(%{provider: "stripe", id: id, active: false})

    assert {:ok, %MishkaPay.Page{items: archived}} =
             MishkaPay.list_tax_rates("stripe", nil, active: false, limit: 100)

    assert Enum.any?(archived, &(&1.id == id))

    # Stripe takes one registration in a country at a time and ends one only after it started, so
    # this run's starts when an earlier run's ends (now, when none still runs) and ends a minute
    # after it starts, always ahead of the request that sets it.
    starts = earlier_end("IS")

    assert {:ok,
            %MishkaPay.TaxSettings.Registration{
              id: "taxreg_" <> _ = registration,
              status: status,
              active_from: %DateTime{} = from
            }} =
             MishkaPay.create_tax_registration(%{
               provider: "stripe",
               country: "IS",
               type: "standard",
               active_from: starts
             })

    assert status == ((starts && :scheduled) || :active)
    on_exit(fn -> cleanup(key, &end_registration(registration, &1)) end)
    ends = from |> DateTime.add(60) |> DateTime.truncate(:second)

    assert {:ok,
            %MishkaPay.TaxSettings.Registration{
              id: ^registration,
              country: "IS",
              type: "standard",
              expires_at: ^ends
            }} = MishkaPay.expire_tax_registration("stripe", registration, nil, at: ends)

    assert {:ok, %MishkaPay.Page{items: registrations}} =
             MishkaPay.list_tax_registrations("stripe", nil, status: :all, limit: 100)

    assert Enum.any?(registrations, &(&1.id == registration))

    assert {:ok, %MishkaPay.TaxSettings{status: status} = settings} =
             MishkaPay.fetch_tax_settings("stripe")

    assert status in [:active, :pending]

    assert {:ok, %MishkaPay.TaxSettings{status: ^status}} =
             MishkaPay.update_tax_settings(%{
               provider: "stripe",
               tax_code: settings.tax_code,
               tax_behavior: settings.tax_behavior
             })
  end

  # When the last registration an earlier run left in `country` ends, if it still runs or waits.
  # A form's date of today is its midnight, which Stripe refuses as a past start: the call sends it as
  # `now`. Stripe takes one registration in a country at a time, so while an earlier run's still
  # ends, only the refusal of an earlier day is checked.
  test "a tax registration from today's midnight starts now, and one from yesterday is refused before Stripe",
       %{key: key} do
    midnight = DateTime.new!(Date.utc_today(), ~T[00:00:00], "Etc/UTC")

    assert {:error, %Errors.Invalid{errors: [%{field: :active_from}]}} =
             MishkaPay.create_tax_registration(%{
               provider: "stripe",
               country: "NZ",
               type: "standard",
               active_from: DateTime.add(midnight, -1, :day)
             })

    if is_nil(earlier_end("NZ")) do
      assert {:ok,
              %MishkaPay.TaxSettings.Registration{
                id: "taxreg_" <> _ = registration,
                status: :active,
                active_from: %DateTime{} = from
              }} =
               MishkaPay.create_tax_registration(%{
                 provider: "stripe",
                 country: "NZ",
                 type: "standard",
                 active_from: midnight
               })

      on_exit(fn -> cleanup(key, &end_registration(registration, &1)) end)
      assert DateTime.compare(from, midnight) == :gt
      ends = from |> DateTime.add(60) |> DateTime.truncate(:second)

      assert {:ok, %MishkaPay.TaxSettings.Registration{expires_at: ^ends}} =
               MishkaPay.expire_tax_registration("stripe", registration, nil, at: ends)
    end
  end

  defp earlier_end(country) do
    {:ok, %MishkaPay.Page{items: registrations}} =
      MishkaPay.list_tax_registrations("stripe", nil, status: :all, limit: 100)

    registrations
    |> Enum.filter(&(&1.country == country and &1.status in [:active, :scheduled]))
    |> Enum.map(& &1.expires_at)
    |> Enum.reject(&is_nil/1)
    |> Enum.max(DateTime, fn -> nil end)
  end

  # A registration the test left without an end is ended now; one with its end set keeps it.
  defp end_registration(registration, keys) do
    with {:ok, %MishkaPay.Page{items: active}} <-
           Stripe.list_tax_registrations([status: :active, limit: 100], keys) do
      case Enum.find(active, &(&1.id == registration)) do
        %{expires_at: nil} -> Stripe.expire_tax_registration(registration, nil, keys)
        _ended_or_ending -> {:ok, :ending}
      end
    end
  end

  # The account this key reaches is checked by Stripe, not by Mishka Pay: a site's keys that name
  # an account the platform does not have are refused plainly, and the key never shows.
  test "a site's keys naming a connected account the platform does not have are a plain rejection",
       %{key: key} do
    MishkaPay.Test.put_keys("stripe", %{secret_key: key, account_id: "acct_1doesnotexist0"}, "x")

    assert {:error, %Errors.Rejected{code: "account_invalid"} = error} =
             MishkaPay.fetch_balance("stripe", "x")

    assert Exception.message(error) =~ "connected account"
    refute Exception.message(error) =~ "sk_test"
  end

  # Accounts v2 is Stripe's default for a platform. A sandbox that has not signed up for Connect
  # is told so plainly, and that is all this test can check there.
  test "an account is made on Accounts v2 once per reference, read with both APIs, changed, listed, linked to onboarding and closed" do
    run = run_id()

    attrs = %{
      provider: "stripe",
      configurations: [:merchant],
      country: "US",
      email: "seller-#{run}@example.com",
      reference: "site-#{run}"
    }

    case MishkaPay.create_connected_account(attrs) do
      {:ok, %MishkaPay.ConnectedAccount{id: "acct_" <> _ = id} = account} ->
        with_account(id, fn -> made_on_v2(account, attrs, run) end)

      {:error, %Errors.Rejected{code: "connect_not_set_up"} = error} ->
        assert Exception.message(error) =~ "signed up for Connect"
    end
  end

  defp made_on_v2(%{id: id} = account, attrs, run) do
    assert %{
             api: :v2,
             dashboard: :express,
             configurations: [:merchant],
             fees_collector: :application,
             losses_collector: :application,
             country: "US",
             charges_enabled: false,
             details_submitted: false,
             closed: false,
             created_at: %DateTime{}
           } = account

    assert account.reference == "site-#{run}"
    assert "external_account" in account.requirements_due
    assert account.capability_status["merchant.card_payments"] in [:restricted, :pending]

    assert {:ok, %{id: ^id}} = MishkaPay.create_connected_account(attrs)
    assert {:ok, %{id: ^id, api: :v2}} = MishkaPay.fetch_connected_account("stripe", id)

    # Stripe's v1 API reads an account made on v2, as a v1 account with v1's capabilities.
    assert {:ok, %{id: ^id, api: :v1, dashboard: :express, capabilities: [_ | _]}} =
             MishkaPay.fetch_connected_account("stripe", id, nil, api: :v1)

    name = "Shop #{run}"

    assert {:ok, %MishkaPay.ConnectedAccount{id: ^id, business_name: ^name}} =
             MishkaPay.update_connected_account(%{
               provider: "stripe",
               id: id,
               business_name: name
             })

    assert {:ok, %MishkaPay.Page{items: listed} = page} =
             MishkaPay.list_connected_accounts("stripe", nil,
               limit: 1,
               configurations: [:merchant]
             )

    assert Enum.all?(listed, &match?(%MishkaPay.ConnectedAccount{api: :v2, closed: false}, &1))

    if page.has_more do
      assert {:ok, %MishkaPay.Page{}} =
               MishkaPay.list_connected_accounts("stripe", nil, limit: 1, after: page.next)
    end

    link = %{
      provider: "stripe",
      account_id: id,
      refresh_url: "https://shop.test/connect/again",
      return_url: "https://shop.test/connect/done"
    }

    assert {:ok,
            %MishkaPay.ConnectedAccount.Link{
              url: "https://connect.stripe.com/" <> _,
              expires_at: %DateTime{}
            }} = MishkaPay.account_link(link)

    # Stripe collects an Express seller's details itself, so only it may send them to update.
    assert {:error, %Errors.Rejected{status: 400}} =
             MishkaPay.account_link(Map.put(link, :type, :update))

    # A login link needs an account that finished onboarding.
    assert {:error, %Errors.Rejected{}} = MishkaPay.login_link("stripe", id)

    assert {:ok, %MishkaPay.ConnectedAccount{id: ^id, closed: true}} =
             MishkaPay.close_connected_account("stripe", id)

    assert {:ok, %{closed: true}} = MishkaPay.fetch_connected_account("stripe", id)
  end

  # A merchant that also takes transfers is onboarded by link only in a Stripe sandbox; an
  # account's test mode refuses the link plainly.
  test "an account that sells and takes transfers is made on Accounts v2 and its onboarding link is made, or plainly refused in test mode" do
    run = run_id()

    case MishkaPay.create_connected_account(%{
           provider: "stripe",
           country: "US",
           email: "seller-#{run}@example.com",
           reference: "seller-#{run}"
         }) do
      {:ok, %{id: id, configurations: configurations}} ->
        with_account(id, fn ->
          assert Enum.sort(configurations) == [:merchant, :recipient]

          case MishkaPay.account_link(%{
                 provider: "stripe",
                 account_id: id,
                 refresh_url: "https://shop.test/connect/again",
                 return_url: "https://shop.test/connect/done"
               }) do
            {:ok, %MishkaPay.ConnectedAccount.Link{url: "https://connect.stripe.com/" <> _}} ->
              :ok

            {:error, %Errors.Rejected{code: "connect_needs_sandbox"} = error} ->
              assert Exception.message(error) =~ "sandbox"
          end
        end)

      {:error, %Errors.Rejected{code: "connect_not_set_up"}} ->
        :ok
    end
  end

  # Stripe takes the seller's details from the platform when the seller has no dashboard: with
  # Stripe's test identity (a 1901 birthday, SSN 000000000, the address that always matches) its
  # transfers turn on at once. The account is made with a raw API v2 call, which sends JSON.
  test "a seller onboarded with Stripe's test identity takes a transfer, sees it in its balance, and gives it back before it is closed" do
    run = run_id()

    assert {:ok, %{"default_currency" => currency}} =
             MishkaPay.request(%{provider: "stripe", path: "/v1/account"})

    case MishkaPay.request(%{
           provider: "stripe",
           method: :post,
           path: "/v2/core/accounts",
           params: test_seller(run),
           reference: "test-seller-#{run}"
         }) do
      {:ok, %{"id" => "acct_" <> _ = id}} ->
        with_account(id, fn -> paid_and_given_back(id, String.upcase(currency), run) end)

      {:error, %Errors.Rejected{code: "connect_not_set_up"}} ->
        :ok
    end
  end

  # A charge the transfer is paid from (Stripe's `source_transaction`): the transfer then never
  # depends on the sandbox's available balance, which earlier runs and refunds move.
  defp charged(currency, run) do
    assert {:ok, %MishkaPay.PaymentIntent{id: intent}} =
             MishkaPay.create_payment_intent(%{
               provider: "stripe",
               amount: %{amount: "2.00", currency: currency},
               payment_method_id: "pm_card_mastercard",
               reference: "fund-#{run}"
             })

    assert {:ok, %MishkaPay.PaymentIntent{status: :succeeded}} =
             MishkaPay.confirm_payment_intent("stripe", intent, nil,
               return_url: "https://shop.test/paid"
             )

    assert {:ok, %{"latest_charge" => "ch_" <> _ = charge}} =
             MishkaPay.request(%{
               provider: "stripe",
               method: :get,
               path: "/v1/payment_intents/#{intent}"
             })

    charge
  end

  defp paid_and_given_back(id, currency, run) do
    assert {:ok,
            %MishkaPay.ConnectedAccount{
              id: ^id,
              dashboard: :none,
              transfers_enabled: true,
              requirements_due: due
            }} = MishkaPay.fetch_connected_account("stripe", id)

    refute "identity.individual.id_numbers.us_ssn" in due

    charge = charged(currency, run)

    assert {:ok, %MishkaPay.Transfer{id: "tr_" <> _ = transfer_id, destination: ^id}} =
             MishkaPay.create_transfer(%{
               provider: "stripe",
               amount: %{amount: "1.00", currency: currency},
               destination: id,
               source_charge_id: charge,
               reference: "transfer-#{run}"
             })

    MishkaPay.Test.put_keys(
      "stripe",
      %{secret_key: System.fetch_env!("STRIPE_SECRET_KEY"), account_id: id},
      "seller"
    )

    assert {:ok, %MishkaPay.Balance{} = balance} = MishkaPay.fetch_balance("stripe", "seller")

    # Stripe pays the seller in its own currency, converted at its rate.
    assert Enum.any?(balance.available ++ balance.pending, &Money.positive?/1)

    assert {:ok, %MishkaPay.Page{items: []}} =
             MishkaPay.list_payouts("stripe", "seller", limit: 3)

    assert {:ok, %MishkaPay.Page{items: [%MishkaPay.Transfer{id: ^transfer_id} | _]}} =
             MishkaPay.list_transfers("stripe", nil, destination: id)

    assert {:ok, %MishkaPay.Checkout{url: "https://checkout.stripe.com/" <> _}} =
             MishkaPay.checkout(%{
               provider: "stripe",
               items: [%{name: "Ebook", amount: %{amount: "19.99", currency: currency}}],
               success_url: "https://shop.test/thanks",
               cancel_url: "https://shop.test/cart",
               merchant_of_record: false,
               destination: id,
               application_fee: %{amount: "2.00", currency: currency},
               reference: "seller-sale-#{run}"
             })

    assert {:ok, %MishkaPay.Transfer{reversed: true}} =
             MishkaPay.reverse_transfer("stripe", transfer_id, nil, reference: "undo-#{run}")
  end

  # What a platform's own form would send for a US seller it onboards itself, in Stripe's test
  # values only.
  defp test_seller(run) do
    %{
      "contact_email" => "seller-#{run}@example.com",
      "display_name" => "Test seller #{run}",
      "dashboard" => "none",
      "identity" => %{
        "country" => "US",
        "entity_type" => "individual",
        "individual" => %{
          "given_name" => "Jenny",
          "surname" => "Rosen",
          "email" => "seller-#{run}@example.com",
          "phone" => "+10000000000",
          "date_of_birth" => %{"day" => 1, "month" => 1, "year" => 1901},
          "address" => %{
            "line1" => "address_full_match",
            "city" => "San Francisco",
            "state" => "CA",
            "postal_code" => "94103",
            "country" => "US"
          },
          "id_numbers" => [%{"type" => "us_ssn", "value" => "000000000"}]
        },
        "attestations" => %{
          "terms_of_service" => %{
            "account" => %{
              "date" => DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601(),
              "ip" => "8.8.8.8"
            }
          }
        }
      },
      "configuration" => %{
        "merchant" => %{
          "mcc" => "5734",
          "capabilities" => %{"card_payments" => %{"requested" => true}}
        },
        "recipient" => %{
          "capabilities" => %{
            "stripe_balance" => %{"stripe_transfers" => %{"requested" => true}}
          }
        }
      },
      "defaults" => %{
        "currency" => "usd",
        "profile" => %{
          "business_url" => "https://accessible.stripe.com",
          "product_description" => "Test goods"
        },
        "responsibilities" => %{
          "fees_collector" => "application",
          "losses_collector" => "application"
        }
      }
    }
  end

  test "the payout schedule and bank are read and set for a seller, and a payout the balance cannot pay is a plain refusal" do
    run = run_id()

    assert {:ok, %MishkaPay.Balance.PayoutSchedule{interval: interval, minimum_payouts: []}} =
             MishkaPay.fetch_payout_schedule("stripe")

    assert interval in [:manual, :daily, :weekly, :monthly]

    # Stripe lets only live keys read the platform's own bank accounts.
    assert {:error, %Errors.Rejected{status: 400}} = MishkaPay.list_payout_destinations("stripe")

    assert {:ok, %MishkaPay.Balance{available: available}} = MishkaPay.fetch_balance("stripe")
    refute Enum.any?(available, &(&1.currency == :USD and Money.positive?(&1)))

    assert {:error, %Errors.Rejected{code: "balance_insufficient"}} =
             MishkaPay.create_payout(%{
               provider: "stripe",
               amount: %{amount: "1.00", currency: "USD"},
               reference: "payout-#{run}"
             })

    case MishkaPay.request(%{
           provider: "stripe",
           method: :post,
           path: "/v2/core/accounts",
           params: test_seller(run),
           reference: "payout-seller-#{run}"
         }) do
      {:ok, %{"id" => "acct_" <> _ = id}} -> with_account(id, fn -> seller_payouts(id, run) end)
      {:error, %Errors.Rejected{code: "connect_not_set_up"}} -> :ok
    end
  end

  defp seller_payouts(id, run) do
    assert {:ok, %{"id" => "ba_" <> _ = bank}} =
             MishkaPay.request(%{
               provider: "stripe",
               method: :post,
               path: "/v1/accounts/#{id}/external_accounts",
               params: %{"external_account" => "btok_us_verified"},
               reference: "bank-#{run}"
             })

    MishkaPay.Test.put_keys(
      "stripe",
      %{secret_key: System.fetch_env!("STRIPE_SECRET_KEY"), account_id: id},
      "seller"
    )

    assert {:ok,
            %MishkaPay.Page{
              items: [
                %MishkaPay.Balance.PayoutDestination{
                  id: ^bank,
                  type: :bank_account,
                  bank_name: "STRIPE TEST BANK",
                  last4: "6789",
                  currency: "usd",
                  default: true
                }
              ]
            }} = MishkaPay.list_payout_destinations("stripe", "seller", type: :bank_account)

    assert {:ok, %MishkaPay.Page{items: []}} =
             MishkaPay.list_payout_destinations("stripe", "seller", type: :card)

    assert {:ok, %MishkaPay.Balance.PayoutDestination{id: ^bank, last4: "6789"}} =
             MishkaPay.fetch_payout_destination("stripe", bank, "seller")

    assert {:ok, %MishkaPay.Balance.PayoutSchedule{}} =
             MishkaPay.fetch_payout_schedule("stripe", "seller")

    assert {:ok,
            %MishkaPay.Balance.PayoutSchedule{
              interval: :weekly,
              weekly_days: [:monday, :thursday],
              delay_days: delay
            }} =
             MishkaPay.update_payout_schedule(%{
               provider: "stripe",
               tenant: "seller",
               interval: :weekly,
               weekly_days: [:monday, :thursday]
             })

    assert is_integer(delay)

    assert {:ok,
            %MishkaPay.Balance.PayoutSchedule{
              interval: :monthly,
              monthly_days: [1, 15],
              minimum_balances: [%Money{currency: :USD} = kept]
            }} =
             MishkaPay.update_payout_schedule(%{
               provider: "stripe",
               tenant: "seller",
               interval: :monthly,
               monthly_days: [15, 1],
               minimum_balances: [%{amount: "5.00", currency: "USD"}]
             })

    assert Money.equal?(kept, Money.new(:USD, "5.00"))

    assert {:ok, %MishkaPay.Balance.PayoutSchedule{interval: :manual, minimum_balances: []}} =
             MishkaPay.update_payout_schedule(%{
               provider: "stripe",
               tenant: "seller",
               interval: :manual,
               minimum_balances: []
             })

    assert {:error, %Errors.Rejected{} = refused} =
             MishkaPay.create_payout(%{
               provider: "stripe",
               tenant: "seller",
               amount: %{amount: "1.00", currency: "USD"},
               destination_id: bank,
               reference: "seller-payout-#{run}"
             })

    assert refused.code in ["balance_insufficient", "payouts_not_allowed"]
  end

  # Stripe makes no new v1 accounts for a platform that turned Connect on lately, and says so.
  test "an account made on Accounts v1 where Stripe allows only v2 is a plain refusal" do
    run = run_id()

    case MishkaPay.create_connected_account(%{
           provider: "stripe",
           api: :v1,
           country: "US",
           reference: "v1-#{run}"
         }) do
      {:error, %Errors.Rejected{code: "connect_v1_refused"} = error} ->
        assert Exception.message(error) =~ "Accounts v2"

      {:error, %Errors.Rejected{code: "connect_not_set_up"}} ->
        :ok
    end
  end

  # What runs live here is reading the lists, and that an account or object that is not there is
  # refused plainly, for a transfer and for a checkout made for a seller.
  test "transfers, payouts and application fees are listed, and money for a seller that is not there is refused" do
    run = run_id()

    for {list, item} <- [
          {MishkaPay.list_transfers("stripe", nil, limit: 5), MishkaPay.Transfer},
          {MishkaPay.list_payouts("stripe", nil, limit: 5), MishkaPay.Balance.Payout},
          {MishkaPay.list_application_fees("stripe", nil, limit: 5), MishkaPay.ApplicationFee}
        ] do
      assert {:ok, %MishkaPay.Page{items: items}} = list
      assert Enum.all?(items, &is_struct(&1, item))
    end

    for missing <- [
          MishkaPay.fetch_transfer("stripe", "tr_doesnotexist"),
          MishkaPay.fetch_payout("stripe", "po_doesnotexist"),
          MishkaPay.fetch_application_fee("stripe", "fee_doesnotexist"),
          MishkaPay.create_transfer(%{
            provider: "stripe",
            amount: %{amount: "1.00", currency: "USD"},
            destination: "acct_1doesnotexist0",
            reference: "transfer-#{run}"
          })
        ] do
      assert {:error, %Errors.Rejected{code: "resource_missing"}} = missing
    end

    assert {:error, %Errors.Rejected{}} =
             MishkaPay.checkout(%{
               provider: "stripe",
               items: [%{name: "Ebook", amount: %{amount: "19.99", currency: "USD"}}],
               success_url: "https://shop.test/thanks",
               cancel_url: "https://shop.test/cart",
               merchant_of_record: false,
               destination: "acct_1doesnotexist0",
               application_fee: %{amount: "2.00", currency: "USD"},
               reference: "seller-#{run}"
             })
  end

  # A test account is closed when the test is done with it, whatever happened; one closed by the
  # test already is left as it is.
  defp with_account(id, fun) do
    fun.()
  after
    with {:ok, %{closed: false}} <- MishkaPay.fetch_connected_account("stripe", id),
         do: MishkaPay.close_connected_account("stripe", id)
  end

  defp run_id, do: "#{System.os_time(:millisecond)}#{System.unique_integer([:positive])}"
end
