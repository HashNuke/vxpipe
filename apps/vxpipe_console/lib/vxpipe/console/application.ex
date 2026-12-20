defmodule Vxpipe.Console.Application do
  @moduledoc false

  use Application

  alias Vxpipe.Console.Endpoint
  alias Vxpipe.Console.LiveMountLog
  alias Vxpipe.Console.TelemetryReporter
  alias Vxpipe.Gateway.CallAdmission
  alias Vxpipe.Gateway.FlowAuthoring
  alias Vxpipe.Gateway.HTTP.Mount

  @impl true
  def start(_type, _args) do
    :ok = LiveMountLog.install()
    diagnostics = Application.fetch_env!(:vxpipe_console, :diagnostics)
    gateway = Application.fetch_env!(:vxpipe_gateway, Vxpipe.Gateway.Application)
    storage_configured? = Application.get_env(:vxpipe_calls, :recording_available, false)

    children =
      [
        {Phoenix.PubSub, name: Vxpipe.Console.PubSub},
        Vxpipe.Console.IntegrationsDirectory.Supervisor,
        {TelemetryReporter, max_pending_events: Keyword.fetch!(diagnostics, :max_pending_events)}
      ] ++ [{Endpoint, gateway_mount: gateway_mount(gateway, storage_configured?)}]

    Supervisor.start_link(children,
      strategy: :one_for_one,
      name: Vxpipe.Console.Supervisor
    )
  end

  @impl true
  def config_change(changed, removed, _extra) do
    Endpoint.config_change(changed, removed)
    :ok
  end

  @doc false
  def gateway_mount(gateway_settings, storage_configured?) do
    http = Vxpipe.Gateway.Application.http_options(gateway_settings)

    recording_available? =
      case get_in(http, [:call_admission, :backend]) do
        {CallAdmission, options} ->
          get_in(options, [:recording, :enabled]) == true

        _custom when storage_configured? ->
          raise ArgumentError, "recording requires the configured call-admission backend"

        _other ->
          false
      end

    http
    |> Keyword.take([
      :oauth,
      :mcp,
      :account_management,
      :tenant_directory,
      :flow_reads,
      :operator_api,
      :flow_authoring,
      :call_admission,
      :cors,
      :room_creation,
      :telephony,
      :webrtc
    ])
    |> Keyword.update(
      :oauth,
      [client_address_resolver: &Vxpipe.Console.ClientAddress.for_throttling/1],
      &Keyword.put(&1, :client_address_resolver, fn conn ->
        Vxpipe.Console.ClientAddress.for_throttling(conn)
      end)
    )
    |> Keyword.update!(:flow_authoring, &configure_authoring_recording(&1, recording_available?))
    |> Keyword.update(
      :account_management,
      [browser_auth: {Vxpipe.Console.ProductAPIAuthentication, []}],
      &Keyword.put(&1, :browser_auth, {Vxpipe.Console.ProductAPIAuthentication, []})
    )
    |> Keyword.update!(:call_admission, fn options ->
      Keyword.put(options, :browser_auth, {Vxpipe.Console.ProductAPIAuthentication, []})
    end)
    |> Keyword.update!(:flow_authoring, fn options ->
      Keyword.put(options, :browser_auth, {Vxpipe.Console.ProductAPIAuthentication, []})
    end)
    |> Keyword.update(
      :flow_reads,
      [browser_auth: {Vxpipe.Console.ProductAPIAuthentication, []}],
      &Keyword.put(&1, :browser_auth, {Vxpipe.Console.ProductAPIAuthentication, []})
    )
    |> Keyword.update(
      :tenant_directory,
      [browser_auth: {Vxpipe.Console.ProductAPIAuthentication, []}],
      &Keyword.put(&1, :browser_auth, {Vxpipe.Console.ProductAPIAuthentication, []})
    )
    |> Keyword.put(:path_prefix, "/")
    |> Mount.init()
  end

  # Saving stays available even when the active backend cannot record.
  defp configure_authoring_recording(authoring, available?) do
    {module, backend_options} =
      Keyword.get(authoring, :backend, {FlowAuthoring, []})

    if is_atom(module) and is_list(backend_options) do
      Keyword.put(
        authoring,
        :backend,
        {module, Keyword.put(backend_options, :recording_available, available?)}
      )
    else
      authoring
    end
  end
end
