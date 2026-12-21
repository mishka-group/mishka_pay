defmodule ShopWeb.PayByHandTest do
  # Shares the database with the plugins' tasks.
  use ShopWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Shop.Accounts.{Member, Staff}
  alias Shop.Pay.Payment

  @code "staff-code-for-tests"

  setup do
    ShopWeb.StripeStub.stub(fn _method, _path, _params -> nil end)
    %{clerk: hire("clerk@example.com", "demo")}
  end

  defp hire(email, site),
    do:
      Ash.create!(Staff, %{email: email, tenant: site, code: @code},
        action: :hire,
        authorize?: false
      )

  defp buyer(conn, email \\ "ada@example.com"),
    do: post(conn, ~p"/member", %{"email" => email})

  defp staff(conn, email \\ "clerk@example.com", code \\ @code),
    do: post(conn, ~p"/staff", %{"email" => email, "code" => code})

  defp kept, do: Ash.update!(row(), %{}, action: :resync, authorize?: false)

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

  test "a buyer orders, and staff record the money in parts and give it back", %{
    conn: conn,
    clerk: clerk
  } do
    order(buyer(conn))
    {:ok, page, _html} = live(staff(conn), ~p"/staff")

    settle(page, "mark_paid", %{"amount" => "10", "reference" => "receipt-1"})
    settle(page, "mark_paid", %{"amount" => "10", "reference" => "receipt-1"})
    assert has_element?(page, "[data-testid=staff-received]", "10.00 of 30.00")

    settle(page, "mark_paid", %{"by" => "somebody-else"})
    assert status?(page, "paid")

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

  test "an unknown email and a wrong code get one answer, and make nobody", %{conn: conn} do
    wrong = staff(conn, "clerk@example.com", "a guess of the code")
    unknown = staff(conn, "stranger@example.com")

    for refused <- [wrong, unknown] do
      assert redirected_to(refused) == "/staff/sign-in"
      assert {:error, {:redirect, %{to: "/staff/sign-in"}}} = live(refused, ~p"/staff")
    end

    assert wrong.assigns.flash == unknown.assigns.flash
    assert [%{email: "clerk@example.com"}] = Ash.read!(Staff, authorize?: false)
  end

  test "a code is kept only as its hash", %{clerk: clerk} do
    refute clerk.code_hash =~ @code
    refute inspect(clerk) =~ clerk.code_hash
    refute hire("other@example.com", "demo").code_hash == clerk.code_hash
  end

  test "a buyer cannot open the staff page, not even with a staff member's email", %{conn: conn} do
    assert {:error, {:redirect, %{to: "/staff/sign-in"}}} = live(buyer(conn), ~p"/staff")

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

    assert %{status: :pending} = kept()
  end

  test "the policies refuse everybody but the site's staff, before the provider is asked", %{
    conn: conn
  } do
    order(buyer(conn))
    [member] = Ash.read!(Member, authorize?: false)
    elsewhere = hire("eve@example.com", "other")
    left = disable(hire("bob@example.com", "demo"))

    for actor <- [nil, member, elsewhere, left], action <- [:mark_paid, :cancel, :refund] do
      assert {:error, %Ash.Error.Forbidden{}} =
               row() |> Ash.Changeset.for_update(action, %{}, actor: actor) |> Ash.update()
    end

    assert {:ok, %{status: :pending, received: []}} =
             MishkaPay.fetch_payment("offline", row().provider_id, "demo")

    assert Ash.read!(Payment, actor: elsewhere) == []
    assert [_own] = Ash.read!(Payment, actor: member)
  end

  describe "a staff member who" do
    setup %{conn: conn} do
      order(buyer(conn))
      signed_in = staff(conn)
      {:ok, page, _html} = live(signed_in, ~p"/staff")
      %{signed_in: signed_in, staff_page: page}
    end

    test "is disabled loses the open page, and cannot sign in again, also after new seeds", %{
      conn: conn,
      clerk: clerk,
      staff_page: page
    } do
      disable(clerk)
      assert_redirect(page, ~p"/staff/sign-in")

      hire(clerk.email, "demo")
      assert {:error, {:redirect, %{to: "/staff/sign-in"}}} = live(staff(conn), ~p"/staff")
      assert %{status: :pending} = kept()
    end

    test "is disabled unheard by the page settles nothing", %{clerk: clerk, staff_page: page} do
      disable_unheard(clerk)
      assert {:error, {:redirect, %{to: "/staff/sign-in"}}} = settle(page, "mark_paid")
      assert %{status: :pending} = kept()
    end

    test "is disabled unheard by the page gets no reload", %{clerk: clerk, staff_page: page} do
      disable_unheard(clerk)
      send(page.pid, {:mishka_pay, :payment, %{}})
      assert_redirect(page, ~p"/staff/sign-in")
    end

    test "signs out in another tab loses the open page, and it settles nothing", %{
      clerk: clerk,
      signed_in: signed_in,
      staff_page: page
    } do
      topic = get_session(signed_in, :live_socket_id)
      assert topic == ShopWeb.StaffAuth.topic(clerk.id)
      ShopWeb.Endpoint.subscribe(topic)

      signed_out = delete(signed_in, ~p"/staff")
      assert_receive %Phoenix.Socket.Broadcast{topic: ^topic, event: "disconnect"}
      assert get_session(signed_out) == %{}

      assert_redirect(page, ~p"/staff/sign-in")
      assert catch_exit(settle(page, "mark_paid"))
      assert {:error, {:redirect, %{to: "/staff/sign-in"}}} = live(signed_out, ~p"/staff")
      assert %{status: :pending} = kept()
    end
  end

  defp disable(staff), do: Ash.update!(staff, %{}, action: :disable, authorize?: false)

  # As if the broadcast had not reached the page.
  defp disable_unheard(staff),
    do: staff |> Ecto.Changeset.change(active: false) |> Shop.Repo.update!()
end
