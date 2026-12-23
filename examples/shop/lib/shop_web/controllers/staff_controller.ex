defmodule ShopWeb.StaffController do
  @moduledoc """
  Signs a staff member in (`ShopWeb.StaffAuth.find/2`) and out. The session keeps their id, and the
  name their open pages listen on (`:live_socket_id`): signing out closes those pages in every tab.
  """

  use ShopWeb, :controller

  alias ShopWeb.StaffAuth

  def sign_in(conn, params) do
    case StaffAuth.find(params["email"], params["code"]) do
      {:ok, staff} ->
        conn
        |> configure_session(renew: true)
        |> clear_session()
        |> put_session(:staff_id, staff.id)
        |> put_session(:live_socket_id, StaffAuth.topic(staff.id))
        |> redirect(to: ~p"/staff")

      :nobody ->
        conn
        |> put_flash(:error, "That email and code are no staff member's.")
        |> redirect(to: ~p"/staff/sign-in")
    end
  end

  def sign_out(conn, _params) do
    conn |> get_session(:staff_id) |> StaffAuth.disconnect()

    conn
    |> configure_session(renew: true)
    |> clear_session()
    |> redirect(to: ~p"/staff/sign-in")
  end
end
