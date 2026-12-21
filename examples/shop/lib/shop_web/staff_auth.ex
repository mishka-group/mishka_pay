defmodule ShopWeb.StaffAuth do
  @moduledoc """
  Who is staff on a page. `live_session :staff, on_mount: ShopWeb.StaffAuth` lets only a signed-in
  staff member open one, and sends them to sign in again when they sign out in another tab or are
  disabled (`disconnect/1`). Mounting is not enough for a page that stays open, so each event and
  each reload asks `current/1` again.
  """

  use ShopWeb, :verified_routes

  require Ash.Query

  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView, only: [attach_hook: 4, connected?: 1, redirect: 2]

  alias Phoenix.Socket.Broadcast
  alias Shop.Accounts.Staff

  def on_mount(:default, _params, session, socket) do
    case current(session["staff_id"]) do
      {:ok, staff} ->
        if connected?(socket), do: ShopWeb.Endpoint.subscribe(topic(staff.id))

        {:cont,
         socket |> assign(:staff, staff) |> attach_hook(:signed_out, :handle_info, &signed_out/2)}

      :nobody ->
        {:halt, sign_in(socket)}
    end
  end

  defp signed_out(%Broadcast{event: "disconnect"}, socket), do: {:halt, sign_in(socket)}
  defp signed_out(_message, socket), do: {:cont, socket}

  @doc "Sends whoever is on the page to sign in."
  def sign_in(socket), do: redirect(socket, to: ~p"/staff/sign-in")

  @doc "The staff member with this id as they are now, or `:nobody` when they are not at work."
  def current(nil), do: :nobody
  def current(id), do: Staff |> Ash.Query.filter(id == ^id and active) |> one()

  @doc """
  The staff member at work with this email and code, or `:nobody`, which does not say which of the two
  was wrong. It takes as long for an unknown email.
  """
  def find(email, code) when is_binary(email) and is_binary(code) do
    email = email |> String.trim() |> String.downcase()
    found = Staff |> Ash.Query.filter(email == ^email and active) |> one()

    case {Staff.Code.match?(code, kept(found)), found} do
      {true, {:ok, staff}} -> {:ok, staff}
      _wrong_or_unknown -> :nobody
    end
  end

  def find(_email, _code), do: :nobody

  defp kept({:ok, staff}), do: staff.code_hash
  defp kept(:nobody), do: nil

  # There is no actor yet: this is where one comes from.
  defp one(query) do
    case Ash.read_one(query, authorize?: false) do
      {:ok, %Staff{} = staff} -> {:ok, staff}
      _none -> :nobody
    end
  end

  @doc "What the open pages of the staff member with this id listen on."
  def topic(id), do: "staff:" <> id

  @doc "Closes every open page of the staff member with this id."
  def disconnect(nil), do: :ok
  def disconnect(id), do: ShopWeb.Endpoint.broadcast(topic(id), "disconnect", %{})
end
