defmodule Vxpipe.Gateway.HTTP.Router do
  @moduledoc false

  @behaviour Plug

  import Plug.Conn

  alias Vxpipe.Gateway.HTTP.{
    CallAdmissions,
    RTVI,
    Rooms,
    TelephonyIngressConfig
  }

  alias Vxpipe.Gateway.CallAdmission
  alias Vxpipe.Gateway.Telephony.CallIngress
  alias Vxpipe.Providers.Telnyx
  alias Vxpipe.Providers.Twilio

  @impl true
  def init(options) do
    telephony = options |> Keyword.get(:telephony, []) |> telephony_options!()
    telephony_events = telephony |> event_options() |> TelephonyIngressConfig.init()

    call_admission =
      options
      |> Keyword.get(:call_admission, [])
      |> configure_call_admission(telephony_events)

    telephony_events = inherit_recording(telephony_events, call_admission)

    media_options =
      telephony
      |> Keyword.take([
        :media_admission,
        :maximum_media_message_bytes,
        :media_socket,
        :media_socket_timeout_ms,
        :twilio_media_socket
      ])
      |> Keyword.merge(registry: telephony_events.registry, clock: telephony_events.clock)

    %{
      account_management:
        options
        |> Keyword.get(:account_management, [])
        |> Vxpipe.Gateway.HTTP.AccountManagement.init(),
      flow_reads: options |> Keyword.get(:flow_reads, []) |> Vxpipe.Gateway.HTTP.FlowReads.init(),
      tenant_directory:
        options
        |> Keyword.get(:tenant_directory, [])
        |> Vxpipe.Gateway.HTTP.TenantDirectory.init(),
      flow_authoring:
        options
        |> Keyword.get(:flow_authoring, [])
        |> Vxpipe.Gateway.HTTP.FlowWrites.init(),
      operator_api:
        options |> Keyword.get(:operator_api, []) |> Vxpipe.Gateway.HTTP.OperatorAPI.init(),
      call_admission: CallAdmissions.init(call_admission),
      call_creation: Vxpipe.Gateway.HTTP.CallCreation.init(call_admission),
      call_hangup: Vxpipe.Gateway.HTTP.CallHangups.init(call_admission),
      variable_patches: CallAdmissions.machine_options(call_admission),
      rooms: options |> Keyword.get(:room_creation, []) |> Rooms.init(),
      telephony: telephony_events,
      telnyx_media: Telnyx.Media.init(media_options),
      twilio_media: Twilio.Media.init(media_options),
      rtvi: options |> Keyword.get(:webrtc, []) |> RTVI.init()
    }
  end

  @impl true
  def call(%Plug.Conn{method: "GET", path_info: ["healthz"]} = conn, _options) do
    send_resp(conn, 200, "ok")
  end

  def call(%Plug.Conn{method: "GET", path_info: ["api", "tenants"]} = conn, options),
    do: Vxpipe.Gateway.HTTP.TenantDirectory.index(conn, options.tenant_directory)

  def call(%Plug.Conn{path_info: ["api", "users" | segments]} = conn, options),
    do:
      Vxpipe.Gateway.HTTP.AccountManagement.route(conn, options.account_management, [
        "users" | segments
      ])

  def call(%Plug.Conn{path_info: ["api", "role-options"]} = conn, options),
    do:
      Vxpipe.Gateway.HTTP.AccountManagement.route(conn, options.account_management, [
        "role-options"
      ])

  def call(%Plug.Conn{method: "GET", path_info: ["api", "tenants", tenant]} = conn, options),
    do: Vxpipe.Gateway.HTTP.TenantDirectory.show(conn, options.tenant_directory, tenant)

  def call(
        %Plug.Conn{path_info: ["api", "tenants", tenant, "sip-accounts" | segments]} = conn,
        options
      ) do
    Vxpipe.Gateway.HTTP.SIPAccounts.route(conn, options.account_management, tenant, segments)
  end

  def call(
        %Plug.Conn{path_info: ["api", "tenants", tenant, "providers" | segments]} = conn,
        options
      ) do
    Vxpipe.Gateway.HTTP.ProviderCatalog.route(conn, options.flow_authoring, tenant, segments)
  end

  def call(
        %Plug.Conn{path_info: ["api", "platform", "tenants", tenant, "flows" | segments]} =
          conn,
        options
      ) do
    Vxpipe.Gateway.HTTP.FlowWrites.route(
      conn,
      options.flow_authoring,
      :operator,
      tenant,
      segments
    )
  end

  def call(
        %Plug.Conn{
          method: "POST",
          path_info: ["api", "tenants", tenant, "flows", flow_id, "calls"]
        } = conn,
        options
      ),
      do:
        Vxpipe.Gateway.HTTP.CallCreation.create(
          conn,
          options.call_creation,
          tenant,
          flow_id
        )

  def call(
        %Plug.Conn{method: "GET", path_info: ["api", "tenants", tenant, "flows" | segments]} =
          conn,
        options
      ) do
    Vxpipe.Gateway.HTTP.FlowReads.route(conn, options.flow_reads, tenant, segments)
  end

  def call(
        %Plug.Conn{path_info: ["api", "tenants", tenant, "flows" | segments]} = conn,
        options
      ) do
    Vxpipe.Gateway.HTTP.FlowWrites.route(
      conn,
      options.flow_authoring,
      :tenant,
      tenant,
      segments
    )
  end

  def call(%Plug.Conn{method: "GET", path_info: ["api", "platform", "status"]} = conn, options) do
    Vxpipe.Gateway.HTTP.OperatorAPI.status(conn, options.operator_api)
  end

  def call(
        %Plug.Conn{
          method: "POST",
          path_info: ["api", "tenants", tenant, "calls", id, "join-tokens"]
        } = conn,
        options
      ) do
    Vxpipe.Gateway.HTTP.CallJoinTokens.issue(conn, options.call_admission.join_tokens, tenant, id)
  end

  def call(%Plug.Conn{method: "POST", path_info: ["api", "data-requests", id]} = conn, options),
    do: Vxpipe.Gateway.HTTP.VariablePatches.complete(conn, options.variable_patches, id)

  def call(
        %Plug.Conn{
          method: "PATCH",
          path_info: ["api", "tenants", tenant, "calls", id, "variables"]
        } = conn,
        options
      ),
      do: Vxpipe.Gateway.HTTP.VariablePatches.request(conn, options.variable_patches, tenant, id)

  def call(
        %Plug.Conn{
          method: "GET",
          path_info: ["api", "tenants", tenant, "calls", id, "diagnostics"]
        } = conn,
        options
      ),
      do: Vxpipe.Gateway.HTTP.Probes.route(conn, options.call_admission, tenant, id, :read)

  def call(
        %Plug.Conn{
          method: "POST",
          path_info: ["api", "tenants", tenant, "calls", id, "diagnostics", "renew"]
        } = conn,
        options
      ),
      do: Vxpipe.Gateway.HTTP.Probes.route(conn, options.call_admission, tenant, id, :renew)

  def call(
        %Plug.Conn{method: "POST", path_info: ["api", "tenants", tenant, "calls", id, "hangup"]} =
          conn,
        options
      ),
      do: Vxpipe.Gateway.HTTP.CallHangups.request(conn, options.call_hangup, tenant, id)

  def call(%Plug.Conn{method: "POST", path_info: ["api", "rooms"]} = conn, options) do
    Rooms.create(conn, options.rooms)
  end

  def call(
        %Plug.Conn{method: "POST", path_info: ["webhooks", "platform", "telnyx"]} = conn,
        options
      ) do
    Telnyx.Events.handle(conn, options.telephony, {:scope, :platform})
  end

  def call(
        %Plug.Conn{method: "POST", path_info: ["webhooks", "tenants", tenant, "telnyx"]} = conn,
        options
      ) do
    Telnyx.Events.handle(conn, options.telephony, {:scope, {:tenant, tenant}})
  end

  def call(
        %Plug.Conn{
          method: "POST",
          path_info: ["api", "telephony", "twilio", ingress_key, "voice"]
        } = conn,
        options
      ) do
    Twilio.Events.handle_voice(conn, options.telephony, ingress_key)
  end

  def call(
        %Plug.Conn{
          method: "POST",
          path_info: ["api", "telephony", "twilio", ingress_key, "events", leg_id]
        } = conn,
        options
      ) do
    Twilio.Events.handle_callback(conn, options.telephony, ingress_key, leg_id)
  end

  def call(
        %Plug.Conn{
          method: "GET",
          path_info: ["api", "telephony", "telnyx", ingress_key, "media", token]
        } = conn,
        options
      ) do
    Telnyx.Media.upgrade(conn, options.telnyx_media, ingress_key, token)
  end

  def call(
        %Plug.Conn{
          method: "GET",
          path_info: ["api", "telephony", "twilio", ingress_key, "media", token]
        } = conn,
        options
      ) do
    Twilio.Media.upgrade(conn, options.twilio_media, ingress_key, token)
  end

  def call(
        %Plug.Conn{
          method: "POST",
          path_info: ["api", "tenants", tenant_key, "participants", participant_key, "calls"]
        } = conn,
        options
      ) do
    CallAdmissions.prepare(
      conn,
      options.call_admission,
      tenant_key,
      participant_key
    )
  end

  def call(
        %Plug.Conn{
          method: "POST",
          path_info: [
            "api",
            "tenants",
            tenant_key,
            "calls",
            call_id,
            "participants",
            participant_key,
            "sessions"
          ]
        } = conn,
        options
      ) do
    CallAdmissions.create_session(
      conn,
      options.call_admission,
      tenant_key,
      call_id,
      participant_key
    )
  end

  def call(
        %Plug.Conn{
          method: "POST",
          path_info: [
            "api",
            "tenants",
            tenant_key,
            "calls",
            call_id,
            "participants",
            participant_key,
            "join-tokens"
          ]
        } = conn,
        options
      ) do
    CallAdmissions.issue_token(
      conn,
      options.call_admission,
      tenant_key,
      call_id,
      participant_key
    )
  end

  def call(
        %Plug.Conn{method: "POST", path_info: ["api", "rooms", room_id, "sessions"]} = conn,
        options
      ) do
    Rooms.create_session(conn, options.rooms, room_id)
  end

  def call(%Plug.Conn{method: "POST", path_info: ["api", "rtvi", "offer"]} = conn, options) do
    RTVI.offer(conn, options.rtvi)
  end

  def call(%Plug.Conn{method: "PATCH", path_info: ["api", "rtvi", "offer"]} = conn, options) do
    RTVI.add_ice_candidates(conn, options.rtvi)
  end

  def call(conn, _options), do: send_resp(conn, 404, "not found")

  defp telephony_options!(options) do
    validate_options!(options, [
      :enabled,
      :public_base_url,
      :public_url_provider,
      :provider_credential_repository,
      :telephony_service_repository,
      :call_repository,
      :usage_repository,
      :adapters,
      :handler,
      :clock,
      :maximum_body_bytes,
      :media_admission,
      :maximum_media_message_bytes,
      :media_socket,
      :media_socket_timeout_ms,
      :twilio_media_socket
    ])
  end

  defp event_options(telephony) do
    Keyword.take(telephony, [
      :enabled,
      :public_base_url,
      :public_url_provider,
      :provider_credential_repository,
      :telephony_service_repository,
      :call_repository,
      :usage_repository,
      :adapters,
      :handler,
      :media_admission,
      :clock,
      :maximum_body_bytes
    ])
  end

  defp configure_call_admission(options, telephony) do
    {backend, options} = Keyword.pop(options, :backend, {CallAdmission, []})

    backend =
      case backend do
        {CallAdmission, backend_options} ->
          {CallAdmission,
           CallAdmission.configure_telephony(
             backend_options,
             telephony.registry,
             telephony.media_admission
           )}

        custom_backend ->
          custom_backend
      end

    Keyword.put(options, :backend, backend)
  end

  # The telephony ingress backend admits the same rooms as the ordinary
  # admission backend, so an opted-in call records on every leg. An explicit
  # telephony recording configuration stays authoritative.
  defp inherit_recording(%{handler: {CallIngress, handler_options}} = telephony, call_admission) do
    with {CallAdmission, admission_options} <- Keyword.get(call_admission, :backend),
         {:ok, recording} <- Keyword.fetch(admission_options, :recording) do
      %{telephony | handler: {CallIngress, put_ingress_recording(handler_options, recording)}}
    else
      _unavailable -> telephony
    end
  end

  defp inherit_recording(telephony, _call_admission), do: telephony

  defp put_ingress_recording(handler_options, recording) do
    case Keyword.get(handler_options, :backend) do
      {CallAdmission, backend_options} ->
        if Keyword.has_key?(backend_options, :recording) do
          handler_options
        else
          Keyword.put(
            handler_options,
            :backend,
            {CallAdmission, Keyword.put(backend_options, :recording, recording)}
          )
        end

      _custom ->
        handler_options
    end
  end

  defp validate_options!(options, allowed) do
    case Keyword.validate(options, allowed) do
      {:ok, options} -> options
      {:error, _keys} -> raise ArgumentError, "invalid telephony configuration"
    end
  end
end
