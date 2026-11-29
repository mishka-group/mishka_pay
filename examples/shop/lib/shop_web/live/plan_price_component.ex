defmodule ShopWeb.PlanPriceComponent do
  @moduledoc """
  A new price for the plan one subscription follows, in the subscriptions part of the demo shop:
  at a provider whose subscriptions each follow a plan of their own (PayPal, `:plan_price_update`),
  "Change this plan's price" takes a new amount, in the plan's currency, and optionally the billing
  cycle it is for, and calls `MishkaPay.update_plan_price/1` with the shop's tenant. The plan is
  shown as the provider answered it. A provider without the capability (Stripe) never shows it:
  the subscriptions part asks `MishkaPay.Provider.capable/2` first.

  The plan's id is the subscription's item `:id` (`P-...` at PayPal).
  """

  use ShopWeb, :live_component

  import ShopWeb.PayComponents, only: [hint: 1]

  @impl true
  def mount(socket), do: {:ok, assign(socket, subscription: nil, plan: nil, open?: false)}

  @impl true
  def update(%{subscription: subscription} = assigns, socket) do
    socket =
      case socket.assigns.subscription do
        %{id: id} when id == subscription.id -> socket
        _another -> assign(socket, plan: nil, open?: false, form: start_form(subscription))
      end

    {:ok, assign(socket, subscription: subscription, tenant: assigns.tenant)}
  end

  @impl true
  def handle_event("open", _params, socket), do: {:noreply, assign(socket, open?: true)}

  def handle_event("draft", params, socket),
    do: {:noreply, assign(socket, form: Map.take(params, ["amount", "cycle"]))}

  def handle_event("change", params, socket) do
    socket = assign(socket, form: Map.take(params, ["amount", "cycle"]))

    case MishkaPay.update_plan_price(attrs(params, socket.assigns)) do
      {:ok, plan} ->
        new_socket =
          socket
          |> assign(plan: plan, open?: false)
          |> say(:info, "#{plan.id} now costs #{Money.to_string!(plan.amount)} a period.")

        {:noreply, new_socket}

      {:error, error} ->
        {:noreply, say(socket, :error, MishkaPay.Ash.message(error))}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="mt-3 border-t border-base-300 pt-3 space-y-2" data-testid="plan-price">
      <div class="flex flex-wrap items-center gap-2">
        <h5 class="text-sm font-medium">This plan's price</h5>
        <code class="text-xs opacity-70" data-testid="plan-price-id">{plan_id(@subscription)}</code>
        <button
          :if={!@open?}
          class="btn btn-xs"
          phx-click="open"
          phx-target={@myself}
          data-testid="plan-price-open"
        >
          Change this plan's price
        </button>
      </div>
      <p class="text-xs opacity-70" data-testid="plan-price-rule">
        PayPal emails every subscriber of the plan; a bill within 10 days of the change still takes the old price once, and the next cycle the new one.
      </p>

      <form
        :if={@open?}
        id="plan-price-form"
        phx-change="draft"
        phx-submit="change"
        phx-target={@myself}
        class="grid gap-2 sm:grid-cols-3 items-end text-sm"
        data-testid="plan-price-form"
      >
        <.hint>MishkaPay.update_plan_price/1</.hint>
        <label class="fieldset">
          <span class="fieldset-legend">New amount ({currency(@subscription)})</span>
          <input
            name="amount"
            value={@form["amount"]}
            inputmode="decimal"
            class="input input-sm"
            data-testid="plan-price-amount"
          />
        </label>
        <label class="fieldset">
          <span class="fieldset-legend">Billing cycle (left empty: the regular one)</span>
          <input
            type="number"
            min="1"
            max="99"
            name="cycle"
            value={@form["cycle"]}
            class="input input-sm"
            data-testid="plan-price-cycle"
          />
        </label>
        <button
          class="btn btn-sm btn-primary"
          phx-disable-with="Asking PayPal..."
          data-testid="plan-price-submit"
        >
          Change the price
        </button>
      </form>

      <dl :if={@plan} class="grid grid-cols-2 gap-y-1 text-xs" data-testid="plan-price-answer">
        <dt class="opacity-70">Plan</dt>
        <dd class="font-mono">{@plan.id}</dd>
        <dt class="opacity-70">Status</dt>
        <dd data-testid="plan-price-status">{@plan.status}</dd>
        <dt class="opacity-70">Price</dt>
        <dd data-testid="plan-price-amount-now">{Money.to_string!(@plan.amount)}</dd>
        <dt class="opacity-70">Billing cycle</dt>
        <dd data-testid="plan-price-sequence">{@plan.billing_cycle_sequence}</dd>
        <dt class="opacity-70">Every</dt>
        <dd>{@plan.interval_count} {@plan.interval}</dd>
        <dt class="opacity-70">Price set</dt>
        <dd>{time(@plan.price_updated_at)}</dd>
      </dl>
    </div>
    """
  end

  # The plan's currency is the subscription's own: the new amount is always in it.
  defp attrs(params, %{subscription: subscription, tenant: tenant}) do
    %{
      provider: subscription.provider,
      tenant: tenant,
      plan_id: plan_id(subscription),
      amount: %{amount: String.trim(params["amount"] || ""), currency: currency(subscription)},
      billing_cycle_sequence: cycle(params["cycle"])
    }
  end

  defp cycle(text) do
    case Integer.parse(String.trim(text || "")) do
      {cycle, ""} -> cycle
      _empty -> nil
    end
  end

  defp start_form(subscription) do
    amount =
      case first(subscription) do
        %{amount: %Money{} = money} -> Decimal.to_string(money.amount, :normal)
        _none -> ""
      end

    %{"amount" => amount, "cycle" => ""}
  end

  defp plan_id(subscription), do: first(subscription) && first(subscription).id

  defp currency(subscription) do
    case first(subscription) do
      %{amount: %Money{currency: currency}} -> to_string(currency)
      _none -> "USD"
    end
  end

  defp first(%{items: [item | _rest]}), do: item
  defp first(_none), do: nil

  defp time(nil), do: "–"
  defp time(%DateTime{} = time), do: Calendar.strftime(time, "%Y-%m-%d %H:%M")

  defp say(socket, kind, message) do
    send(self(), {:flash, kind, message})
    socket
  end
end
