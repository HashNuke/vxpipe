# This file is responsible for configuring your umbrella
# and **all applications** and their dependencies with the
# help of the Config module.
#
# Note that all applications in your umbrella share the
# same configuration and dependencies, which is why they
# all use the same configuration file. If you want different
# configurations or dependencies per app, it is best to
# move said applications out of the umbrella.
import Config

telephony_connections = %{
  {:asterisk, :sip} =>
    {Vxpipe.Gateway.Telephony.SIP.Asterisk.Profile, :direct, [:keypad, :transfer]},
  {:telnyx, :sip} => {Vxpipe.Gateway.Telephony.SIP.Profile, :direct, [:transfer]}
}

config :vxpipe_providers,
       :additional_telephony_connections,
       if(config_env() == :test,
         do:
           Map.put(
             telephony_connections,
             {:telnyx, :memory},
             {Vxpipe.Gateway.MemoryConnection, :direct, []}
           ),
         else: telephony_connections
       )

if config_env() != :test do
  config :vxpipe_calls, :number_reader, {Vxpipe.Gateway.PhoneNumberCatalog, :read}
end

# Rust/LLVM stripping can misalign Mach-O string tables rejected by macOS 27.
# Rustler builds Ortex in Cargo's release profile in every Mix environment.
# Keep release optimization and bypass only the affected stripping step.
# https://github.com/rust-lang/rust/issues/157750
if :os.type() == {:unix, :darwin} do
  config :ortex, Ortex.Native, env: [{"CARGO_PROFILE_RELEASE_STRIP", "none"}]
end

config :phoenix, :filter_parameters, [
  "source",
  "password",
  "proof",
  "secret",
  "token",
  "code",
  "state",
  "browser_binding",
  "values",
  "credentials",
  "listing",
  "endpoint",
  "return_to",
  "api_key",
  "account_sid"
]

config :vxpipe_persistence,
  ecto_repos: [Vxpipe.Persistence.Repo],
  enabled: false

config :vxpipe_persistence, :call_details_publication_recovery, enabled: false

config :vxpipe_persistence, Vxpipe.Persistence.Repo, log: false, parameters: [timezone: "UTC"]

config :vxpipe_persistence, :oauth_client_metadata,
  default_cache_seconds: 300,
  max_cache_seconds: 3_600

config :vxpipe_persistence, Oban,
  name: Vxpipe.Persistence.Jobs,
  repo: Vxpipe.Persistence.Repo,
  queues: [maintenance: 1, mcp_catalog: 4],
  cron: [
    crontab: [
      {"0 2 * * *", Vxpipe.Persistence.ModelsDevWorker},
      {"*/5 * * * *", Vxpipe.Persistence.DataDestinationCleanup},
      {"* * * * *", Vxpipe.Persistence.MCP.CatalogSweepWorker}
    ]
  ],
  lifeline: [rescue_after: {5, :minutes}],
  pruner: [max_age: {7, :days}]

config :vxpipe_persistence, :mcp_catalog_worker_timeout_ms, 30_000

config :vxpipe_calls, :mcp_catalog_refresh,
  expiry_seconds: 3_600,
  reschedule_after_seconds: 1_800,
  batch_size: 100

config :vxpipe_calls, :mcp_catalog_discovery_timeout_ms, 10_000
config :vxpipe_calls, :mcp_catalog_protocol, {Vxpipe.MCP.ConnectionCheck, []}

config :boruta, Boruta.Oauth,
  contexts: [
    clients: Vxpipe.Persistence.OAuth.BorutaClients,
    codes: Vxpipe.Persistence.OAuth.BorutaCodes,
    access_tokens: Vxpipe.Persistence.OAuth.BorutaTokens,
    scopes: Vxpipe.Persistence.OAuth.BorutaResourceOwners,
    resource_owners: Vxpipe.Persistence.OAuth.BorutaResourceOwners
  ]

config :vxpipe_calls, Vxpipe.Calls,
  call_details_publication: [
    enabled: false,
    window_seconds: 60,
    settlement_poll_ms: 5_000,
    maximum_attempts: 3,
    retry_delay_ms: 1_000,
    attempt_timeout_ms: 15_000
  ],
  call_duration: [max_duration_ms: 1_800_000, tenants: %{}],
  live_inspection_source: {Vxpipe.Calls.EngineLiveInspectionSource, []},
  registries: %{host_tools: %{}}

config :vxpipe_call_engine, :process_names,
  adapter: Vxpipe.CallEngine.ProcessNames.RegistryAdapter

config :vxpipe_call_engine, Vxpipe.CallEngine.Application,
  call_lifecycle: [
    readiness_timeout_ms: 30_000,
    idle_timeout_ms: 15_000,
    timer: {Vxpipe.CallEngine.CallLifecycle.ProcessTimer, []}
  ],
  agent_runtime: [
    implementation: :agent_runtime,
    context_compaction: [enabled: false],
    tool_invocation_timeout_ms: 30_000,
    maximum_tool_invocations: 4,
    maximum_completed_requests: 32,
    maximum_model_context_bytes: 262_144,
    model_context_timeout_ms: 1_000,
    maximum_pending_requests: 4,
    maximum_output_bytes: 65_536,
    maximum_tool_result_bytes: 16_384,
    request_timeout_ms: 30_000
  ],
  model_fixture: [enabled: false],
  live_inspection: [maximum_pending_records: 64, maximum_retained_records: 256],
  room_mixer: [
    sample_rate: 16_000,
    channels: 1,
    frame_samples: 320,
    playout_delay_ms: 300,
    maximum_buffered_timestamps: 32,
    maximum_sink_frames: 50
  ],
  transcript_router: [maximum_retained_revisions: 128],
  opening_audio: [
    fetcher: {Vxpipe.CallEngine.OpeningAudio.ReqFetcher, []},
    maximum_bytes: 6_291_456,
    maximum_duration_ms: 60_000,
    timeout_ms: 5_000,
    cache: [maximum_entries: 128, maximum_bytes: 67_108_864]
  ],
  remote_mcp: [
    enabled: false,
    refresh_interval_ms: 60_000,
    stale_after_ms: 300_000,
    refresh_timeout_ms: 30_000
  ],
  telemetry: [sample_interval_ms: 1_000]

config :vxpipe_gateway, Vxpipe.Gateway.Application,
  http: [
    enabled: false,
    ip: :loopback,
    port: 4000,
    call_admission: [enabled: false],
    webrtc: [
      ice_servers: [],
      audio_jitter_latency_ms: 200,
      candidate_gathering_timeout_ms: 1_000,
      maximum_audio_packets: 500
    ],
    room_creation: [enabled: false],
    telephony: [enabled: false],
    cors: [
      allowed_origins: [],
      allowed_methods: ["GET", "POST", "PATCH", "OPTIONS"],
      allowed_headers: ["content-type", "authorization"],
      allow_credentials: false
    ]
  ]

config :vxpipe_console, Vxpipe.Console.Endpoint,
  adapter: Bandit.PhoenixAdapter,
  http: [ip: {127, 0, 0, 1}, port: 4000],
  live_view: [signing_salt: "vxpipe-console-live"],
  pubsub_server: Vxpipe.Console.PubSub,
  render_errors: [
    formats: [html: Vxpipe.Console.ErrorHTML, json: Vxpipe.Console.ErrorJSON],
    layout: false
  ],
  server: false,
  url: [host: "localhost"]

config :vxpipe_console, :diagnostics,
  enabled: false,
  max_pending_events: 1_000

config :vxpipe_console, :sample_call, enabled: false

config :vxpipe_console, :recording, enabled: false

config :vxpipe_console, :operator_authenticator, {Vxpipe.Console.CallsOperatorAuthenticator, []}

config :vxpipe_console, :operator_session, max_age_seconds: 3_600

config :vxpipe_console, :installation_operator_session, max_age_seconds: 43_200

config :vxpipe_console, :call_inspection_backend, {Vxpipe.Console.CallsInspectionBackend, []}

config :vxpipe_console, :call_details_backend, {Vxpipe.Console.CallsCallDetailsBackend, []}

config :vxpipe_console, :call_recording_backend, {Vxpipe.Console.CallsRecordingBackend, []}

config :esbuild,
  version: "0.25.4",
  vxpipe_console: [
    args:
      ~w(app=src/main.tsx admin=src/adminMain.tsx oauth=src/oauthMain.tsx debug_console=src/callInspectionMain.tsx live=src/live.ts navigation=src/navigationMain.tsx home=css/home.css call_inspection=css/call_inspection.css diagnostics=css/diagnostics.css operator_login=css/operator_login.css --bundle --format=esm --target=es2022 --alias:react=./node_modules/react --alias:react-dom=./node_modules/react-dom --loader:.png=file --loader:.ico=file --loader:.svg=file --loader:.wav=file --loader:.woff2=file --loader:.woff=file --asset-names=[name]-[hash] --public-path=/assets --outdir=../priv/static/assets --entry-names=[name]),
    cd: Path.expand("../apps/vxpipe_console/assets", __DIR__),
    env: %{
      "NODE_PATH" => Path.expand("../apps/vxpipe_console/assets/node_modules", __DIR__)
    }
  ]

# Sample configuration:
#
#     config :logger, :default_handler,
#       level: :info
#
#     config :logger, :default_formatter,
#       format: "$date $time [$level] $metadata$message\n",
#       metadata: [:user_id]
#

import_config "#{config_env()}.exs"
