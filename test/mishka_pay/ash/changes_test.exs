# SPDX-FileCopyrightText: 2026 Mishka Group contributors <https://github.com/mishka-group/mishka_pay/graphs/contributors>
#
# SPDX-License-Identifier: Apache-2.0

defmodule MishkaPay.Ash.ChangesTest do
  # The refund and payout events the inbox announces; Stripe is stood in for by its answers.
  use MishkaPay.DataCase, async: false

  alias MishkaPay.Ash.Inbox.Changes
  alias MishkaPay.Event
  alias MishkaPay.Providers.Stripe
  alias MishkaPay.Support.{PayoutWatcher, RefundWatcher, WebhookEvent}

  setup do
    MishkaPay.Test.start_plugin!(Stripe)
    MishkaPay.Test.put_keys("stripe", %{secret_key: "sk_test_a"}, "site-a")
    :ok
  end

  defp event(type, id, changes \\ %{}) do
    struct!(
      %Event{
        provider: "stripe",
        tenant: "site-a",
        id: "evt_1",
        type: type <> ".updated",
        object_type: type,
        object_id: id
      },
      changes
    )
  end

  defp announce(event), do: Changes.announce(WebhookEvent, %{event: event, failed: nil})

  defp answers(status \\ 200, body),
    do:
      MishkaPay.Test.stub_http(fn conn ->
        conn |> Plug.Conn.put_status(status) |> Req.Test.json(body)
      end)

  @payout %{
    "id" => "po_1",
    "object" => "payout",
    "amount" => 1_000,
    "currency" => "usd",
    "status" => "paid"
  }

  test "a payout is read again and told with its site" do
    MishkaPay.Test.start_plugin!(PayoutWatcher)
    answers(@payout)

    assert %{failed: nil} = announce(event("payout", "po_1"))
    assert_received {:payout_changed, %{id: "po_1", status: :paid, tenant: "site-a"}, nil}
  end

  test "a refund is told with the status the provider gives now" do
    MishkaPay.Test.start_plugin!(RefundWatcher)

    answers(%{
      "id" => "re_1",
      "object" => "refund",
      "amount" => 500,
      "currency" => "usd",
      "status" => "failed",
      "payment_intent" => "pi_1"
    })

    assert %{failed: nil} = announce(event("refund", "re_1", %{payment_id: "pi_1"}))
    assert_received {:refund_changed, %{id: "re_1", status: :failed, tenant: "site-a"}, nil}
  end

  test "with nobody listening the provider is not asked" do
    MishkaPay.Test.stub_http(fn _conn -> flunk("asked the provider") end)
    assert %{failed: nil} = announce(event("payout", "po_1"))
  end

  test "another account's payout and one the provider does not know are left alone" do
    MishkaPay.Test.start_plugin!(PayoutWatcher)
    answers(404, %{"error" => %{"type" => "invalid_request_error", "code" => "resource_missing"}})

    assert %{failed: nil} = announce(event("payout", "po_1", %{account: "acct_other"}))
    assert %{failed: nil} = announce(event("payout", "po_1"))
    refute_received {:payout_changed, _payout, _record}
  end

  test "a payout that cannot be read now fails the event, so it is tried again" do
    MishkaPay.Test.start_plugin!(PayoutWatcher)
    answers(400, %{"error" => %{"type" => "invalid_request_error", "message" => "no"}})

    assert %{failed: failed} = announce(event("payout", "po_1"))
    assert failed =~ "HTTP 400"
  end
end
