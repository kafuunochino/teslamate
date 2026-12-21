defmodule TeslaMate.TeslaFleet.Arguments do
  @moduledoc "Convert the fields of a known operation to its fixed Fleet API payload."
  def cast(%{fields: fields, id: id}, raw) when is_map(raw) do
    keys = Enum.map(fields, & &1.key)

    with true <- Enum.all?(Map.keys(raw), &(&1 in keys)),
         {:ok, args} <- Enum.reduce_while(fields, {:ok, %{}}, &parse(&1, raw, &2)) do
      prepare(id, args)
    else
      false -> {:error, :invalid_arguments}
      error -> error
    end
  end

  def cast(_, _), do: {:error, :invalid_arguments}

  defp parse(f, raw, {:ok, map}) do
    value = raw[f.key]

    cond do
      value in ["", nil] and not f.required ->
        {:cont, {:ok, map}}

      value in ["", nil] ->
        {:halt, {:error, {:field, f.label}}}

      true ->
        case decode(f, value) do
          {:ok, result} -> {:cont, {:ok, Map.put(map, f.key, result)}}
          _ -> {:halt, {:error, {:field, f.label}}}
        end
    end
  end

  defp decode(%{type: :days, options: opts}, days) when is_list(days) and length(days) in 1..7 do
    allowed = Enum.map(opts, &elem(&1, 0))

    if Enum.all?(days, &(&1 in allowed)) and Enum.uniq(days) == days,
      do: {:ok, Enum.filter(allowed, &(&1 in days)) |> Enum.join(",")}
  end

  defp decode(_, value) when not is_binary(value) or byte_size(value) > 32_768, do: :error

  defp decode(%{type: :select, options: opts}, v) do
    if pair = Enum.find(opts, &(to_string(elem(&1, 0)) == v)), do: {:ok, elem(pair, 0)}
  end

  defp decode(%{type: t, min: low, max: high}, v)
       when t in [:integer, :number] and byte_size(v) <= 24 do
    result = if t == :integer, do: Integer.parse(v), else: Float.parse(v)
    with {n, ""} when n >= low and n <= high <- result, do: {:ok, n}
  end

  defp decode(%{type: :pin}, v), do: if(Regex.match?(~r/\A[0-9]{4}\z/, v), do: {:ok, v})

  defp decode(%{type: :identifier}, v),
    do: if(Regex.match?(~r/\A[A-Za-z0-9_-]{1,128}\z/, v), do: {:ok, v})

  defp decode(%{type: :date}, v) when byte_size(v) == 10 do
    with {:ok, %Date{year: y} = d} when y in 2000..2100 <- Date.from_iso8601(v),
         do: {:ok, Date.to_iso8601(d)},
         else: (_ -> :error)
  end

  defp decode(%{type: :timezone}, v) when byte_size(v) <= 64 do
    if v == "UTC" or Tzdata.zone_exists?(v), do: {:ok, v}
  end

  defp decode(%{type: :time}, <<h::binary-size(2), ":", m::binary-size(2)>> = v) do
    if Regex.match?(~r/\A(?:[01][0-9]|2[0-3]):[0-5][0-9]\z/, v),
      do: {:ok, String.to_integer(h) * 60 + String.to_integer(m)}
  end

  defp decode(%{type: :waypoints}, v) when byte_size(v) <= 2500 do
    points = String.split(v, ",", parts: 26) |> Enum.map(&String.trim/1)

    if length(points) <= 25 and
         Enum.all?(points, &Regex.match?(~r/\A(?:refId:)?[A-Za-z0-9_-]{1,128}\z/, &1)),
       do:
         {:ok, Enum.map_join(points, ",", &("refId:" <> String.replace_prefix(&1, "refId:", "")))}
  end

  defp decode(%{type: :json, max: max}, v) when byte_size(v) <= max do
    with {:ok, %{} = data} when map_size(data) > 0 <- Jason.decode(v),
         true <- shallow?(data, 0),
         do: {:ok, data},
         else: (_ -> :error)
  end

  defp decode(%{type: t, max: max}, v) when t in [:text, :password] do
    value = String.trim(v)

    if String.length(value) in 1..max and not Regex.match?(~r/[\x00-\x1f\x7f]/u, value),
      do: {:ok, value}
  end

  defp decode(_, _), do: :error

  defp shallow?(_, depth) when depth > 12, do: false

  defp shallow?(m, depth) when is_map(m),
    do: Enum.all?(m, fn {_k, v} -> shallow?(v, depth + 1) end)

  defp shallow?(l, depth) when is_list(l), do: Enum.all?(l, &shallow?(&1, depth + 1))
  defp shallow?(_, _), do: true

  defp prepare("navigation_request", %{"destination" => text}) do
    {:ok,
     %{
       "type" => "share_ext_content_raw",
       "value" => %{
         "android.intent.ACTION" => "android.intent.action.SEND",
         "android.intent.TYPE" => "text/plain",
         "android.intent.TEXT" => text,
         "android.intent.extra.TEXT" => text
       },
       "locale" => "zh-CN",
       "timestamp_ms" => Integer.to_string(System.system_time(:millisecond))
     }}
  end

  defp prepare("schedule_software_update", %{"offset_min" => minutes}),
    do: {:ok, %{"offset_sec" => minutes * 60}}

  defp prepare(_, %{"limit_kmh" => kmh}), do: {:ok, %{"limit_mph" => round(kmh / 1.609344)}}

  defp prepare("upcoming_calendar_entries", %{"calendar_data" => object}) do
    if is_map(object["calendar_data"]) or is_list(object["calendar_data"]),
      do: {:ok, %{"calendar_data" => Jason.encode!(object)}},
      else: {:error, :invalid_arguments}
  end

  defp prepare("add_charge_schedule", params) do
    start = params["start_enabled"]
    stop = params["end_enabled"]

    if (start or stop) and (not start or is_integer(params["start_time"])) and
         (not stop or is_integer(params["end_time"])) do
      fields = if start, do: params, else: Map.delete(params, "start_time")
      {:ok, if(stop, do: fields, else: Map.delete(fields, "end_time"))}
    else
      {:error, :invalid_schedule}
    end
  end

  defp prepare("window_control", p) do
    if Map.has_key?(p, "lat") == Map.has_key?(p, "lon"),
      do: {:ok, p},
      else: {:error, :invalid_coordinates}
  end

  defp prepare("set_temps", p) do
    if Enum.all?(p, fn {_, n} -> trunc(n * 2) == n * 2 end),
      do: {:ok, p},
      else: {:error, :invalid_temperature}
  end

  defp prepare("time_of_use_settings", %{"tariff_content_v2" => obj} = p) do
    if is_map(obj["seasons"]) and map_size(obj["seasons"]) > 0,
      do: {:ok, %{"tou_settings" => p}},
      else: {:error, :invalid_tariff}
  end

  defp prepare("enterprise_payer", p), do: {:ok, Map.put(p, "role", "CHARGING")}

  defp prepare(_, %{"start_date" => from, "end_date" => to} = p) do
    if Date.diff(Date.from_iso8601!(to), Date.from_iso8601!(from)) in 0..366,
      do: {:ok, p},
      else: {:error, :invalid_date_range}
  end

  defp prepare(_, p) when is_map_key(p, "start_date") or is_map_key(p, "end_date"),
    do: {:error, :invalid_date_range}

  defp prepare(_, p), do: {:ok, p}
end
