defmodule ShopWeb.PayByHandTest do
  # Shares the database with the plugins' tasks.
  use ShopWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  setup %{conn: conn} do
    ShopWeb.StripeStub.stub(fn _method, _path, _params -> nil end)
    {:ok, view, _html} = live(conn, "/")
    %{view: view}
  end

  defp settle(view, action, fields \\ %{}),
    do:
      view
      |> element("[data-testid=by-hand-settle]")
      |> render_submit(Map.put(fields, "do", action))

  defp status?(view, status), do: has_element?(view, "[data-testid=by-hand-status]", status)

  test "an order paid on delivery waits, is paid in parts and given back", %{view: view} do
    view
    |> form("[data-testid=by-hand-form]", %{way: "cash_on_delivery", amount: "30.00"})
    |> render_submit()

    assert status?(view, "pending")

    settle(view, "mark_paid", %{"amount" => "10", "reference" => "receipt-1"})
    settle(view, "mark_paid", %{"amount" => "10", "reference" => "receipt-1"})
    assert has_element?(view, "[data-testid=by-hand-received]", "10.00 of 30.00")

    settle(view, "mark_paid")
    assert status?(view, "paid")

    settle(view, "refund")
    assert status?(view, "refunded")
  end

  test "an order nobody paid is canceled, and each provider says its keys", %{view: view} do
    view |> element("[data-testid=by-hand-form]") |> render_submit(%{way: "bank_transfer"})
    settle(view, "cancel")

    assert status?(view, "canceled")
    assert has_element?(view, "[data-testid=credential-fields-provider]", "needs no key")
  end
end
