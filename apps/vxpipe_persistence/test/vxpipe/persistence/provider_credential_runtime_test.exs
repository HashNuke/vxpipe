defmodule Vxpipe.Persistence.ProviderCredentialRuntimeTest do
  use ExUnit.Case, async: false

  alias Vxpipe.Persistence.{
    InstallationKey,
    OperatorLoginChallengeStore,
    ProviderCredentialStore,
    Repo
  }

  @variables [
    "VXPIPE_DB_URL",
    "DATABASE_URL",
    "VXPIPE_DB_POOL_SIZE",
    "DB_POOL_SIZE",
    "VXPIPE_ENCRYPTION_KEY",
    "VXPIPE_SETUP_TOKEN",
    "VXPIPE_CREDENTIAL_KEY_ID",
    "VXPIPE_CREDENTIAL_KEYS",
    "VXPIPE_DATABASE_URL",
    "VXPIPE_DATABASE_POOL_SIZE",
    "STORAGE_BUCKET",
    "AWS_REGION",
    "AWS_ENDPOINT_URL",
    "AWS_ENDPOINT_URL_S3",
    "AWS_SESSION_TOKEN",
    "APP_HOST",
    "PORT",
    "SECRET_KEY_BASE"
  ]
  @runtime Path.expand("../../../../../config/runtime.exs", __DIR__)

  setup do
    previous = Map.new(@variables, &{&1, System.get_env(&1)})
    Enum.each(@variables, &System.delete_env/1)
    System.put_env("VXPIPE_DB_URL", "postgres://localhost/credential_runtime_test")
    System.put_env("APP_HOST", "console.example.test")
    System.put_env("SECRET_KEY_BASE", String.duplicate("runtime-test-secret-", 4))

    on_exit(fn ->
      Enum.each(previous, fn
        {name, nil} -> System.delete_env(name)
        {name, value} -> System.put_env(name, value)
      end)
    end)
  end

  test "repositories use a managed reference and never receive the root" do
    key = Base.encode16(:crypto.strong_rand_bytes(32))
    System.put_env("VXPIPE_ENCRYPTION_KEY", key)
    config = Config.Reader.read!(@runtime, env: :prod)
    calls = config |> Keyword.fetch!(:vxpipe_calls) |> Keyword.fetch!(Vxpipe.Calls)
    assert %InstallationKey{} = get_in(config, [:vxpipe_persistence, :installation_key])
    assert get_in(config, [:vxpipe_persistence, :webhook_keyring]) == :managed

    assert {ProviderCredentialStore, context} =
             Keyword.fetch!(calls, :provider_credential_repository)

    assert context == [repo: Repo, keyring: :managed]

    assert {Vxpipe.Persistence.TelephonyServiceStore, ^context} =
             Keyword.fetch!(calls, :telephony_service_repository)

    for name <-
          ~w(data_destination_repository mcp_connection_repository mcp_oauth_attempt_repository mcp_oauth_grant_repository)a do
      assert {_, ^context} = Keyword.fetch!(calls, name)
    end

    assert {OperatorLoginChallengeStore, [repo: Repo]} =
             Keyword.fetch!(calls, :operator_login_challenge_repository)

    settings = Keyword.fetch!(config, :vxpipe_persistence)
    children = Vxpipe.Persistence.Application.key_children(settings)
    assert :binary.match(:erlang.term_to_binary(children), Base.decode16!(key)) == :nomatch
    refute inspect(config) =~ key
    refute inspect(config) =~ inspect(Base.decode16!(key))
  end

  test "malformed and legacy values fail closed with safe diagnostics" do
    System.put_env("VXPIPE_ENCRYPTION_KEY", "sensitive-invalid-input")
    error = assert_raise RuntimeError, fn -> Config.Reader.read!(@runtime, env: :prod) end
    refute Exception.message(error) =~ "sensitive-invalid-input"
    assert Exception.message(error) =~ "VXPIPE_ENCRYPTION_KEY"
    System.put_env("VXPIPE_ENCRYPTION_KEY", Base.encode16(:crypto.strong_rand_bytes(32)))
    System.put_env("VXPIPE_CREDENTIAL_KEY_ID", "old")

    System.put_env(
      "VXPIPE_CREDENTIAL_KEYS",
      JSON.encode!(%{"old" => Base.encode64(:crypto.strong_rand_bytes(32))})
    )

    assert_raise RuntimeError, ~r/VXPIPE_CREDENTIAL/, fn ->
      Config.Reader.read!(@runtime, env: :prod)
    end
  end

  test "a database-backed production startup requires the installation key" do
    config = Config.Reader.read!(@runtime, env: :prod)

    assert_raise ArgumentError, ~r/VXPIPE_ENCRYPTION_KEY/, fn ->
      Vxpipe.Persistence.Application.key_children(Keyword.fetch!(config, :vxpipe_persistence))
    end
  end

  test "secrets cannot be reused across purposes" do
    names = ~w(VXPIPE_ENCRYPTION_KEY SECRET_KEY_BASE VXPIPE_SETUP_TOKEN)

    for one <- names, two <- names, one < two do
      for name <- names, do: System.put_env(name, Base.encode16(:crypto.strong_rand_bytes(32)))
      shared = Base.encode16(:crypto.strong_rand_bytes(32))
      System.put_env(one, shared)
      System.put_env(two, String.downcase(shared))
      assert_raise RuntimeError, ~r/distinct/, fn -> Config.Reader.read!(@runtime, env: :prod) end
    end
  end
end
