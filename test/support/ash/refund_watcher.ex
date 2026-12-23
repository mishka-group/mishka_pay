# SPDX-FileCopyrightText: 2026 Mishka Group contributors <https://github.com/mishka-group/mishka_pay/graphs/contributors>
#
# SPDX-License-Identifier: Apache-2.0

defmodule MishkaPay.Support.RefundWatcher do
  @moduledoc "A host's `mishka_pay:refund:changed` listener: it tells the test what changed."

  use MishkaInstaller.Event.Hook, event: "mishka_pay:refund:changed"

  @impl true
  def call(%{refund: refund, record: record} = state) do
    case Process.get(:"$callers") do
      [_ | _] = callers -> send(List.last(callers), {:refund_changed, refund, record})
      _none -> :ok
    end

    {:reply, state}
  end
end
