defmodule TeslaMate.ChargeCosts do
  @moduledoc """
  Manual charging costs scoped to the current user's accessible vehicles.
  """

  import Ecto.Query
  import Ecto.Changeset, except: [change: 1, change: 2]

  alias TeslaMate.Accounts
  alias TeslaMate.Accounts.User
  alias TeslaMate.Log.ChargingProcess
  alias TeslaMate.Repo

  def get(%User{} = user, id) do
    user |> scoped_query(Repo.parse_id(id, :integer)) |> Repo.one()
  end

  @doc """
  Compare a recovered browser draft with the freshly loaded bill. This is
  a UI conflict check only. Writes still verify access and lock the row.
  """
  def draft_base(%ChargingProcess{} = charge) do
    Jason.encode!([
      charge.id,
      charge.car_id,
      charge.cost,
      charge.duration_min,
      billed_energy(charge)
    ])
  end

  def change(%ChargingProcess{} = charge, attrs \\ %{}) do
    # Bound input before decimal casting/rounding. In particular, exponent
    # notation must not cause an unbounded allocation for a numeric field.
    amount = Map.get(attrs, "cost", Map.get(attrs, :cost))

    changeset =
      if plain_amount?(amount) do
        cast(charge, attrs, [:cost])
      else
        charge |> cast(%{}, [:cost]) |> add_error(:cost, "请输入有效金额")
      end

    case get_field(changeset, :cost) do
      %Decimal{coef: coefficient} when is_integer(coefficient) ->
        changeset
        |> validate_number(:cost, greater_than: -10_000, less_than: 10_000)
        |> validate_change(:cost, fn :cost, cost ->
          if Decimal.equal?(cost, Decimal.round(cost, 2)),
            do: [],
            else: [cost: "金额最多保留两位小数"]
        end)

      nil ->
        changeset

      _ ->
        add_error(changeset, :cost, "请输入有效金额")
    end
  end

  def update(%User{} = user, %ChargingProcess{} = previous, attrs) when is_map(attrs) do
    Repo.transaction(fn ->
      charge = user |> scoped_query(previous.id) |> lock("FOR UPDATE") |> Repo.one()

      cond do
        is_nil(charge) ->
          Repo.rollback(:forbidden)

        is_nil(charge.end_date) ->
          Repo.rollback(:in_progress)

        not same_cost?(charge.cost, previous.cost) ->
          Repo.rollback(:conflict)

        true ->
          case charge |> change(attrs) |> Repo.update() do
            {:ok, updated} -> updated
            {:error, changeset} -> Repo.rollback(changeset)
          end
      end
    end)
  end

  @doc "Metered energy for manual bills, using the larger known reading as in historical cost links."
  def billed_energy(%ChargingProcess{charge_energy_used: used, charge_energy_added: added}) do
    case {used, added} do
      {nil, kwh} -> kwh
      {kwh, nil} -> kwh
      {used, added} -> Decimal.max(used, added)
    end
  end

  @doc "Quote a manual bill without touching the database. Only the final total is stored."
  def quote_bill(charge, %{"cost" => value} = attrs) do
    mode = Map.get(attrs, "mode", "total")

    with {:ok, quantity} <- quantity(charge, mode),
         {:ok, rate} <- read_amount(value, if(mode == "total", do: 2, else: 6)),
         {:ok, fee} <- read_amount(if(mode == "total", do: nil, else: attrs["fee"]), 2) do
      cond do
        is_nil(rate) and mode == "total" ->
          {:ok, nil}

        is_nil(rate) ->
          {:error, :rate_required}

        true ->
          total =
            rate |> Decimal.mult(quantity) |> Decimal.add(fee || 0) |> Decimal.round(2, :half_up)

          if Decimal.compare(Decimal.abs(total), Decimal.new("999999999999.99")) == :gt,
            do: {:error, :overflow},
            else: {:ok, total}
      end
    end
  end

  def quote_bill(_, _), do: {:error, :amount}

  @doc "Save a bill under a lock, rechecking access, billing inputs and concurrent changes."
  def save_bill(user, previous, attrs, allow_unfinished \\ false) do
    Repo.transaction(fn ->
      charge = user |> scoped_query(previous.id) |> lock("FOR UPDATE") |> Repo.one()
      mode = Map.get(attrs, "mode", "total")

      cond do
        is_nil(charge) ->
          Repo.rollback(:forbidden)

        is_nil(charge.end_date) and not (allow_unfinished and Accounts.authorized_admin?(user)) ->
          Repo.rollback(:in_progress)

        charge.car_id != previous.car_id or not same_cost?(charge.cost, previous.cost) or
            quantity(charge, mode) != quantity(previous, mode) ->
          Repo.rollback(:conflict)

        true ->
          case quote_bill(charge, attrs) do
            {:ok, cost} ->
              # No other fields from the client can reach a telemetry changeset.
              charge |> Ecto.Changeset.change(cost: cost) |> Repo.update!()

            {:error, reason} ->
              Repo.rollback(reason)
          end
      end
    end)
  end

  defp quantity(_, "total"), do: {:ok, 1}
  defp quantity(%{duration_min: n}, "per_minute") when is_integer(n) and n > 0, do: {:ok, n}
  defp quantity(_, "per_minute"), do: {:error, :minutes}

  defp quantity(charge, "per_kwh") do
    case billed_energy(charge) do
      %Decimal{sign: 1, coef: n} = energy when is_integer(n) and n > 0 -> {:ok, energy}
      _ -> {:error, :energy}
    end
  end

  defp quantity(_, _), do: {:error, :mode}

  defp read_amount(value, _precision) when value in [nil, ""], do: {:ok, nil}

  defp read_amount(value, precision) do
    with true <- plain_amount?(value),
         {:ok, decimal} <- Decimal.cast(value),
         true <- Decimal.equal?(decimal, Decimal.round(decimal, precision)) do
      {:ok, decimal}
    else
      _ -> {:error, :amount}
    end
  end

  defp plain_amount?(nil), do: true
  defp plain_amount?(""), do: true

  defp plain_amount?(value) when is_binary(value) and byte_size(value) <= 28,
    do: Regex.match?(~r/\A[+-]?(?:[0-9]{1,12}(?:\.[0-9]{0,6})?|\.[0-9]{1,6})\z/, value)

  defp plain_amount?(%Decimal{coef: coefficient, exp: exp})
       when is_integer(coefficient) and
              exp in -12..12,
       do: true

  defp plain_amount?(value) when is_number(value), do: abs(value) < 1_000_000_000_000
  defp plain_amount?(_), do: false

  defp scoped_query(user, id) do
    cars = user |> Accounts.scope_cars() |> select([car], car.id)

    from charge in ChargingProcess,
      where: charge.id == ^id and charge.car_id in subquery(cars)
  end

  defp same_cost?(nil, nil), do: true
  defp same_cost?(nil, _), do: false
  defp same_cost?(_, nil), do: false
  defp same_cost?(left, right), do: Decimal.equal?(left, right)
end
