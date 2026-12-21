defmodule TeslaMate.TeslaFleet.Audit do
  @moduledoc "Atomic one-use receipts. Only operation metadata is persisted."
  alias TeslaMate.Repo
  import Ecto.Query

  def run(user_id, car_id, op, nonce, fun) do
    with {:ok, id} <- reserve(user_id, car_id, op, nonce) do
      result = invoke(fun)
      {state, reason} = outcome(result)

      from(a in "fleet_actions", prefix: "private", where: a.id == ^id)
      |> Repo.update_all(set: [state: state, reason: reason, updated_at: DateTime.utc_now()])

      result
    end
  end

  defp invoke(fun) do
    fun.()
  rescue
    _ -> {:error, :unknown_result}
  catch
    :exit, _ -> {:error, :unknown_result}
  end

  defp outcome({:ok, _}), do: {"ok", nil}

  defp outcome({:error, reason})
       when reason in [:network_error, :invalid_response, :unknown_result],
       do: {"unknown", Atom.to_string(reason)}

  defp outcome({:error, {:http, n}}) when n >= 500 or n == 408, do: {"unknown", "http_#{n}"}
  defp outcome({:error, {:http, n}}), do: {"failed", "http_#{n}"}
  defp outcome({:error, reason}) when is_atom(reason), do: {"failed", Atom.to_string(reason)}
  defp outcome(_), do: {"failed", "rejected"}

  defp reserve(user, car, op, nonce) do
    Repo.transaction(fn ->
      # A short database lock protects the receipt, never the network call.
      Repo.query!("SELECT pg_advisory_xact_lock(847300005, $1::integer)", [user])
      if car, do: Repo.query!("SELECT pg_advisory_xact_lock(847300006, $1::integer)", [car])

      now = DateTime.utc_now()
      hash = :crypto.hash(:sha256, nonce)
      events = from(a in "fleet_actions", prefix: "private")

      recent =
        from a in events, where: a.user_id == ^user and a.inserted_at > ^DateTime.add(now, -180)

      target =
        if car,
          do:
            from(a in events,
              where: a.car_id == ^car and a.inserted_at > ^DateTime.add(now, -180)
            ),
          else: recent

      gap =
        cond do
          op.id == "wake_up" -> 60
          op.id == "vehicle_data" -> 15
          op.kind == :read -> 1
          true -> 4
        end

      cond do
        Repo.exists?(from a in events, where: a.nonce_hash == ^hash) ->
          Repo.rollback(:already_sent)

        Repo.exists?(from a in target, where: a.state == "pending") ->
          Repo.rollback(:in_progress)

        Repo.exists?(
          from a in recent,
            where: a.reason == "rate_limited" and a.updated_at > ^DateTime.add(now, -60)
        ) ->
          Repo.rollback(:rate_limited)

        Repo.exists?(
          from a in target,
            where:
              a.operation == ^op.id and
                  (a.inserted_at > ^DateTime.add(now, -gap) or
                     (a.state == "unknown" and a.updated_at > ^DateTime.add(now, -60)))
        ) ->
          Repo.rollback(:cooldown)

        Repo.aggregate(from(a in recent, where: a.inserted_at > ^DateTime.add(now, -60)), :count) >=
            30 ->
          Repo.rollback(:cooldown)

        true ->
          row = %{
            user_id: user,
            car_id: car,
            operation: op.id,
            nonce_hash: hash,
            state: "pending",
            inserted_at: now,
            updated_at: now
          }

          case Repo.insert_all("fleet_actions", [row],
                 prefix: "private",
                 returning: [:id],
                 on_conflict: :nothing
               ) do
            {1, [%{id: id}]} -> id
            _ -> Repo.rollback(:already_sent)
          end
      end
    end)
  end

  def recent(user_id, car_id, limit \\ 16) do
    query =
      from a in "fleet_actions",
        prefix: "private",
        where: a.user_id == ^user_id,
        order_by: [desc: a.inserted_at],
        limit: ^limit,
        select: %{
          at: type(a.inserted_at, :utc_datetime_usec),
          car_id: a.car_id,
          id: a.operation,
          state: a.state,
          reason: a.reason
        }

    query =
      if car_id,
        do: from(a in query, where: is_nil(a.car_id) or a.car_id == ^car_id),
        else: from(a in query, where: is_nil(a.car_id))

    Repo.all(query)
  end
end
