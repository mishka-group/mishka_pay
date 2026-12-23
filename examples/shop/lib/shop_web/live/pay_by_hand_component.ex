defmodule ShopWeb.PayByHandComponent do
  @moduledoc """
  The buyer's side of a payment that is not made by card online (`MishkaPay.Providers.Offline`): cash
  on delivery, a bank transfer, paid at pickup. A signed-in member opens the order
  (`Shop.Pay.Payment` `:start_checkout`, the member as the actor) and sees how their own orders
  stand. Nothing here settles one: staff do, on `ShopWeb.StaffLive`.
  """

  use ShopWeb, :live_component

  require Ash.Query

  import ShopWeb.PayComponents, only: [hint: 1, section_title: 1]

  alias Shop.Pay.Payment

  @ways [
    {"cash_on_delivery", "Cash on delivery"},
    {"bank_transfer", "Bank transfer"},
    {"pay_at_pickup", "Pay at pickup"}
  ]

  @impl true
  def update(assigns, socket),
    do: {:ok, socket |> assign(ways: @ways) |> assign(known(assigns)) |> load()}

  defp known(assigns), do: Map.take(assigns, [:id, :tenant, :member])

  @impl true
  def handle_event("open", _params, %{assigns: %{member: nil}} = socket),
    do: {:noreply, say(socket, :error, "Sign in first, under Members and access.")}

  def handle_event("open", %{"way" => way, "amount" => amount}, socket) do
    with {:ok, checkout} <- open(way, amount, socket.assigns),
         {:ok, _row} <- sync(checkout) do
      {:noreply, socket |> load() |> say(:info, "The order waits for its money.")}
    else
      {:error, error} -> {:noreply, say(socket, :error, MishkaPay.Ash.message(error))}
    end
  end

  defp open(way, amount, %{tenant: tenant, member: member}) do
    checkout = %{
      provider: "offline",
      tenant: tenant,
      items: [%{name: "Tea", amount: %{amount: amount, currency: "USD"}, quantity: 1}],
      payment_methods: [way],
      reference: "hand-" <> Ash.UUID.generate(),
      success_url: url(~p"/"),
      cancel_url: url(~p"/")
    }

    Payment
    |> Ash.ActionInput.for_action(:start_checkout, %{checkout: checkout}, actor: member)
    |> Ash.run_action()
  end

  # The shop's own step, not the buyer's: the row of the payment just opened, as its provider has it.
  defp sync(checkout) do
    input = %{
      provider: "offline",
      payment_id: checkout.payment_id,
      tenant: checkout.tenant
    }

    Ash.create(Payment, input, action: :sync, authorize?: false)
  end

  defp load(%{assigns: %{member: nil}} = socket), do: assign(socket, rows: [])

  defp load(%{assigns: %{member: member}} = socket) do
    rows =
      Payment
      |> Ash.Query.filter(provider == "offline")
      |> Ash.Query.sort(inserted_at: :desc)
      |> Ash.Query.limit(10)
      |> Ash.read!(actor: member)

    assign(socket, rows: rows)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <section class="space-y-4" data-testid="by-hand">
      <.section_title icon="hero-banknotes" title="Pay without a card" />
      <.hint>Payment :start_checkout with provider "offline", actor: the member</.hint>
      <p :if={!@member} class="text-sm opacity-70" data-testid="by-hand-sign-in">
        <a href="#members" class="link">Sign in</a> to order this way.
      </p>

      <form
        :if={@member}
        id="by-hand-form"
        phx-submit="open"
        phx-target={@myself}
        class="flex flex-wrap items-end gap-2"
        data-testid="by-hand-form"
      >
        <label class="fieldset">
          <span class="fieldset-legend">Paid by</span>
          <select name="way" class="select select-sm" data-testid="by-hand-way">
            <option :for={{way, label} <- @ways} value={way}>{label}</option>
          </select>
        </label>
        <label class="fieldset">
          <span class="fieldset-legend">Amount (USD)</span>
          <input
            name="amount"
            value="30.00"
            inputmode="decimal"
            class="input input-sm"
            data-testid="by-hand-amount"
          />
        </label>
        <button class="btn btn-sm btn-primary" data-testid="by-hand-open">Order</button>
      </form>

      <div
        :for={row <- @rows}
        class="flex flex-wrap gap-3 border-t border-base-300 pt-3 text-sm"
        data-testid="by-hand-row"
      >
        <code class="text-xs opacity-70">{row.reference}</code>
        <span data-testid="by-hand-status">{row.status}</span>
        <span data-testid="by-hand-received">
          {row.amount_captured} of {row.amount} {row.currency} received
        </span>
      </div>

      <p class="text-sm opacity-70">
        Staff record the money on <.link
          navigate={~p"/staff"}
          class="link"
          data-testid="by-hand-staff"
        >their own page</.link>.
      </p>
    </section>
    """
  end

  defp say(socket, kind, message) do
    send(self(), {:flash, kind, message})
    socket
  end
end
