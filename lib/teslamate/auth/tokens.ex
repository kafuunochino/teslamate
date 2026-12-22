defmodule TeslaMate.Auth.Tokens do
  use Ecto.Schema

  import Ecto.Changeset

  alias TeslaMate.Vault.Encrypted

  @schema_prefix :private

  # Only the legacy API can recover via a fresh sign-in after a key change.
  # Preserve its error sentinel without treating a failed decryption as nil.
  defmodule LegacyToken do
    use Ecto.Type
    defdelegate type(), to: Encrypted.Binary
    defdelegate cast(value), to: Encrypted.Binary
    defdelegate dump(value), to: Encrypted.Binary
    def load(nil), do: {:ok, nil}

    def load(value) do
      case TeslaMate.Vault.decrypt(value) do
        {:ok, _} = result -> result
        :error -> {:ok, :error}
      end
    end
  end

  schema "tokens" do
    field :refresh, LegacyToken, redact: true
    field :access, LegacyToken, redact: true

    timestamps()
  end

  @doc false
  def changeset(tokens, attrs) do
    tokens
    |> cast(attrs, [:access, :refresh])
    |> validate_required([:access, :refresh])
  end
end
