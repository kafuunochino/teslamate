defmodule TeslaMate.VaultTest do
  use ExUnit.Case, async: false

  alias TeslaMate.Vault

  import Mock
  import ExUnit.CaptureLog

  defp key_equals?(key) do
    {:ok, stored} = Vault.encrypt_for_migration("example", key)
    Vault.decrypt(stored) == {:ok, "example"}
  end

  setup context do
    keys = context[:encryption_key] || %{}

    config = Application.get_env(:teslamate, TeslaMate.Vault)
    Application.put_env(:teslamate, TeslaMate.Vault, Keyword.put(config, :key, keys[:config]))
    on_exit(fn -> Application.put_env(:teslamate, TeslaMate.Vault, config) end)

    if encryption_key = keys[:tmp_dir] || keys[:import_dir] do
      tmp_dir = context[:tmp_dir] || raise "Add a :tmp_dir tag!"
      tmp_path = Path.join(tmp_dir, "tm_encryption.key")
      File.write!(tmp_path, encryption_key)
    end

    :ok
  end

  @tag encryption_key: %{config: "key_from_config"}
  test "reads the encryption key from the application config" do
    start_supervised!(Vault)

    assert key_equals?("key_from_config")
  end

  @tag encryption_key: %{tmp_dir: "key_from_tmp_dir"},
       tmp_dir: "0"
  test "falls back to reading the encryption key from the tmp dir", %{tmp_dir: tmp_dir} do
    with_mock System, [:passthrough], tmp_dir: fn -> tmp_dir end do
      log = capture_log(fn -> start_supervised!(Vault) end)
      refute log =~ "key_from_tmp_dir"

      assert key_equals?("key_from_tmp_dir")
      assert called(System.tmp_dir())
    end
  end

  @tag encryption_key: %{import_dir: "key_from_import_dir"},
       tmp_dir: "0"
  test "falls back to reading the encryption key from the import dir", %{tmp_dir: tmp_dir} do
    with_mock System, [:passthrough],
      tmp_dir: fn -> nil end,
      get_env: fn
        "IMPORT_DIR", "import" -> tmp_dir
        key, default -> :meck.passthrough([key, default])
      end do
      log = capture_log(fn -> start_supervised!(Vault) end)
      refute log =~ "key_from_import_dir"
      assert key_equals?("key_from_import_dir")
      assert called(System.get_env("IMPORT_DIR", "import"))
    end
  end

  @tag :capture_log
  test "generates a random key if no key could be restored" do
    start_supervised!(Vault)

    assert {:ok, ciphertext} = Vault.encrypt("plaintext")
    assert {:ok, "plaintext"} = Vault.decrypt(ciphertext)

    # Restart GenServer
    stop_supervised!(Vault)
    start_supervised!(Vault)

    # decrypting the ciphertext won't work with the new key
    assert :error = Vault.decrypt(ciphertext)
  end

  describe "encryption_key_provided?/0" do
    @tag encryption_key: %{config: "key"}
    test "returns true if the encryption key was provided via the application config" do
      start_supervised!(Vault)

      assert Vault.encryption_key_provided?()
    end

    @tag :capture_log
    @tag encryption_key: %{config: nil}
    test "returns false if the encryption key was not provided" do
      start_supervised!(Vault)

      refute Vault.encryption_key_provided?()
    end
  end

  @tag encryption_key: %{config: "test-vault-only"}
  test "reads the 5.0.5 fixture and protects new binary values without exposing keys" do
    start_supervised!(Vault)

    old =
      Base.decode64!(
        "AQpBRVMuR0NNLlYxFw2TtYDBiXcd277BENqjn/QtB1uKQkVESQM0UPIyJfYnGsvRFs1MFcAWbQ=="
      )

    assert {:ok, "old-data-测试"} = Vault.Encrypted.Binary.load(old)

    for raw <- ["", "test", <<255, 0, 254>>, :crypto.strong_rand_bytes(32)] do
      assert {:ok, <<1, 10, "AES.GCM.V1", _::binary-12, _::binary-16, _::binary>> = first} =
               Vault.Encrypted.Binary.dump(raw)

      assert {:ok, second} = Vault.encrypt(raw)
      refute first == second
      assert {:ok, ^raw} = Vault.Encrypted.Binary.load(first)
    end

    assert {:ok, nil} = Vault.Encrypted.Binary.load(nil)
    assert {:ok, nil} = Vault.Encrypted.Binary.dump(nil)
    assert :error = Vault.Encrypted.Binary.dump(123)
    assert :error = Vault.Encrypted.Binary.cast(%{})

    assert :binary.match(
             :erlang.term_to_binary(:sys.get_status(Vault)),
             :crypto.hash(:sha256, "test-vault-only")
           ) == :nomatch
  end

  @tag encryption_key: %{config: "test-vault-only"}
  test "rejects unknown, incomplete and unauthenticated records" do
    start_supervised!(Vault)
    {:ok, valid} = Vault.encrypt("confidential")
    {:ok, wrong_key} = Vault.encrypt_for_migration("private", "another key")

    for bad <- ["", "confidential", wrong_key, binary_part(valid, 0, 36), valid <> <<1>>] do
      assert :error = Vault.decrypt(bad)

      assert_raise RuntimeError, ~r/Could not authenticate/, fn ->
        Vault.Encrypted.Binary.load(bad)
      end
    end
  end

  @tag :tmp_dir
  test "production refuses a missing key or a symlink in the recovery directory", %{tmp_dir: dir} do
    Application.put_env(:teslamate, Vault, require_key: true)
    File.write!(Path.join(dir, "untrusted"), "arbitrary-value")
    File.ln_s!("untrusted", Path.join(dir, "tm_encryption.key"))

    with_mock System, [:passthrough],
      tmp_dir: fn -> dir end,
      get_env: fn "IMPORT_DIR", "import" -> dir end do
      assert {:stop, "ENCRYPTION_KEY" <> _} = Vault.init([])
    end
  end
end
