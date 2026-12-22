defmodule TeslaMate.SleepRange do
  @moduledoc """
  A rolling period or inclusive Beijing calendar dates. Queries always use a
  half-open UTC window and stop at the time of the request for today's data.
  """

  @zone "Asia/Shanghai"
  @presets [
    {"24 小时", 1},
    {"3 天", 3},
    {"7 天", 7},
    {"30 天", 30},
    {"90 天", 90},
    {"180 天", 180},
    {"1 年", 365}
  ]
  @allowed Enum.map(@presets, &elem(&1, 1))

  def presets, do: @presets

  def resolve(request, now \\ DateTime.utc_now()) do
    today = local_date(now)

    case request do
      dates when is_map(dates) and (is_map_key(dates, "from") or is_map_key(dates, "to")) ->
        case dates(dates["from"], dates["to"], today) do
          {:ok, first, last} ->
            finish = if last == today, do: now, else: midnight(Date.add(last, 1))
            window(midnight(first), finish, first, last, today, nil)

          {:error, message} ->
            %{rolling(1, now, today) | error: message}
        end

      _ ->
        days = TeslaMate.Repo.parse_id(request, :integer)
        rolling(if(days in @allowed, do: days, else: 1), now, today)
    end
  end

  defp rolling(days, now, today) do
    start = DateTime.add(now, -days, :day)
    last = local_date(DateTime.add(now, -1, :microsecond))
    window(start, now, local_date(start), last, today, days)
  end

  defp window(start, finish, first, last, today, preset) do
    %{
      start_date: start,
      end_date: finish,
      from: first,
      to: last,
      today: today,
      historical?: is_nil(preset) and Date.before?(last, today),
      preset: preset,
      days: preset || Date.diff(last, first) + 1,
      error: nil
    }
  end

  defp dates(first, last, today) do
    with {:ok, a} <- parse(first), {:ok, b} <- parse(last) do
      cond do
        Date.after?(a, b) -> {:error, "开始日期不能晚于结束日期。"}
        Date.after?(b, today) -> {:error, "结束日期不能晚于北京时间今天。"}
        true -> {:ok, a, b}
      end
    else
      _ -> {:error, "请选择有效的开始日期和结束日期。"}
    end
  end

  # Bound user-controlled calendar expansion, including malformed URL parameters.
  defp parse(<<"20", _::binary-size(8)>> = date), do: Date.from_iso8601(date)
  defp parse(_), do: :error

  def month(<<value::binary-size(7)>>, today) do
    with {:ok, first} <- parse(value <> "-01"),
         false <- Date.after?(first, today) do
      last = Enum.min([today, Date.end_of_month(first)], Date)
      %{"from" => Date.to_iso8601(first), "to" => Date.to_iso8601(last)}
    else
      _ -> nil
    end
  end

  def month(_, _), do: nil

  def months(today, earliest, selected) do
    first =
      [Date.add(today, -365), earliest, selected]
      |> Enum.reject(&is_nil/1)
      |> Enum.min(Date)
      |> Date.beginning_of_month()

    for year <- today.year..first.year//-1,
        month <- 12..1//-1,
        date = Date.new!(year, month, 1),
        not Date.after?(date, today) and not Date.before?(date, first),
        do: {month_id(date), "#{year} 年 #{month} 月"}
  end

  def params(%{preset: nil} = range),
    do: %{"from" => Date.to_iso8601(range.from), "to" => Date.to_iso8601(range.to)}

  def params(%{preset: days}), do: days

  def month_id(date), do: Calendar.strftime(date, "%Y-%m")
  def local_date(time), do: time |> DateTime.shift_zone!(@zone) |> DateTime.to_date()

  def midnight(day),
    do: day |> DateTime.new!(~T[00:00:00], @zone) |> DateTime.shift_zone!("Etc/UTC")
end
