defmodule ShopWeb.StaffSignInLive do
  @moduledoc "Where staff sign in (`ShopWeb.StaffController`)."

  use ShopWeb, :live_view

  @impl true
  def mount(_params, _session, socket), do: {:ok, assign(socket, page_title: "Staff")}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <h1 class="text-2xl font-semibold">Staff</h1>
      <p class="text-sm opacity-70">
        The code is <code>STAFF_CODE</code> of the shop's environment. Without one nobody gets in.
      </p>
      <.form
        for={%{}}
        action={~p"/staff"}
        method="post"
        class="flex flex-wrap items-end gap-2"
        data-testid="staff-sign-in-form"
      >
        <label class="fieldset">
          <span class="fieldset-legend">Email</span>
          <input name="email" type="email" required class="input input-sm" data-testid="staff-email" />
        </label>
        <label class="fieldset">
          <span class="fieldset-legend">Staff code</span>
          <input
            name="code"
            type="password"
            required
            autocomplete="off"
            class="input input-sm"
            data-testid="staff-code"
          />
        </label>
        <button class="btn btn-sm btn-primary" data-testid="staff-sign-in">Sign in</button>
      </.form>
    </Layouts.app>
    """
  end
end
