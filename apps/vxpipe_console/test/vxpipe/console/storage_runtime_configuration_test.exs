defmodule Vxpipe.Console.StorageRuntimeConfigurationTest do
  use ExUnit.Case, async: false

  alias Vxpipe.Artifacts.CallDetailsWriter
  alias Vxpipe.Console.RecordingConfiguration
  alias Vxpipe.Gateway.CallAdmission

  @runtime Path.expand("../../../../../config/runtime.exs", __DIR__)
  @development Path.expand("../../../../../config/dev.exs", __DIR__)
  @variables ~w(VXPIPE_DB_URL DATABASE_URL VXPIPE_DB_POOL_SIZE DB_POOL_SIZE STORAGE_BUCKET AWS_REGION AWS_ENDPOINT_URL AWS_ENDPOINT_URL_S3 AWS_ENDPOINT AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY
    AWS_SESSION_TOKEN VXPIPE_DATABASE_URL VXPIPE_DATABASE_POOL_SIZE
    VXPIPE_RECORDING_S3_BUCKET VXPIPE_RECORDING_S3_REGION VXPIPE_RECORDING_S3_ENDPOINT
    VXPIPE_CALL_DETAILS_S3_BUCKET VXPIPE_CALL_DETAILS_S3_REGION VXPIPE_CALL_DETAILS_S3_ENDPOINT
    VXPIPE_CREDENTIAL_KEY_ID VXPIPE_CREDENTIAL_KEYS VXPIPE_DEV_MODEL_FIXTURE
    VXPIPE_DEV_SPEECH_PROFILE DEEPGRAM_API_KEY APP_HOST PORT SECRET_KEY_BASE VXPIPE_DEV_TLS VXPIPE_MCP_RESOURCE_URL)
  @settings [
    {:vxpipe_call_engine, Vxpipe.CallEngine.Application},
    {:vxpipe_gateway, Vxpipe.Gateway.Application},
    {:vxpipe_console, :diagnostics}
  ]

  setup do
    environment = Map.new(@variables, &{&1, System.get_env(&1)})

    previous =
      Map.new(@settings, fn {app, key} -> {{app, key}, Application.get_env(app, key)} end)

    Enum.each(@variables, &System.delete_env/1)
    System.put_env("APP_HOST", "127.0.0.1")
    System.put_env("SECRET_KEY_BASE", String.duplicate("runtime-test-secret-", 4))
    development = Config.Reader.read!(@development)

    for {app, key} <- @settings do
      override = development |> Keyword.fetch!(app) |> Keyword.fetch!(key)
      current = Application.get_env(app, key, [])
      merged = Config.Reader.merge([{app, [{key, current}]}], [{app, [{key, override}]}])
      Application.put_env(app, key, merged |> Keyword.fetch!(app) |> Keyword.fetch!(key))
    end

    System.put_env("VXPIPE_DB_URL", "postgres://localhost/storage_runtime_test")

    on_exit(fn ->
      Enum.each(environment, fn
        {key, nil} -> System.delete_env(key)
        {key, value} -> System.put_env(key, value)
      end)

      Enum.each(previous, fn {{app, key}, value} -> Application.put_env(app, key, value) end)
    end)
  end

  test "recording, playback and publication share the configured artifact destination" do
    System.put_env("STORAGE_BUCKET", "shared-artifacts")
    System.put_env("AWS_REGION", "eu-west-2")
    System.put_env("AWS_ENDPOINT_URL", "http://objects.example.test:9000")
    seed_retired_settings()

    for environment <- [:dev, :prod] do
      host = if environment == :dev, do: "127.0.0.1", else: "console.example.test"
      System.put_env("APP_HOST", host)
      configuration = Config.Reader.read!(@runtime, env: environment)
      recording_settings = setting(configuration, :vxpipe_console, :recording)
      assert {:ok, recording} = RecordingConfiguration.build(recording_settings)
      gateway = setting(configuration, :vxpipe_gateway, Vxpipe.Gateway.Application)
      assert {CallAdmission, options} = get_in(gateway, [:http, :call_admission, :backend])
      assert Keyword.fetch!(options, :recording) == recording
      assert setting(configuration, :vxpipe_calls, :recording_capture_available)
      {_writer, writer_options} = Keyword.fetch!(recording, :writer)
      destination = Keyword.fetch!(writer_options, :object_store_options)

      assert Keyword.fetch!(destination, :bucket) == "shared-artifacts"
      request = destination |> Keyword.fetch!(:client_options) |> Keyword.fetch!(:request_options)
      assert Keyword.fetch!(request, :region) == "eu-west-2"
      assert Keyword.fetch!(request, :host) == "objects.example.test"
      assert Keyword.fetch!(request, :port) == 9000
      assert Keyword.fetch!(request, :virtual_host) == false
      assert {:ok, ^destination} = RecordingConfiguration.playback(recording_settings)
      assert publication_destination(configuration) == destination

      recovery = setting(configuration, :vxpipe_persistence, :call_details_publication_recovery)

      assert {CallDetailsWriter, [document_store_options: ^destination]} =
               Keyword.fetch!(recovery, :publication_artifact_writer)
    end
  end

  test "an explicit admission denial disables new capture without hiding archived audio" do
    System.put_env("APP_HOST", "console.example.test")
    System.put_env("STORAGE_BUCKET", "shared-artifacts")
    gateway = Application.fetch_env!(:vxpipe_gateway, Vxpipe.Gateway.Application)
    backend = {CallAdmission, recording: [enabled: false]}
    gateway = put_in(gateway, [:http, :call_admission, :backend], backend)
    Application.put_env(:vxpipe_gateway, Vxpipe.Gateway.Application, gateway)

    configuration = Config.Reader.read!(@runtime, env: :prod)
    assert setting(configuration, :vxpipe_calls, :recording_available) == true
    assert setting(configuration, :vxpipe_calls, :recording_capture_available) == false
    settings = setting(configuration, :vxpipe_console, :recording)
    assert {:ok, playback} = RecordingConfiguration.playback(settings)
    assert Keyword.fetch!(playback, :bucket) == "shared-artifacts"
  end

  test "runtime storage preserves explicit recording options and standalone custom backends" do
    System.put_env("APP_HOST", "console.example.test")
    System.put_env("STORAGE_BUCKET", "shared-artifacts")
    gateway = Application.fetch_env!(:vxpipe_gateway, Vxpipe.Gateway.Application)

    configured_backend = fn backend ->
      override = put_in(gateway, [:http, :call_admission, :backend], backend)
      Application.put_env(:vxpipe_gateway, Vxpipe.Gateway.Application, override)
      runtime = Config.Reader.read!(@runtime, env: :prod)
      configured = setting(runtime, :vxpipe_gateway, Vxpipe.Gateway.Application)
      get_in(configured, [:http, :call_admission, :backend])
    end

    custom = {CustomAdmission, mode: :own}
    assert configured_backend.(custom) == custom

    assert {CallAdmission, options} =
             configured_backend.({CallAdmission, recording: [enabled: false]})

    assert Keyword.fetch!(options, :recording) == [enabled: false]
    assert get_in(options, [:archive, :enabled])
  end

  test "the S3 endpoint overrides the global endpoint for publication and recording playback" do
    System.put_env("STORAGE_BUCKET", "shared-artifacts")
    System.put_env("AWS_REGION", "auto")
    System.put_env("AWS_ENDPOINT_URL", "https://global.example.test")
    System.put_env("AWS_ENDPOINT_URL_S3", "https://account.r2.cloudflarestorage.com")

    for environment <- [:dev, :prod] do
      host = if environment == :dev, do: "127.0.0.1", else: "console.example.test"
      System.put_env("APP_HOST", host)
      configuration = Config.Reader.read!(@runtime, env: environment)
      destination = publication_destination(configuration)
      request = destination |> Keyword.fetch!(:client_options) |> Keyword.fetch!(:request_options)
      assert Keyword.fetch!(request, :host) == "account.r2.cloudflarestorage.com"
      assert Keyword.fetch!(request, :region) == "auto"
      assert Keyword.fetch!(request, :scheme) == "https://"
      assert Keyword.fetch!(request, :virtual_host) == false

      assert {:ok, ^destination} =
               configuration
               |> setting(:vxpipe_console, :recording)
               |> RecordingConfiguration.playback()
    end
  end

  test "an absent or blank S3 endpoint falls back to the global endpoint" do
    System.put_env("APP_HOST", "console.example.test")
    System.put_env("STORAGE_BUCKET", "shared-artifacts")
    System.put_env("AWS_ENDPOINT_URL", "https://global.example.test")

    for value <- [nil, "", "   "] do
      if value,
        do: System.put_env("AWS_ENDPOINT_URL_S3", value),
        else: System.delete_env("AWS_ENDPOINT_URL_S3")

      destination = @runtime |> Config.Reader.read!(env: :prod) |> publication_destination()
      request = destination |> Keyword.fetch!(:client_options) |> Keyword.fetch!(:request_options)
      assert Keyword.fetch!(request, :host) == "global.example.test"
    end
  end

  test "an invalid selected S3 endpoint fails without falling back to the global endpoint" do
    System.put_env("APP_HOST", "console.example.test")
    System.put_env("STORAGE_BUCKET", "shared-artifacts")
    System.put_env("AWS_ENDPOINT_URL", "https://global.example.test")
    System.put_env("AWS_ENDPOINT_URL_S3", "https://private-user:private-password@invalid.test")

    error = assert_raise RuntimeError, fn -> Config.Reader.read!(@runtime, env: :prod) end
    assert Exception.message(error) =~ "AWS_ENDPOINT_URL_S3"
    refute Exception.message(error) =~ "private-password"
    refute Exception.message(error) =~ "private-user"
  end

  test "a shared bucket enables publication and recording together" do
    System.put_env("STORAGE_BUCKET", "shared-artifacts")

    for environment <- [:dev, :prod] do
      host = if environment == :dev, do: "127.0.0.1", else: "console.example.test"
      System.put_env("APP_HOST", host)
      configuration = Config.Reader.read!(@runtime, env: environment)

      assert {:ok, recording} =
               configuration
               |> setting(:vxpipe_console, :recording)
               |> RecordingConfiguration.build()

      assert Keyword.fetch!(recording, :enabled)

      assert Keyword.fetch!(publication_destination(configuration), :bucket) == "shared-artifacts"
    end
  end

  test "absent or blank buckets ignore retired-only settings and disable recording" do
    seed_retired_settings()

    for value <- [nil, "", "   "] do
      if value,
        do: System.put_env("STORAGE_BUCKET", value),
        else: System.delete_env("STORAGE_BUCKET")

      for environment <- [:dev, :prod] do
        host = if environment == :dev, do: "127.0.0.1", else: "console.example.test"
        System.put_env("APP_HOST", host)
        configuration = Config.Reader.read!(@runtime, env: environment)
        calls = setting(configuration, :vxpipe_calls, Vxpipe.Calls)
        refute Keyword.has_key?(calls, :call_details_publication)

        assert {:ok, [enabled: false]} =
                 configuration
                 |> setting(:vxpipe_console, :recording)
                 |> RecordingConfiguration.build()
      end
    end
  end

  test "an invalid shared endpoint fails safely instead of using a retired destination" do
    System.put_env("APP_HOST", "console.example.test")
    System.put_env("STORAGE_BUCKET", "shared-artifacts")

    System.put_env(
      "AWS_ENDPOINT_URL",
      "http://private-user:private-password@objects.example.test"
    )

    seed_retired_settings()
    error = assert_raise RuntimeError, fn -> Config.Reader.read!(@runtime, env: :prod) end
    assert Exception.message(error) =~ "AWS_ENDPOINT_URL"
    refute Exception.message(error) =~ "private-password"
    refute Exception.message(error) =~ "private-user"
  end

  test "runtime wires optional temporary credentials without storing their values in configuration" do
    System.put_env("APP_HOST", "console.example.test")
    System.put_env("AWS_SESSION_TOKEN", "runtime-session-marker")
    configuration = Config.Reader.read!(@runtime, env: :prod)
    s3 = setting(configuration, :ex_aws, :s3)
    assert Keyword.fetch!(s3, :security_token) == {:system, "AWS_SESSION_TOKEN"}
    refute inspect(configuration) =~ "runtime-session-marker"

    System.delete_env("AWS_SESSION_TOKEN")
    configuration = Config.Reader.read!(@runtime, env: :prod)
    refute Keyword.has_key?(configuration, :ex_aws)
  end

  defp seed_retired_settings do
    System.put_env("AWS_ENDPOINT", "http://retired.example.test:9999")

    for prefix <- ["VXPIPE_RECORDING_S3", "VXPIPE_CALL_DETAILS_S3"] do
      System.put_env(prefix <> "_BUCKET", "retired-" <> String.downcase(prefix))
      System.put_env(prefix <> "_REGION", "ap-south-1")
      System.put_env(prefix <> "_ENDPOINT", "http://retired.example.test:9999")
    end
  end

  defp publication_destination(configuration) do
    publication =
      configuration
      |> setting(:vxpipe_calls, Vxpipe.Calls)
      |> Keyword.fetch!(:call_details_publication)

    assert {CallDetailsWriter, options} =
             Keyword.fetch!(publication, :publication_artifact_writer)

    Keyword.fetch!(options, :document_store_options)
  end

  defp setting(configuration, app, key),
    do: configuration |> Keyword.fetch!(app) |> Keyword.fetch!(key)
end
