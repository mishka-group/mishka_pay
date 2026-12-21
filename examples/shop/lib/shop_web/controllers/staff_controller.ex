defmodule ShopWeb.StaffController do
  @moduledoc """
  Signs a staff member in with their email and the shop's staff code (`Shop.Accounts.Staff`), and
  keeps their id in the session as `:staff_id`, apart from a member's. A real host signs its staff in
  its own way, each with a secret of their own, and limits the tries.
  """

  use ShopWeb, :controller

  alias Shop.Accounts.Staff

  @tenant "demo"

  def sign_in(conn, %{"email" => email, "code" => code}) do
    with true <- Staff.code?(code),
         {:ok, staff} <- staff(email) do
      conn
      |> configure_session(renew: true)
      |> put_session(:staff_id, staff.id)
      |> redirect(to: ~p"/staff")
    else
      false -> refused(conn, "That is not the shop's staff code.")
      {:error, error} -> refused(conn, MishkaPay.Ash.message(error))
    end
  end

  def sign_out(conn, _params) do
    conn
    |> delete_session(:staff_id)
    |> redirect(to: ~p"/staff/sign-in")
  end

  # There is no actor yet: this is where one is made.
  defp staff(email),
    do: Ash.create(Staff, %{email: email, tenant: @tenant}, action: :sign_in, authorize?: false)

  defp refused(conn, message) do
    conn
    |> put_flash(:error, message)
    |> redirect(to: ~p"/staff/sign-in")
  end
end
