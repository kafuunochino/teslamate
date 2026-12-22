defmodule TeslaMate.Vault do
  @moduledoc """
  Authenticated credential storage using OTP. Keep the existing AES.GCM.V1
  envelope so upgrades and rollbacks can both read the same database.
  """
  use GenServer
  require Logger

  @header <<1, 10, "AES.GCM.V1">>
  @aad "AES256GCM"

  defmodule Encrypted.Binary do
    use Ecto.Type

    def type, do: :binary
    def cast(value), do: Ecto.Type.cast(:binary, value)

    def dump(nil), do: {:ok, nil}
    def dump(value), do: TeslaMate.Vault.encrypt(value)

    def load(nil), do: {:ok, nil}

    def load(value) do
      case TeslaMate.Vault.decrypt(value) do
        {:ok, _} = result -> result
        :error -> raise "Could not authenticate stored credentials. Check ENCRYPTION_KEY."
      end
    end
  end

  def start_link(_opts \\ []), do: GenServer.start_link(__MODULE__, [], name: __MODULE__)

  def encrypt(value) when is_binary(value), do: request({:encrypt, value})
  def encrypt(_), do: :error
  def decrypt(value) when is_binary(value), do: request({:decrypt, value})
  def decrypt(_), do: :error

  # A failed GenServer.call ordinarily includes the request in the exit reason.
  defp request(message) do
    GenServer.call(__MODULE__, message)
  catch
    :exit, _ -> raise "Credential storage is unavailable"
  end

  @doc false
  def encrypt_for_migration(value, secret)
      when is_binary(value) and is_binary(secret) and byte_size(secret) > 0 do
    seal(value, :crypto.hash(:sha256, secret))
  end

  def encryption_key_provided?, do: configured_key() != nil

  @impl true
  def init(_) do
    case configured_key() || legacy_key(System.tmp_dir()) ||
           legacy_key(System.get_env("IMPORT_DIR", "import")) do
      nil ->
        if Application.fetch_env!(:teslamate, __MODULE__)[:require_key] do
          {:stop, "ENCRYPTION_KEY is required to protect stored credentials"}
        else
          Logger.warning("ENCRYPTION_KEY missing. Using a temporary development key.")
          {:ok, :crypto.strong_rand_bytes(32)}
        end

      secret ->
        {:ok, :crypto.hash(:sha256, secret)}
    end
  end

  @impl true
  def format_status(status) do
    redacted = %{state: "[REDACTED]", message: "[REDACTED]", log: [], reason: :redacted}
    Map.merge(status, Map.take(redacted, Map.keys(status)))
  end

  @impl true
  def handle_call({:encrypt, value}, _, key), do: {:reply, seal(value, key), key}
  def handle_call({:decrypt, value}, _, key), do: {:reply, open(value, key), key}

  defp seal(value, key) do
    iv = :crypto.strong_rand_bytes(12)
    {ciphertext, tag} = :crypto.crypto_one_time_aead(:aes_256_gcm, key, iv, value, @aad, 16, true)
    {:ok, @header <> iv <> tag <> ciphertext}
  end

  defp open(@header <> <<iv::binary-12, tag::binary-16, ciphertext::binary>>, key) do
    case :crypto.crypto_one_time_aead(:aes_256_gcm, key, iv, ciphertext, @aad, tag, false) do
      plaintext when is_binary(plaintext) -> {:ok, plaintext}
      :error -> :error
    end
  end

  defp open(_, _), do: :error

  defp configured_key do
    case Application.fetch_env!(:teslamate, __MODULE__)[:key] do
      secret when is_binary(secret) and byte_size(secret) > 0 -> secret
      _ -> nil
    end
  end

  # Some old installations used a generated file. Never use a symlink or a
  # file owned by another user in a shared temporary directory.
  defp legacy_key(dir) when is_binary(dir) and dir != "" do
    path = Path.join(dir, "tm_encryption.key")

    with {:ok, %{uid: uid}} <- File.stat("/proc/self"),
         {:ok, %{type: :regular, uid: ^uid, size: size, mode: mode}} when size in 1..4096 <-
           File.lstat(path),
         0 <- Bitwise.band(mode, 0o022),
         {:ok, key} when byte_size(key) == size <- File.read(path) do
      Logger.warning("Using a legacy key file. Set ENCRYPTION_KEY to the existing key.")
      key
    else
      _ -> nil
    end
  end

  defp legacy_key(_), do: nil
end
