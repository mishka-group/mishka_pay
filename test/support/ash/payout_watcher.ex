# SPDX-FileCopyrightText: 2026 Mishka Group contributors <https://github.com/mishka-group/mishka_pay/graphs/contributors>
#
# SPDX-License-Identifier: Apache-2.0

defmodule MishkaPay.Support.PayoutWatcher do
  @moduledoc "A host's `mishka_pay:payout:changed` listener: it tells the test what changed."

  use MishkaInstaller.Event.Hook, event: "mishka_pay:payout:changed"

  @impl true
  def call(%{payout: payout, record: record} = state) do
    case Process.get(:"$callers") do
      [_ | _] = callers -> send(List.last(callers), {:payout_changed, payout, record})
      _none -> :ok
    end

    {:reply, state}
  end
end
