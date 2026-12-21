defmodule TeslaMate.Repo do
  use Ecto.Repo,
    otp_app: :teslamate,
    adapter: Ecto.Adapters.Postgres

  # Ecto's :id can be backed by smallint (cars), integer (history) or
  # bigint (accounts). Reject invalid URL/form values before Postgrex tries
  # to encode an out-of-range parameter, even for an otherwise scoped query.
  @spec parse_id(term(), :smallint | :integer | :bigint) :: pos_integer() | -1
  def parse_id(value, type \\ :bigint)

  def parse_id(value, type) when is_binary(value) and byte_size(value) <= 19 do
    case Integer.parse(value) do
      {id, ""} -> parse_id(id, type)
      _ -> -1
    end
  end

  def parse_id(id, :smallint) when id in 1..32_767, do: id
  def parse_id(id, :integer) when id in 1..2_147_483_647, do: id
  def parse_id(id, :bigint) when id in 1..9_223_372_036_854_775_807, do: id
  def parse_id(_, _), do: -1
end
