defmodule ShopWeb.StaffLive do
  @moduledoc """
  The staff's page: the payments made by hand (`MishkaPay.Providers.Offline`) of their site, each
  marked paid, whole or in part, canceled or given back with an action of its row (`:mark_paid`,
  `:cancel`, `:refund`). Below, the keys each installed provider needs
  (`MishkaPay.credential_fields/1`), as a settings page would draw their form.

  Only staff open it (`ShopWeb.StaffAuth`). Each press and each reload reads the staff
  member again; a press looks the payment up among those they may see, and runs the action with them as the actor under the policies
  of `Shop.Pay.Payment`. Who did it is that actor, never something the page sends.
  """

  use ShopWeb, :live_view

  require Ash.Query

  import ShopWeb.PayComponents, only: [hint: 1, section_title: 1]

  alias Shop.Pay.Payment
  alias ShopWeb.StaffAuth

  @impl true
  def mount(_params, _session, %{assigns: %{staff: staff}} = socket) do
    if connected?(socket),
      do: Phoenix.PubSub.subscribe(Shop.PubSub, MishkaPay.PubSub.topic(:payment, staff.tenant))

    {:ok, socket |> assign(page_title: "Staff", keys: keys()) |> load()}
  end

  @impl true
  def handle_info({:mishka_pay, :payment, _changed}, socket) do
    case StaffAuth.current(socket.assigns.staff.id) do
      {:ok, staff} -> {:noreply, socket |> assign(staff: staff) |> load()}
      :nobody -> {:noreply, StaffAuth.sign_in(socket)}
    end
  end

  @impl true
  def handle_event("settle", %{"payment" => id, "do" => action} = params, socket) do
    with {:ok, staff} <- StaffAuth.current(socket.assigns.staff.id),
         {:ok, %Payment{} = payment} <- payment(id, staff),
         {:ok, _settled} <- settle(action, payment, params, staff) do
      {:noreply, socket |> load() |> put_flash(:info, "Saved.")}
    else
      :nobody ->
        {:noreply, StaffAuth.sign_in(socket)}

      {:ok, nil} ->
        {:noreply, put_flash(socket, :error, "That payment is not one of yours.")}

      {:error, error} ->
        {:noreply, put_flash(socket, :error, MishkaPay.Ash.message(error))}
    end
  end

  defp settle("mark_paid", payment, params, staff),
    do: run(payment, :mark_paid, money(params), staff)

  defp settle("refund", payment, params, staff), do: run(payment, :refund, money(params), staff)
  defp settle("cancel", payment, _params, staff), do: run(payment, :cancel, %{}, staff)
  defp settle(_other, _payment, _params, _staff), do: {:ok, nil}

  defp run(payment, action, input, staff) do
    payment
    |> Ash.Changeset.for_update(action, input, actor: staff)
    |> Ash.update()
  end

  # Left empty, an amount is all that is owed, or all that is left to give back.
  defp money(params) do
    case Map.reject(params, fn {_name, value} -> value == "" end) do
      %{"amount" => amount} = given ->
        with_reference(%{amount: %{amount: amount, currency: "USD"}}, given)

      given ->
        with_reference(%{}, given)
    end
  end

  defp with_reference(input, %{"reference" => reference}),
    do: Map.put(input, :reference, reference)

  defp with_reference(input, _none), do: input

  defp payment(id, staff) do
    Payment
    |> Ash.Query.filter(id == ^id and provider == "offline")
    |> Ash.read_one(actor: staff)
  end

  defp load(%{assigns: %{staff: staff}} = socket) do
    rows =
      Payment
      |> Ash.Query.filter(provider == "offline")
      |> Ash.Query.sort(inserted_at: :desc)
      |> Ash.Query.limit(50)
      |> Ash.read!(actor: staff)

    assign(socket, rows: rows)
  end

  defp keys do
    for provider <- MishkaPay.Provider.all(),
        {:ok, fields} <- [MishkaPay.credential_fields(provider.id())],
        do: {provider.label(), fields}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <div class="flex flex-wrap items-center justify-between gap-2">
        <h1 class="text-2xl font-semibold">Staff</h1>
        <div class="flex items-center gap-3 text-sm">
          <span data-testid="staff-signed-in">{@staff.email}, site {@staff.tenant}</span>
          <.link
            href={~p"/staff"}
            method="delete"
            class="btn btn-ghost btn-sm"
            data-testid="staff-sign-out"
          >
            Sign out
          </.link>
        </div>
      </div>

      <section class="space-y-3" data-testid="staff-payments">
        <.section_title icon="hero-banknotes" title="Paid by hand" />
        <.hint>Payment :mark_paid, :cancel, :refund, actor: the staff member</.hint>
        <p :if={@rows == []} class="text-sm opacity-70" data-testid="staff-empty">
          No order paid by hand yet.
        </p>

        <div
          :for={row <- @rows}
          class="border-t border-base-300 pt-3 space-y-2"
          data-testid="staff-payment"
        >
          <div class="flex flex-wrap gap-3 text-sm">
            <code class="text-xs opacity-70">{row.reference}</code>
            <span data-testid="staff-status">{row.status}</span>
            <span data-testid="staff-received">
              {row.amount_captured} of {row.amount} {row.currency} received
            </span>
            <span data-testid="staff-refunded">{row.amount_refunded} given back</span>
          </div>
          <form
            id={"settle-" <> row.id}
            phx-submit="settle"
            class="flex flex-wrap items-end gap-2"
            data-testid="staff-settle"
          >
            <input type="hidden" name="payment" value={row.id} />
            <input
              name="amount"
              placeholder="all of it"
              aria-label="Amount"
              inputmode="decimal"
              class="input input-sm w-28"
              data-testid="staff-amount"
            />
            <input
              name="reference"
              placeholder="receipt number"
              aria-label="Receipt number"
              class="input input-sm w-40"
              data-testid="staff-reference"
            />
            <button name="do" value="mark_paid" class="btn btn-sm" data-testid="staff-mark-paid">
              Money received
            </button>
            <button name="do" value="refund" class="btn btn-sm" data-testid="staff-refund">
              Give back
            </button>
            <button name="do" value="cancel" class="btn btn-sm" data-testid="staff-cancel">
              Cancel
            </button>
          </form>
        </div>
      </section>

      <section class="space-y-3" data-testid="credential-fields">
        <.section_title icon="hero-key" title="The keys each provider needs" />
        <.hint>MishkaPay.credential_fields/1</.hint>
        <div class="flex flex-wrap gap-6 text-sm">
          <div :for={{label, fields} <- @keys} data-testid="credential-fields-provider">
            <h3 class="font-medium">{label}</h3>
            <p :if={fields == []} class="opacity-70">needs no key</p>
            <ul>
              <li :for={field <- fields} title={field.help}>
                {field.label}<span :if={field.required}> (required)</span><span :if={field.secret}>, secret</span>
              </li>
            </ul>
          </div>
        </div>
      </section>
    </Layouts.app>
    """
  end
end
