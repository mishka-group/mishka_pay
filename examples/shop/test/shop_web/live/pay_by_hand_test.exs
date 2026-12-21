defmodule ShopWeb.PayByHandTest do
  # Shares the database with the plugins' tasks.
  use ShopWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Shop.Accounts.{Member, Staff}
  alias Shop.Pay.Payment

  @code "staff-code-for-tests"

  setup do
    ShopWeb.StripeStub.stub(fn _method, _path, _params -> nil end)
    :ok
  end

  defp buyer(conn, email \\ "ada@example.com"),
    do: post(conn, ~p"/member", %{"email" => email})

  defp staff(conn, code \\ @code),
    do: post(conn, ~p"/staff", %{"email" => "clerk@example.com", "code" => code})

  defp order(conn, way \\ "cash_on_delivery") do
    {:ok, page, _html} = live(conn, ~p"/")

    page
    |> form("[data-testid=by-hand-form]", %{way: way, amount: "30.00"})
    |> render_submit()

    assert has_element?(page, "[data-testid=by-hand-status]", "pending")
    page
  end

  defp settle(page, action, fields \\ %{}),
    do:
      page
      |> element("[data-testid=staff-settle]")
      |> render_submit(Map.put(fields, "do", action))

  defp status?(page, status), do: has_element?(page, "[data-testid=staff-status]", status)
  defp row, do: Ash.read_one!(Payment, authorize?: false)

  test "a buyer orders, and staff record the money in parts and give it back", %{conn: conn} do
    order(buyer(conn))
    {:ok, page, _html} = live(staff(conn), ~p"/staff")

    settle(page, "mark_paid", %{"amount" => "10", "reference" => "receipt-1"})
    settle(page, "mark_paid", %{"amount" => "10", "reference" => "receipt-1"})
    assert has_element?(page, "[data-testid=staff-received]", "10.00 of 30.00")

    settle(page, "mark_paid", %{"by" => "somebody-else"})
    assert status?(page, "paid")

    [clerk] = Ash.read!(Staff, authorize?: false)
    {:ok, payment} = MishkaPay.fetch_payment("offline", row().provider_id, "demo")
    assert Enum.map(payment.received, & &1.by) == [clerk.id, clerk.id]

    settle(page, "refund")
    assert status?(page, "refunded")
  end

  test "staff cancel an order nobody paid, and see each provider's keys", %{conn: conn} do
    order(buyer(conn), "bank_transfer")
    {:ok, page, _html} = live(staff(conn), ~p"/staff")

    settle(page, "cancel")
    assert status?(page, "canceled")
    assert has_element?(page, "[data-testid=credential-fields-provider]", "needs no key")
  end

  test "a buyer cannot open the staff page, with or without a wrong code", %{conn: conn} do
    assert {:error, {:redirect, %{to: "/staff/sign-in"}}} = live(buyer(conn), ~p"/staff")

    refused = staff(conn, "guess")
    assert redirected_to(refused) == "/staff/sign-in"
    assert {:error, {:redirect, %{to: "/staff/sign-in"}}} = live(refused, ~p"/staff")

    as_clerk = buyer(conn, "clerk@example.com")
    assert {:error, {:redirect, %{to: "/staff/sign-in"}}} = live(as_clerk, ~p"/staff")
  end

  @tag :capture_log
  test "a buyer who sends the settle event by hand changes nothing", %{conn: conn} do
    page = order(buyer(conn))
    Process.flag(:trap_exit, true)

    sent = %{"payment" => row().id, "do" => "mark_paid", "by" => "me"}

    assert_raise FunctionClauseError, fn ->
      ShopWeb.PayByHandComponent.handle_event("settle", sent, %{assigns: %{member: %Member{}}})
    end

    assert catch_exit(render_click(page, "settle", sent))

    assert %{status: :pending} = Ash.update!(row(), %{}, action: :resync, authorize?: false)
  end

  test "the policies refuse everybody but the site's staff, before the provider is asked", %{
    conn: conn
  } do
    order(buyer(conn))
    [member] = Ash.read!(Member, authorize?: false)

    {:ok, elsewhere} =
      Ash.create(Staff, %{email: "eve@example.com", tenant: "other"},
        action: :sign_in,
        authorize?: false
      )

    for actor <- [nil, member, elsewhere], action <- [:mark_paid, :cancel, :refund] do
      assert {:error, %Ash.Error.Forbidden{}} =
               row() |> Ash.Changeset.for_update(action, %{}, actor: actor) |> Ash.update()
    end

    assert {:ok, %{status: :pending, received: []}} =
             MishkaPay.fetch_payment("offline", row().provider_id, "demo")

    assert Ash.read!(Payment, actor: elsewhere) == []
    assert [_own] = Ash.read!(Payment, actor: member)
  end

  test "a staff member whose rights were taken away while the page was open settles nothing", %{
    conn: conn
  } do
    order(buyer(conn))
    {:ok, page, _html} = live(staff(conn), ~p"/staff")
    Staff |> Ash.read_one!(authorize?: false) |> Ash.destroy!(authorize?: false)

    assert {:error, {:redirect, %{to: "/staff/sign-in"}}} = settle(page, "mark_paid")
    assert %{status: :pending} = Ash.update!(row(), %{}, action: :resync, authorize?: false)
  end
end
