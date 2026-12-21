defmodule TeslaMate.Accounts.Audit do
  @moduledoc "Administrator-only search over the complete audit history."
  import Ecto.Query
  alias TeslaMate.{Accounts, Repo}
  alias TeslaMate.Accounts.AuditEvent

  @page_size 12

  def page(actor, filters, cursor \\ nil) do
    if Accounts.authorized_admin?(actor) do
      query =
        from e in AuditEvent,
          left_join: actor in assoc(e, :actor_user),
          left_join: target in assoc(e, :target_user),
          left_join: car in assoc(e, :car),
          order_by: [desc: e.inserted_at, desc: e.id],
          limit: @page_size + 1,
          select: %{
            id: e.id,
            inserted_at: e.inserted_at,
            action: e.action,
            actor: actor.name,
            target: target.name,
            same_user: e.actor_user_id == e.target_user_id,
            vehicle: coalesce(car.name, car.marketing_name),
            car_id: e.car_id
          }

      {rows, more} =
        query
        |> search(String.trim(filters.q))
        |> action(filters.action)
        |> on_day(filters.day)
        |> before_cursor(cursor)
        |> Repo.all()
        |> Enum.split(@page_size)

      last = List.last(rows)
      next = if more != [], do: {last.inserted_at, last.id}
      {rows, next}
    else
      {[], nil}
    end
  end

  defp search(query, ""), do: query

  defp search(query, term) do
    # Treat %, _ and backslashes as ordinary search text. Do not include
    # secrets, event metadata or VINs in either search or results.
    where(
      query,
      [_, actor, target, car],
      fragment(
        "strpos(lower(concat_ws(' ', ?, ?, ?, ?, ?, ?)), lower(?)) > 0",
        actor.name,
        actor.email,
        target.name,
        target.email,
        car.name,
        car.marketing_name,
        ^term
      )
    )
  end

  defp action(query, ""), do: query
  defp action(query, value), do: where(query, [e], e.action == ^value)

  defp on_day(query, ""), do: query

  defp on_day(query, day) do
    case Date.from_iso8601(day) do
      {:ok, %Date{year: year} = date} when year in 1..9998 ->
        first =
          DateTime.new!(date, ~T[00:00:00], "Asia/Shanghai") |> DateTime.shift_zone!("Etc/UTC")

        last =
          DateTime.new!(Date.add(date, 1), ~T[00:00:00], "Asia/Shanghai")
          |> DateTime.shift_zone!("Etc/UTC")

        where(query, [e], e.inserted_at >= ^first and e.inserted_at < ^last)

      _ ->
        where(query, false)
    end
  end

  # New logins between requests cannot duplicate or skip existing rows.
  defp before_cursor(query, nil), do: query

  defp before_cursor(query, {time, id}) do
    where(query, [e], e.inserted_at < ^time or (e.inserted_at == ^time and e.id < ^id))
  end
end
