defmodule TeslaApi.Stream.Data do
  @derive {Inspect, only: [:time, :power, :shift_state]}
  defstruct ~w(time speed odometer soc elevation est_heading est_lat est_lng power shift_state range
               est_range heading)a

  # An explicit empty power field is a valid idle signal. A truncated frame
  # or unreadable number is not an idle signal and must not change the probe.
  def decode(%{time: time, power: power, shift_state: shift} = raw)
      when byte_size(time) in 1..16 and shift in ["", "P", "D", "N", "R"] do
    with {ms, ""} when ms > 0 <- Integer.parse(time),
         true <- ms <= System.system_time(:millisecond) + 5000,
         {:ok, dt} <- DateTime.from_unix(ms, :millisecond),
         sample = into(Map.put(raw, :time, dt)),
         true <- power == "" or is_number(sample.power),
         true <- valid_position?(sample) do
      {:ok, sample}
    else
      _ -> :error
    end
  end

  def decode(_), do: :error

  # Retain the original converter for callers with a complete, trusted map.
  def into!(raw) do
    raw
    |> Map.update(:time, nil, fn value ->
      value |> String.to_integer() |> DateTime.from_unix!(:millisecond)
    end)
    |> into()
  end

  defp valid_position?(%{shift_state: s, est_lat: lat, est_lng: lng}) when s in ~w(D N R),
    do:
      is_number(lat) and is_number(lng) and lat >= -90 and lat <= 90 and lng >= -180 and
        lng <= 180

  defp valid_position?(_), do: true

  defp into(raw) do
    data =
      raw
      |> Map.update(:elevation, nil, &to_i/1)
      |> Map.update(:est_heading, nil, &to_i/1)
      |> Map.update(:est_lat, nil, &to_f/1)
      |> Map.update(:est_lng, nil, &to_f/1)
      |> Map.update(:est_range, nil, &to_i/1)
      |> Map.update(:heading, nil, &to_i/1)
      |> Map.update(:odometer, nil, &to_f/1)
      |> Map.update(:power, nil, &to_i/1)
      |> Map.update(:range, nil, &to_i/1)
      |> Map.update(:shift_state, nil, &to_s/1)
      |> Map.update(:soc, nil, &to_i/1)
      |> Map.update(:speed, nil, &to_i/1)

    struct!(__MODULE__, data)
  end

  defp to_s(""), do: nil
  defp to_s(str), do: str

  defp to_f(""), do: nil
  defp to_f(str), do: parse(Float, str)

  defp to_i(""), do: nil
  defp to_i(str), do: parse(Integer, str)

  defp parse(mod, str) when mod in [Integer, Float] do
    case apply(mod, :parse, [str]) do
      {f, ""} -> f
      _ -> nil
    end
  end
end
