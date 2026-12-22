defmodule TeslaMate.Repo.Migrations.EncryptApiTokens do
  use Ecto.Migration
  alias TeslaMate.{Repo, Vault}

  defmodule Tokens do
    use Ecto.Schema

    schema "tokens" do
      field(:refresh, :string, redact: true)
      field(:access, :string, redact: true)
      field(:encrypted_refresh, :binary, redact: true)
      field(:encrypted_access, :binary, redact: true)
    end
  end

  def change do
    alter table(:tokens) do
      add :encrypted_refresh, :binary
      add :encrypted_access, :binary
    end

    flush()

    # Migrations may run before the application starts. Use the operator's
    # persistent key and leave the old table untouched on failure.
    with [_ | _] = tokens <- Repo.all(Tokens, log: false) do
      key = System.get_env("ENCRYPTION_KEY")

      unless is_binary(key) and byte_size(key) > 0 do
        raise "Set ENCRYPTION_KEY before migrating existing API tokens"
      end

      Enum.each(tokens, fn tokens ->
        tokens
        |> Ecto.Changeset.change(%{
          encrypted_access: encrypt(tokens.access, key),
          encrypted_refresh: encrypt(tokens.refresh, key)
        })
        |> Repo.update!(log: false)
      end)
    end

    alter table(:tokens) do
      remove :access
      remove :refresh
    end

    rename table(:tokens), :encrypted_access, to: :access
    rename table(:tokens), :encrypted_refresh, to: :refresh
  end

  defp encrypt(nil, _), do: nil

  defp encrypt(value, key) do
    {:ok, encrypted} = Vault.encrypt_for_migration(value, key)
    encrypted
  end
end
