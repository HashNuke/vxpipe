defmodule Vxpipe.Console.TestManagedWebCall do
  @moduledoc false
  import ExUnit.Assertions
  import ExUnit.Callbacks
  alias ExWebRTC.PeerConnection
  import Phoenix.ConnTest
  import Plug.Conn

  alias Vxpipe.{CallEngine, Calls}
  alias Vxpipe.Console.Endpoint
  alias Vxpipe.Gateway.{CallAdmission, CallCleanup, CallCleanupSupervisor}
  alias Vxpipe.Gateway.HTTP.Mount
  alias Vxpipe.Gateway.TestManagedWebPeer

  alias Vxpipe.Persistence.{
    AccessKeyStore,
    ArchiveStore,
    FlowStore,
    CallStore,
    CredentialStore,
    Repo
  }

  def configure(extra \\ []) do
    if is_nil(Process.whereis(Repo)), do: start_supervised!(Repo)
    sandbox = Ecto.Adapters.SQL.Sandbox.start_owner!(Repo, shared: true)
    mount = Endpoint.config(:gateway_mount)

    on_exit(fn ->
      Phoenix.Config.put(Endpoint, :gateway_mount, mount)
      Ecto.Adapters.SQL.Sandbox.stop_owner(sandbox)
    end)

    options = [
      credential_repository: {CredentialStore, Repo},
      access_key_repository: {AccessKeyStore, Repo},
      flow_repository: {FlowStore, Repo},
      call_repository: {CallStore, Repo},
      archive_repository: {ArchiveStore, Repo},
      registries: %{host_tools: %{}},
      publication_enabled: false
    ]

    options = Keyword.merge(options, extra)

    archive = [
      enabled: true,
      writer: {Vxpipe.Persistence.EctoStorage, options},
      maximum_pending_facts: 256,
      retry_delay_ms: 25,
      drain_timeout_ms: 5_000,
      source_policy: %{"revision" => 0}
    ]

    configured = Keyword.merge(options, managed_cleanup: true, archive: archive)

    Phoenix.Config.put(
      Endpoint,
      :gateway_mount,
      Mount.init(call_admission: [enabled: true, backend: {CallAdmission, configured}])
    )

    configured
  end

  def start_call(c) do
    created =
      request(c.secret, :post, "/api/tenants/#{c.tenant}/flows/#{c.spec}/calls", %{})
      |> json_response(201)

    id = created["call"]["id"]
    base = "/api/tenants/#{c.tenant}/calls/#{id}"
    token = request(c.secret, :post, base <> "/join-tokens", %{}) |> json_response(201)

    admitted =
      request(
        token["join_token"]["token"],
        :post,
        base <> "/participants/#{token["participant_key"]}/sessions",
        %{}
      )
      |> json_response(201)

    session_id = admitted["session"]["session_id"]
    [{session, _}] = Registry.lookup(Vxpipe.Gateway.SessionRegistry, session_id)
    {:ok, call} = Calls.fetch_call(c.tenant, id, c.options)
    assert call.state == :running and call.gateway_cleanup_required

    binding = %{
      tenant_key: c.tenant,
      call_id: id,
      room_id: call.room_id,
      incarnation_id: call.incarnation_id
    }

    assert {:ok, tracker} = CallCleanupSupervisor.lookup(binding)
    assert %{resources: %{^session => %{kind: :session}}} = CallCleanup.snapshot(tracker)

    on_exit(fn ->
      CallEngine.end_call(c.tenant, call.room_id, call.incarnation_id)

      case CallCleanupSupervisor.lookup(binding) do
        {:ok, owner} -> DynamicSupervisor.terminate_child(CallCleanupSupervisor, owner)
        _ -> :ok
      end
    end)

    %{
      call: call,
      base: base,
      session: session,
      session_id: session_id,
      tracker: tracker,
      binding: binding
    }
  end

  def connect(session_id, options \\ []) do
    peer = start_supervised!({TestManagedWebPeer, controlling_process: self()})

    channel =
      if Keyword.get(options, :chat, false) do
        {:ok, %{ref: channel}} = PeerConnection.create_data_channel(peer, "chat", ordered: true)
        channel
      end

    offer = TestManagedWebPeer.offer(peer)

    answer =
      request(nil, :post, "/api/rtvi/offer", %{
        sdp: offer,
        type: "offer",
        pc_id: nil,
        restart_pc: false,
        requestData: %{session_id: session_id}
      })
      |> json_response(200)

    :ok = TestManagedWebPeer.answer(peer, answer["sdp"])
    assert_receive {:ex_webrtc, ^peer, {:ice_candidate, candidate}}, 5_000

    response =
      request(nil, :patch, "/api/rtvi/offer", %{
        pc_id: answer["pc_id"],
        candidates: [TestManagedWebPeer.candidate(candidate)]
      })

    assert response.status == 200
    assert_receive {:ex_webrtc, ^peer, {:connection_state_change, :connected}}, 5_000

    if channel do
      assert_receive {:ex_webrtc, ^peer, {:data_channel_state_change, ^channel, :open}}, 5_000
      {peer, channel}
    else
      peer
    end
  end

  def request(secret, method, path, body) do
    conn = build_conn() |> put_req_header("content-type", "application/json")
    conn = if secret, do: put_req_header(conn, "authorization", "Bearer " <> secret), else: conn
    dispatch(conn, Endpoint, method, "https://localhost" <> path, JSON.encode!(body))
  end
end
