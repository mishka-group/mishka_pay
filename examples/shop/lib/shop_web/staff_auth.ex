defmodule ShopWeb.StaffAuth do
  @moduledoc """
  Lets only a signed-in staff member open a page: `live_session :staff, on_mount: ShopWeb.StaffAuth`.
  Mounting is not enough for a page that stays open, so an event that changes something asks
  `current/1` again.
  """

  use ShopWeb, :verified_routes

  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView, only: [redirect: 2]

  alias Shop.Accounts.Staff

  def on_mount(:default, _params, session, socket) do
    case current(session["staff_id"]) do
      {:ok, staff} -> {:cont, assign(socket, :staff, staff)}
      :nobody -> {:halt, redirect(socket, to: ~p"/staff/sign-in")}
    end
  end

  @doc "The staff member with this id as they are now, or `:nobody`."
  def current(nil), do: :nobody

  def current(id) do
    case Ash.get(Staff, id, authorize?: false) do
      {:ok, staff} -> {:ok, staff}
      {:error, _gone} -> :nobody
    end
  end
end
