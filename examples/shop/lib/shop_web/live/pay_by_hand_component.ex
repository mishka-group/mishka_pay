defmodule ShopWeb.PayByHandComponent do
  @moduledoc """
  Payments that are not made by card online (`MishkaPay.Providers.Offline`): an order paid on
  delivery, by bank transfer or at pickup waits here until a person marks it paid, whole or in part,
  cancels it or gives money back. Each button is an action of the payment's row
  (`:mark_paid`, `:cancel`, `:refund`), and says who did it.

  Above it, the keys each installed provider needs (`MishkaPay.credential_fields/1`), as a settings
  page would draw their form.
  """

  use ShopWeb, :live_component

  require Ash.Query

  import ShopWeb.PayComponents, only: [hint: 1, section_title: 1]

  @ways [
    {"cash_on_delivery", "Cash on delivery"},
    {"bank_transfer", "Bank transfer"},
    {"pay_at_pickup", "Pay at pickup"}
  ]

  @clerk "demo-clerk"

  @impl true
  def update(assigns, socket) do
    tenant = assigns[:tenant] || socket.assigns.tenant
    {:ok, socket |> assign(tenant: tenant, ways: @ways, keys: keys()) |> load()}
  end

  @impl true
  def handle_event("open", %{"way" => way, "amount" => amount}, socket) do
    attrs = %{
      provider: "offline",
      tenant: socket.assigns.tenant,
      items: [%{name: "Tea by hand", amount: usd(amount), quantity: 1}],
      payment_methods: [way],
      reference: "hand-#{System.unique_integer([:positive])}",
      success_url: ShopWeb.Endpoint.url(),
      cancel_url: ShopWeb.Endpoint.url()
    }

    with {:ok, checkout} <- MishkaPay.checkout(attrs),
         {:ok, _row} <- sync(checkout) do
      {:noreply, socket |> load() |> say(:info, "The order waits for its money.")}
    else
      {:error, error} -> {:noreply, say(socket, :error, MishkaPay.Ash.message(error))}
    end
  end

  def handle_event("settle", %{"payment" => id, "do" => "cancel"}, socket),
    do: run(socket, id, :cancel, %{by: @clerk}, "Canceled.")

  def handle_event("settle", %{"payment" => id, "do" => "refund"} = params, socket),
    do: run(socket, id, :refund, money(params), "Money given back.")

  def handle_event("settle", %{"payment" => id} = params, socket),
    do: run(socket, id, :mark_paid, money(params), "Money received.")

  defp run(socket, id, action, input, done) do
    with %{} = row <- Enum.find(socket.assigns.rows, &(&1.id == id)),
         {:ok, _row} <-
           row |> Ash.Changeset.for_update(action, input) |> Ash.update(authorize?: false) do
      {:noreply, socket |> load() |> say(:info, done)}
    else
      nil -> {:noreply, say(socket, :error, "That payment is not here.")}
      {:error, error} -> {:noreply, say(socket, :error, MishkaPay.Ash.message(error))}
    end
  end

  # Left empty, an amount is all that is owed, or all that is left to give back.
  defp money(params) do
    %{by: @clerk, amount: params["amount"], reference: params["reference"]}
    |> Map.reject(fn {_name, value} -> value in [nil, ""] end)
    |> then(&if(&1[:amount], do: %{&1 | amount: usd(&1.amount)}, else: &1))
  end

  defp usd(amount), do: %{amount: amount, currency: "USD"}

  defp sync(checkout) do
    Ash.create(
      Shop.Pay.Payment,
      %{provider: "offline", payment_id: checkout.payment_id, tenant: checkout.tenant},
      action: :sync,
      authorize?: false
    )
  end

  defp load(socket) do
    rows =
      Shop.Pay.Payment
      |> Ash.Query.filter(provider == "offline" and tenant == ^socket.assigns.tenant)
      |> Ash.Query.sort(inserted_at: :desc)
      |> Ash.Query.limit(10)
      |> Ash.read!(authorize?: false)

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
    <section class="space-y-4" data-testid="by-hand">
      <.section_title icon="hero-banknotes" title="Paid by hand" />

      <div class="flex flex-wrap gap-6 text-sm" data-testid="credential-fields">
        <.hint>MishkaPay.credential_fields/1</.hint>
        <div :for={{label, fields} <- @keys} data-testid="credential-fields-provider">
          <h5 class="font-medium">{label}</h5>
          <p :if={fields == []} class="opacity-70">needs no key</p>
          <ul>
            <li :for={field <- fields} title={field.help}>
              {field.label}<span :if={field.required}> (required)</span><span :if={field.secret}>, secret</span>
            </li>
          </ul>
        </div>
      </div>

      <form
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

      <p :if={@rows == []} class="text-sm opacity-70" data-testid="by-hand-empty">
        No order paid by hand yet.
      </p>

      <div
        :for={row <- @rows}
        class="border-t border-base-300 pt-3 space-y-2"
        data-testid="by-hand-row"
      >
        <div class="flex flex-wrap gap-3 text-sm">
          <code class="text-xs opacity-70">{row.reference}</code>
          <span data-testid="by-hand-status">{row.status}</span>
          <span data-testid="by-hand-received">{row.amount_captured} of {row.amount} {row.currency} received</span>
          <span data-testid="by-hand-refunded">{row.amount_refunded} given back</span>
        </div>
        <form
          id={"by-hand-" <> row.id}
          phx-submit="settle"
          phx-target={@myself}
          class="flex flex-wrap items-end gap-2"
          data-testid="by-hand-settle"
        >
          <input type="hidden" name="payment" value={row.id} />
          <input
            name="amount"
            placeholder="all of it"
            aria-label="Amount"
            inputmode="decimal"
            class="input input-sm w-28"
            data-testid="by-hand-settle-amount"
          />
          <input
            name="reference"
            placeholder="receipt number"
            aria-label="Receipt number"
            class="input input-sm w-40"
            data-testid="by-hand-settle-reference"
          />
          <button name="do" value="mark_paid" class="btn btn-sm" data-testid="by-hand-mark-paid">Money received</button>
          <button name="do" value="refund" class="btn btn-sm" data-testid="by-hand-refund">Give back</button>
          <button name="do" value="cancel" class="btn btn-sm" data-testid="by-hand-cancel">Cancel</button>
        </form>
      </div>
    </section>
    """
  end

  defp say(socket, kind, message) do
    send(self(), {:flash, kind, message})
    socket
  end
end
