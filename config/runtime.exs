import Config

nonempty_env = fn name ->
  case System.get_env(name) do
    nil -> nil
    value -> if String.trim(value) == "", do: nil, else: value
  end
end

# Enable the extended plan only once every reader understands both shapes.
config :vxpipe_calls,
       :write_telephony_connection_types,
       config_env() == :test or nonempty_env.("VXPIPE_WRITE_TELEPHONY_CONNECTION_TYPES") == "true"

if rate = nonempty_env.("VXPIPE_ROOM_SAMPLE_RATE") do
  sample_rate =
    case rate do
      "16000" -> 16_000
      "48000" -> 48_000
      _ -> raise "invalid VXPIPE_ROOM_SAMPLE_RATE: expected 16000 or 48000"
    end

  config :vxpipe_call_engine, Vxpipe.CallEngine.Application,
    room_mixer: [sample_rate: sample_rate, frame_samples: div(sample_rate, 50)]
end

guardrail_timeout = fn name, default ->
  case Integer.parse(nonempty_env.(name) || Integer.to_string(default)) do
    {ms, ""} when ms in 1..4_294_967_295 -> ms
    _ -> raise "invalid #{name}: expected a positive millisecond timer value"
  end
end

config :vxpipe_call_engine, :guardrail_deadlines,
  evaluation_ms: guardrail_timeout.("VXPIPE_GUARDRAIL_EVALUATION_TIMEOUT_MS", 2_000),
  response_ms: guardrail_timeout.("VXPIPE_GUARDRAIL_RESPONSE_TIMEOUT_MS", 30_000)

oauth_access_token_ttl_seconds =
  case Integer.parse(nonempty_env.("VXPIPE_MCP_ACCESS_TOKEN_TTL_SECONDS") || "3600") do
    {seconds, ""} when seconds in 1..86_400 ->
      seconds

    _invalid ->
      raise "invalid VXPIPE_MCP_ACCESS_TOKEN_TTL_SECONDS: expected an integer from 1 to 86400"
  end

config :vxpipe_persistence, :oauth_access_token_ttl_seconds, oauth_access_token_ttl_seconds

directory_origin =
  nonempty_env.("VXPIPE_INTEGRATIONS_DIRECTORY_ORIGIN") ||
    "https://integrations-api-production-2803.up.railway.app"

with {:ok, uri} <- URI.new(directory_origin),
     %URI{scheme: "https", host: host, userinfo: nil, query: nil, fragment: nil} <- uri,
     true <- is_binary(host) and host != "",
     true <- uri.path in [nil, "", "/"],
     true <- is_integer(uri.port) and uri.port in 1..65_535 do
  config :vxpipe_console, :integrations_directory_origin, URI.to_string(%{uri | path: nil})
else
  _invalid ->
    raise "invalid VXPIPE_INTEGRATIONS_DIRECTORY_ORIGIN: expected an HTTPS origin"
end

# Kept private to provider startup; saved services and flows contain no origin.
# Missing hosted configuration is reported only when the Morse API is selected.
config :vxpipe_providers, :morse_code_api,
  base_url:
    System.get_env("MORSE_CODE_API_BASE_URL") ||
      if(config_env() == :dev, do: "http://127.0.0.1:8787", else: nil),
  allow_http?: config_env() in [:dev, :test]

worktree =
  if config_env() in [:dev, :test] do
    {metadata, _bindings} = Code.eval_file(Path.join(__DIR__, "worktree.exs"))
    metadata
  end

local_database_connection = fn ->
  port = String.to_integer(nonempty_env.("PGPORT") || "5432")

  local_socket_dir =
    Enum.find(["/var/run/postgresql", "/tmp"], &File.exists?(Path.join(&1, ".s.PGSQL.#{port}")))

  connection =
    case nonempty_env.("PGHOST") do
      nil when is_binary(local_socket_dir) -> [socket_dir: local_socket_dir]
      nil -> [hostname: "localhost"]
      "/" <> _path = socket_dir -> [socket_dir: socket_dir]
      hostname -> [hostname: hostname]
    end

  connection ++
    [
      username: nonempty_env.("PGUSER") || System.fetch_env!("USER"),
      port: port,
      password: nonempty_env.("PGPASSWORD")
    ]
end

if config_env() == :test do
  test_repo =
    case nonempty_env.("VXPIPE_TEST_DATABASE_URL") do
      nil ->
        database =
          nonempty_env.("VXPIPE_TEST_DATABASE") ||
            if(worktree, do: worktree["databases"]["test"], else: "vxpipe_test")

        local_database_connection.() ++ [database: database]

      url ->
        [url: url]
    end

  config :vxpipe_persistence, Vxpipe.Persistence.Repo, test_repo
end

installation_key =
  if config_env() != :test do
    if System.get_env("VXPIPE_CREDENTIAL_KEY_ID") || System.get_env("VXPIPE_CREDENTIAL_KEYS") do
      raise "obsolete VXPIPE_CREDENTIAL_KEY_ID / VXPIPE_CREDENTIAL_KEYS settings"
    end

    secrets =
      ~w(VXPIPE_ENCRYPTION_KEY SECRET_KEY_BASE VXPIPE_SETUP_TOKEN)
      |> Enum.map(&System.get_env/1)
      |> Enum.reject(&is_nil/1)
      |> Enum.map(fn value ->
        case Base.decode16(value, case: :mixed) do
          {:ok, bytes} -> {:hex, bytes}
          :error -> {:raw, value}
        end
      end)

    if Enum.uniq(secrets) != secrets, do: raise("installation secrets must be distinct")

    case System.get_env("VXPIPE_ENCRYPTION_KEY") do
      nil ->
        nil

      input ->
        case Vxpipe.Persistence.InstallationKey.parse(input) do
          {:ok, key} -> key
          {:error, _} -> raise "invalid VXPIPE_ENCRYPTION_KEY"
        end
    end
  end

config :vxpipe_persistence, :installation_key, installation_key
config :vxpipe_persistence, :require_installation_key, config_env() != :test

credential_keyring = if installation_key, do: :managed

webhook_keyring =
  if config_env() == :test and Code.ensure_loaded?(Vxpipe.Persistence.CredentialKeyring) do
    {:ok, ring} =
      Vxpipe.Persistence.CredentialKeyring.new("test", %{"test" => :crypto.strong_rand_bytes(32)})

    ring
  else
    credential_keyring
  end

config :vxpipe_persistence, :webhook_keyring, webhook_keyring

{database_url, database_pool_size} =
  if config_env() == :test do
    {nil, nil}
  else
    pool_input = nonempty_env.("VXPIPE_DB_POOL_SIZE") || nonempty_env.("DB_POOL_SIZE") || "10"

    pool_size =
      case Integer.parse(pool_input) do
        {size, ""} when size > 0 -> size
        _invalid -> raise "invalid VXPIPE_DB_POOL_SIZE / DB_POOL_SIZE configuration"
      end

    url =
      nonempty_env.("VXPIPE_DB_URL") || nonempty_env.("DATABASE_URL") ||
        if(config_env() == :dev and is_nil(worktree), do: "postgres://localhost/vxpipe_dev")

    url =
      if url do
        try do
          {:ok, %URI{scheme: scheme, host: host, fragment: nil} = uri} = URI.new(url)
          true = scheme in ["postgres", "postgresql"] and is_binary(host) and host != ""

          # Ecto merges URL options last. The independent pool setting owns pool_size.
          query =
            (uri.query || "")
            |> URI.query_decoder()
            |> Enum.reject(fn {key, _value} -> key == "pool_size" end)
            |> URI.encode_query()

          normalized = URI.to_string(%{uri | query: if(query == "", do: nil, else: query)})
          _validated = Ecto.Repo.Supervisor.parse_url(normalized)
          normalized
        rescue
          _invalid -> raise "invalid VXPIPE_DB_URL / DATABASE_URL configuration"
        end
      end

    {url, pool_size}
  end

database_enabled? = not is_nil(database_url) or (config_env() == :dev and not is_nil(worktree))

# Shared destination for call-details JSON and recordings. A configured
# destination also supplies the default writer for new calls.
storage_bucket = nonempty_env.("STORAGE_BUCKET")

virtual_host =
  case System.get_env("VXPIPE_S3_URL_STYLE") do
    value when value in [nil, "path"] -> false
    "virtual" -> true
    _ -> raise "invalid VXPIPE_S3_URL_STYLE configuration"
  end

artifact_storage = [
  virtual_host: virtual_host,
  bucket: storage_bucket,
  region: nonempty_env.("AWS_REGION"),
  endpoint: nonempty_env.("AWS_ENDPOINT_URL_S3") || nonempty_env.("AWS_ENDPOINT_URL")
]

if nonempty_env.("AWS_SESSION_TOKEN") do
  config :ex_aws, :s3, security_token: {:system, "AWS_SESSION_TOKEN"}
end

if database_enabled? do
  config :vxpipe_persistence, :enabled, true

  config :vxpipe_call_engine, Vxpipe.CallEngine.Application,
    diagnostics_settings_loader: &Vxpipe.Persistence.DiagnosticsSettingsStore.snapshot/0

  config :vxpipe_calls, Vxpipe.Calls.Application,
    diagnostics: [
      repository: {Vxpipe.Persistence.LatencyStore, Vxpipe.Persistence.Repo},
      source_options: [
        name: Vxpipe.CallEngine.Diagnostics.SourceSupervisor,
        inference: Vxpipe.CallEngine.Diagnostics.InferenceSupervisor,
        tasks: Vxpipe.CallEngine.Diagnostics.InferenceTaskSupervisor,
        runtime: Vxpipe.CallEngine.Diagnostics.InferenceRuntime,
        port: Vxpipe.CallEngine.Diagnostics.SourcePort
      ]
    ]

  config :vxpipe_identity,
    oauth_store: Vxpipe.Persistence.OAuth.Store,
    oauth_browser_store: Vxpipe.Persistence.OAuth.Browser

  setup_token_digest =
    case System.get_env("VXPIPE_SETUP_TOKEN") do
      nil ->
        if config_env() == :prod, do: :missing

      token ->
        unless byte_size(token) >= 32 and String.trim(token) == token,
          do: raise("invalid VXPIPE_SETUP_TOKEN configuration")

        :crypto.hash(:sha256, token)
    end

  config :vxpipe_identity, :dependencies, %{
    setup_token_digest: setup_token_digest,
    users: Vxpipe.Persistence.IdentityUserStore,
    roles: Vxpipe.Persistence.IdentityRoleStore,
    sessions: Vxpipe.Persistence.IdentitySessionStore,
    installations: Vxpipe.Persistence.IdentityInstallationStore,
    diagnostics_settings: Vxpipe.Persistence.DiagnosticsSettingsStore,
    installation_url_cache: Vxpipe.Identity.InstallationURLCache,
    attempts: Vxpipe.Persistence.IdentityAttemptStore,
    audit: Vxpipe.Persistence.IdentityAuditStore,
    hasher: Vxpipe.Identity.Argon2Hasher
  }

  development_repo =
    if database_url do
      defaults =
        if worktree,
          do: [
            username: nonempty_env.("PGUSER") || System.fetch_env!("USER"),
            password: nonempty_env.("PGPASSWORD")
          ],
          else: []

      defaults ++ [url: database_url, pool_size: database_pool_size]
    else
      local_database_connection.() ++
        [
          url: nil,
          database: worktree["databases"]["dev"],
          pool_size: database_pool_size
        ]
    end

  config :vxpipe_call_engine,
         :language_catalog_scheduler,
         Vxpipe.Persistence.LanguageCatalogWorker

  config :vxpipe_calls,
         :voice_catalog_scheduler,
         Vxpipe.Persistence.VoiceCatalogWorker

  config :vxpipe_agent_runtime,
         :provider_catalog_repository,
         {Vxpipe.Persistence.ProviderCatalogStore, Vxpipe.Persistence.Repo}

  config :vxpipe_persistence, Vxpipe.Persistence.Repo, development_repo

  config :vxpipe_call_engine, Vxpipe.CallEngine.Application,
    data_request_source: {Vxpipe.Calls.DataDestinations, []},
    credential_source: {Vxpipe.Calls.ProviderCredentialSource, :configured}

  # Publishing a stored call uses the archived media even if the current
  # admission backend has disabled capture for new calls.
  publication_recording = if storage_bucket, do: :configured, else: :unconfigured

  config :vxpipe_calls, Vxpipe.Calls,
    admin_repository: {Vxpipe.Persistence.AdminStore, Vxpipe.Persistence.Repo},
    archive_repository: {Vxpipe.Persistence.ArchiveStore, Vxpipe.Persistence.Repo},
    demo_tenant_repository: {Vxpipe.Persistence.DemoTenantStore, Vxpipe.Persistence.Repo},
    artifact_repository: {Vxpipe.Persistence.ArtifactStore, Vxpipe.Persistence.Repo},
    usage_repository: {Vxpipe.Persistence.UsageStore, Vxpipe.Persistence.Repo},
    latency_repository: {Vxpipe.Persistence.LatencyStore, Vxpipe.Persistence.Repo},
    access_key_repository: {Vxpipe.Persistence.AccessKeyStore, Vxpipe.Persistence.Repo},
    credential_repository: {Vxpipe.Persistence.CredentialStore, Vxpipe.Persistence.Repo},
    data_destination_repository:
      {Vxpipe.Persistence.DataDestinationStore,
       [repo: Vxpipe.Persistence.Repo, keyring: credential_keyring]},
    data_request_repository: {Vxpipe.Persistence.DataRequestStore, Vxpipe.Persistence.Repo},
    variable_grant_repository: {Vxpipe.Persistence.VariableGrants, Vxpipe.Persistence.Repo},
    operator_api_key_repository:
      {Vxpipe.Persistence.OperatorApiKeyStore, Vxpipe.Persistence.Repo},
    operator_login_challenge_repository:
      {Vxpipe.Persistence.OperatorLoginChallengeStore, [repo: Vxpipe.Persistence.Repo]},
    provider_credential_repository:
      {Vxpipe.Persistence.ProviderCredentialStore,
       [repo: Vxpipe.Persistence.Repo, keyring: credential_keyring]},
    provider_credential_validator: {Vxpipe.Console.ProviderCredentialValidator, []},
    mcp_connection_repository:
      {Vxpipe.Persistence.MCP.ConnectionStore,
       [repo: Vxpipe.Persistence.Repo, keyring: credential_keyring]},
    mcp_catalog_refresh_repository:
      {Vxpipe.Persistence.MCP.CatalogRefreshStore,
       [repo: Vxpipe.Persistence.Repo, oban: Vxpipe.Persistence.Jobs]},
    mcp_oauth_attempt_repository:
      {Vxpipe.Persistence.MCP.OAuthAttemptStore,
       [repo: Vxpipe.Persistence.Repo, keyring: credential_keyring]},
    mcp_oauth_grant_repository:
      {Vxpipe.Persistence.MCP.OAuthGrantStore,
       [repo: Vxpipe.Persistence.Repo, keyring: credential_keyring]},
    mcp_oauth_refresh: {Vxpipe.Calls.MCPOAuthProtocol, []},
    mcp_oauth_completion: {Vxpipe.Console.MCPOAuthCompletion, []},
    mcp_oauth_preparation: {Vxpipe.Console.MCPOAuthPreparation, []},
    mcp_preflight: {Vxpipe.Console.MCPPreflight, []},
    mcp_connection_probe: {Vxpipe.Console.MCPConnectionProbe, []},
    telephony_service_repository:
      {Vxpipe.Persistence.TelephonyServiceStore,
       [repo: Vxpipe.Persistence.Repo, keyring: credential_keyring]},
    flow_repository: {Vxpipe.Persistence.FlowStore, Vxpipe.Persistence.Repo},
    call_repository: {Vxpipe.Persistence.CallStore, Vxpipe.Persistence.Repo},
    call_details_inspection_repository:
      {Vxpipe.Persistence.CallDetailsInspectionStore, Vxpipe.Persistence.Repo},
    inspection_repository: {Vxpipe.Persistence.InspectionStore, Vxpipe.Persistence.Repo},
    publication_source:
      {Vxpipe.Persistence.CallDetailsSource,
       [repo: Vxpipe.Persistence.Repo, recording: publication_recording]},
    publication_repository:
      {Vxpipe.Persistence.CallDetailsPublicationStore, Vxpipe.Persistence.Repo}
end

if database_enabled? && storage_bucket do
  document_store_options =
    case Vxpipe.Artifacts.S3DocumentConfiguration.build(artifact_storage) do
      {:ok, options} ->
        options

      {:error, _reason} ->
        raise "invalid STORAGE_BUCKET / AWS_REGION / AWS_ENDPOINT_URL_S3 / AWS_ENDPOINT_URL configuration"
    end

  publication_writer =
    {Vxpipe.Artifacts.CallDetailsWriter, [document_store_options: document_store_options]}

  config :vxpipe_calls, Vxpipe.Calls,
    call_details_publication: [
      enabled: true,
      publication_artifact_writer: publication_writer
    ]

  config :vxpipe_persistence, :call_details_publication_recovery,
    enabled: true,
    publication_artifact_writer: publication_writer
end

# Recording settings come from the same shared artifact destination as call
# details, in every non-test environment. Recording is available when storage
# and persistence are configured; each flow decides per call.
recording_settings = [persistence_enabled: database_enabled?] ++ artifact_storage

if config_env() != :test do
  config :vxpipe_console, :recording, recording_settings
  config :vxpipe_calls, :recording_available, not is_nil(storage_bucket) and database_enabled?
end

if config_env() == :dev do
  app_host =
    case System.get_env("APP_HOST") do
      nil -> nil
      value -> value |> String.trim() |> String.trim_trailing(".")
    end

  default_port = if worktree, do: get_in(worktree, ["ports", "console"]) || 4000, else: 4000
  port = String.to_integer(nonempty_env.("PORT") || Integer.to_string(default_port))

  if worktree do
    config :vxpipe_console, :session_cookie_name, "_vxpipe_console_#{worktree["id"]}"
  end

  console_host = if app_host in [nil, ""], do: "localhost", else: app_host

  phoenix_tls? = System.get_env("VXPIPE_DEV_TLS") == "phoenix"

  console_scheme = if phoenix_tls?, do: "https", else: "http"

  console_url = [scheme: console_scheme, host: console_host, port: port]

  console_ip =
    cond do
      phoenix_tls? ->
        case System.fetch_env("VXPIPE_TAILSCALE_IP") do
          {:ok, address} ->
            case :inet.parse_address(String.to_charlist(address)) do
              {:ok, parsed_address} -> parsed_address
              {:error, reason} -> raise "invalid VXPIPE_TAILSCALE_IP: #{inspect(reason)}"
            end

          :error ->
            raise "VXPIPE_TAILSCALE_IP is required for Phoenix development TLS"
        end

      app_host in [nil, ""] ->
        {127, 0, 0, 1}

      true ->
        case :inet.getaddr(String.to_charlist(app_host), :inet) do
          {:ok, address} -> address
          {:error, reason} -> raise "cannot resolve APP_HOST: #{:inet.format_error(reason)}"
        end
    end

  allowed_origins =
    case app_host do
      host when host in [nil, ""] -> []
      _host -> ["#{console_scheme}://#{console_host}:#{port}"]
    end

  gateway_settings = Application.fetch_env!(:vxpipe_gateway, Vxpipe.Gateway.Application)
  gateway_http = Keyword.fetch!(gateway_settings, :http)

  gateway_http =
    gateway_http
    |> Keyword.put(:port, port)
    |> Keyword.update!(:cors, &Keyword.put(&1, :allowed_origins, allowed_origins))

  config :vxpipe_gateway, Vxpipe.Gateway.Application, http: gateway_http

  console_listener =
    if phoenix_tls? do
      [
        http: false,
        https: [
          ip: console_ip,
          port: port,
          certfile: System.fetch_env!("VXPIPE_DEV_TLS_CERTFILE"),
          keyfile: System.fetch_env!("VXPIPE_DEV_TLS_KEYFILE")
        ]
      ]
    else
      [http: [ip: console_ip, port: port], https: false]
    end

  check_origin =
    if console_host in ["localhost", "127.0.0.1"] do
      for host <- ["localhost", "127.0.0.1"], do: "#{console_scheme}://#{host}:#{port}"
    else
      true
    end

  console_endpoint = [url: console_url, check_origin: check_origin] ++ console_listener

  console_endpoint =
    case nonempty_env.("SECRET_KEY_BASE") do
      nil when console_ip in [{127, 0, 0, 1}, {0, 0, 0, 0, 0, 0, 0, 1}] ->
        console_endpoint

      # The dev.exs fallback secret is public; never sign with it on a network listener.
      nil ->
        raise "SECRET_KEY_BASE is required for a non-loopback development listener"

      secret when byte_size(secret) >= 64 ->
        config :vxpipe_console, :operator_login_secret, secret
        Keyword.put(console_endpoint, :secret_key_base, secret)

      _invalid ->
        raise "SECRET_KEY_BASE must contain at least 64 bytes"
    end

  config :vxpipe_console, Vxpipe.Console.Endpoint, console_endpoint
end

if config_env() == :prod do
  console_host =
    case nonempty_env.("APP_HOST") do
      nil ->
        raise "APP_HOST is required for the production Console origin"

      host ->
        normalized = host |> String.downcase() |> String.trim_trailing(".")

        normalized
    end

  console_port =
    case Integer.parse(nonempty_env.("PORT") || "4000") do
      {port, ""} when port in 1..65_535 -> port
      _invalid -> raise "invalid PORT configuration"
    end

  secret_key_base =
    case nonempty_env.("SECRET_KEY_BASE") do
      secret when is_binary(secret) and byte_size(secret) >= 64 -> secret
      _invalid -> raise "SECRET_KEY_BASE must contain at least 64 bytes"
    end

  loopback_hosts = ["localhost", "127.0.0.1", "::1"]
  loopback? = console_host in loopback_hosts
  console_scheme = if loopback?, do: "http", else: "https"
  external_port = if loopback?, do: console_port, else: 443

  valid_dns_host? = fn host ->
    host
    |> String.split(".", trim: false)
    |> Enum.all?(&String.match?(&1, ~r/\A[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\z/))
  end

  valid_host? =
    byte_size(console_host) <= 253 and
      case :inet.parse_address(String.to_charlist(console_host)) do
        {:ok, _address} -> true
        {:error, _reason} -> valid_dns_host?.(console_host)
      end

  unless valid_host?, do: raise("invalid APP_HOST configuration")

  case System.get_env("VXPIPE_PROXY_MODE") do
    value when value in [nil, "loopback"] -> :ok
    "managed" -> config :vxpipe_console, :managed_proxy_host, console_host
    _ -> raise "invalid VXPIPE_PROXY_MODE configuration"
  end

  listener_ip =
    case console_host do
      host when host in ["localhost", "127.0.0.1"] -> {127, 0, 0, 1}
      "::1" -> {0, 0, 0, 0, 0, 0, 0, 1}
      _public_host -> {0, 0, 0, 0}
    end

  config :vxpipe_console, Vxpipe.Console.Endpoint,
    url: [scheme: console_scheme, host: console_host, port: external_port],
    http: [ip: listener_ip, port: console_port],
    secret_key_base: secret_key_base,
    server: true

  config :vxpipe_console, :operator_login_secret, secret_key_base
end

# Child-app test runs do not load Gateway or Console; keep their runtime settings optional.
if Code.ensure_loaded?(Vxpipe.Gateway.HTTP.PublicOrigin) do
  service_public_origin =
    case Vxpipe.Gateway.HTTP.PublicOrigin.resolve(
           host: nonempty_env.("APP_HOST"),
           port: nonempty_env.("PORT"),
           tls: if(config_env() == :dev, do: nonempty_env.("VXPIPE_DEV_TLS")),
           override: nonempty_env.("TELEPHONY_HOST")
         ) do
      {:ok, origin} ->
        origin

      _invalid ->
        raise "invalid APP_HOST / PORT / VXPIPE_DEV_TLS / TELEPHONY_HOST configuration"
    end

  config :vxpipe_console, :service_public_origin, service_public_origin

  public_url_provider = if database_enabled?, do: Vxpipe.Identity.InstallationSettings
  telephony_url_provider = if is_nil(nonempty_env.("TELEPHONY_HOST")), do: public_url_provider
  config :vxpipe_console, :service_public_url_provider, telephony_url_provider

  telephony_host =
    case nonempty_env.("TELEPHONY_HOST") do
      nil -> nil
      value -> URI.parse(value).host
    end

  config :vxpipe_console, :telephony_host, telephony_host

  telephony_public_base_url =
    if URI.parse(service_public_origin).scheme == "https", do: service_public_origin

  {:ok, app_origin} =
    Vxpipe.Gateway.HTTP.PublicOrigin.resolve(
      host: nonempty_env.("APP_HOST"),
      port: nonempty_env.("PORT"),
      tls: if(config_env() == :dev, do: nonempty_env.("VXPIPE_DEV_TLS"))
    )

  app_uri = URI.parse(app_origin)

  mcp_hosts =
    if app_uri.host in ["localhost", "127.0.0.1", "::1"],
      do: ["localhost", "127.0.0.1", "::1"],
      else: [app_uri.host]

  mcp_resource = nonempty_env.("VXPIPE_MCP_RESOURCE_URL") || app_origin <> "/mcp"

  oauth = [
    enabled: database_enabled?,
    issuer: app_origin,
    resource: mcp_resource,
    public_url_provider: public_url_provider,
    resource_override: not is_nil(nonempty_env.("VXPIPE_MCP_RESOURCE_URL")),
    allowed_hosts: mcp_hosts,
    allowed_origins: [app_origin],
    allow_loopback_http: config_env() in [:dev, :test]
  ]

  # Validate configured URLs before exposing either discovery or browser consent.
  _ = Vxpipe.Gateway.OAuth.Configuration.build(oauth)
  config :vxpipe_console, :oauth, oauth

  call_admission =
    Application.fetch_env!(:vxpipe_gateway, Vxpipe.Gateway.Application)
    |> Keyword.fetch!(:http)
    |> Keyword.get(:call_admission, [])

  call_admission =
    if database_enabled? do
      archive = [
        enabled: true,
        writer: {Vxpipe.Persistence.EctoStorage, []},
        maximum_pending_facts: 256,
        retry_delay_ms: 250,
        drain_timeout_ms: 5_000,
        source_policy: %{"revision" => 0}
      ]

      # Gateway starts its Asterisk and SIP listeners before Console mounts
      # HTTP. Compose the shared writer here when the Console code is present.
      # A standalone Gateway can supply its own admission backend.
      defaults =
        if storage_bucket && Code.ensure_loaded?(Vxpipe.Console.RecordingConfiguration) do
          {:ok, recording} = Vxpipe.Console.RecordingConfiguration.build(recording_settings)
          [archive: archive, recording: recording]
        else
          [archive: archive]
        end

      backend =
        case Keyword.get(call_admission, :backend, {Vxpipe.Gateway.CallAdmission, []}) do
          {Vxpipe.Gateway.CallAdmission, options} ->
            {Vxpipe.Gateway.CallAdmission, Keyword.merge(defaults, options)}

          custom ->
            custom
        end

      call_admission |> Keyword.put(:enabled, true) |> Keyword.put(:backend, backend)
    else
      call_admission
    end

  # Console and MCP also save and publish without the HTTP mount's options.
  # An explicit writer denial must not hide recordings made before the change.
  if config_env() != :test do
    case Keyword.get(call_admission, :backend) do
      {Vxpipe.Gateway.CallAdmission, options} ->
        config :vxpipe_calls,
               :recording_capture_available,
               get_in(options, [:recording, :enabled]) == true

      _custom ->
        :ok
    end
  end

  config :vxpipe_gateway, Vxpipe.Gateway.Application,
    managed_cleanup: [enabled: database_enabled?],
    http: [
      call_admission: call_admission,
      oauth: oauth,
      mcp: [
        enabled: database_enabled?,
        issuer: app_origin,
        resource: mcp_resource,
        public_url_provider: public_url_provider,
        resource_override: not is_nil(nonempty_env.("VXPIPE_MCP_RESOURCE_URL")),
        allowed_hosts: mcp_hosts,
        allowed_origins: [app_origin],
        allow_loopback_http: config_env() in [:dev, :test]
      ],
      operator_api: [enabled: database_enabled?],
      account_management: [enabled: database_enabled?],
      tenant_directory: [enabled: database_enabled?],
      flow_reads: [enabled: database_enabled?],
      flow_authoring: [enabled: database_enabled?],
      telephony: [
        enabled: not is_nil(telephony_public_base_url) or not is_nil(telephony_url_provider),
        public_base_url: telephony_public_base_url,
        public_url_provider: telephony_url_provider
      ]
    ]
end

config :vxpipe_gateway,
       :sip_wideband,
       for(
         {provider, variable} <- [
           asterisk: "VXPIPE_ASTERISK_G722",
           telnyx: "VXPIPE_TELNYX_SIP_G722"
         ],
         System.get_env(variable, "true") == "true",
         do: provider
       )

if trunks = nonempty_env.("VXPIPE_SIP_TRUNKS") do
  case JSON.decode(trunks) do
    {:ok, entries} when is_list(entries) ->
      config :vxpipe_gateway, Vxpipe.Gateway.Application, sip_trunks: entries

    _ ->
      raise "VXPIPE_SIP_TRUNKS must be a JSON array"
  end
end

if servers = nonempty_env.("VXPIPE_ASTERISK_SERVERS") do
  case JSON.decode(servers) do
    {:ok, entries} when is_list(entries) ->
      config :vxpipe_gateway, Vxpipe.Gateway.Application, asterisk_servers: entries

    _ ->
      raise "VXPIPE_ASTERISK_SERVERS must be a JSON array"
  end
end

# Explicit deployment opt-in. The profile contains a credential identifier, never the API key.
if profiles = System.get_env("VXPIPE_QA_PROFILES") do
  case JSON.decode(profiles) do
    {:ok, configured} when is_map(configured) ->
      config :vxpipe_gateway, :qa_profiles, configured

    _ ->
      raise "VXPIPE_QA_PROFILES must be a JSON object"
  end
end
