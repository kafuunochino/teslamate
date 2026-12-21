defmodule TeslaMate.Vehicles.Vehicle.WakeLog do
  @moduledoc """
  Recent status-only checks for one running collector. A row starts with
  a light online response and ends when the probe is cleared or the collector
  proceeds to detail reads. No positions, identifiers or API payloads are kept.
  """

  @limit 8

  def observe([%{outcome: :checking} = entry | rest]),
    do: [%{entry | checks: entry.checks + 1} | rest]

  def observe(history) do
    entry = %{at: System.system_time(:second), checks: 1, outcome: :checking}
    [entry | Enum.take(history, @limit - 1)]
  end

  def finish([%{outcome: :checking} = entry | rest], result),
    do: [%{entry | outcome: result} | rest]

  def finish(history, _), do: history
end
