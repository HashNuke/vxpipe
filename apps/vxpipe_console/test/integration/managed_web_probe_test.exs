defmodule Vxpipe.Console.Integration.ManagedWebProbeTest do
  use ExUnit.Case, async: false
  import Vxpipe.Console.TestManagedWebCall
  import Plug.Conn
  alias ExWebRTC.{MediaStreamTrack, PeerConnection}
  alias Vxpipe.Calls
  alias Vxpipe.Console.Endpoint
  alias Vxpipe.Gateway.{CallAdmission, Probe}
  alias Vxpipe.Gateway.Telephony.ConfiguredService
  alias Vxpipe.Gateway.Telephony.SIP.Incoming

  alias Vxpipe.Persistence.{
    CredentialKeyring,
    ProviderCredentialStore,
    Repo,
    TelephonyServiceStore
  }

  @moduletag :integration
  @moduletag capture_log: true

  setup tags do
    {:ok, keyring} = CredentialKeyring.new("probe", %{"probe" => :crypto.strong_rand_bytes(32)})
    context = [repo: Repo, keyring: keyring]

    options =
      configure(
        provider_credential_repository: {ProviderCredentialStore, context},
        telephony_service_repository: {TelephonyServiceStore, context},
        sip_server_allowed?: fn _, _ -> true end
      )

    {:ok, tenant, key} = Calls.bootstrap_tenant("Probe", [:calls], options)
    {:ok, principal} = Calls.authenticate(tenant.key, key.secret, :calls, options)

    source =
      if tags[:recording],
        do: Map.put(source(), :media_policy, %{record_audio: true}),
        else: source()

    {:ok, draft} = Calls.save_flow(tenant.key, source, options)
    {:ok, flow} = Calls.publish_flow(tenant.key, draft.flow_id, 1, options)
    [route] = flow.routes

    profile = %{
      "tenant" => tenant.key,
      "api_key_id" => principal.api_key_id,
      "participant" => route.key,
      "flow_id" => flow.flow_id,
      "revision" => 1,
      "voice_id" => "library",
      "transcription" => true,
      "recording" => false
    }

    old = Application.get_env(:vxpipe_gateway, :qa_profiles, %{})
    name = "library-#{System.unique_integer([:positive])}"
    Application.put_env(:vxpipe_gateway, :qa_profiles, %{name => profile})
    on_exit(fn -> Application.put_env(:vxpipe_gateway, :qa_profiles, old) end)
    base = "/api/tenants/#{tenant.key}"
    input = %{diagnostics: %{profile: name, revision: 1, request_id: "fixture-request"}}

    [
      options: options,
      profile: profile,
      actor: principal,
      route: route.key,
      base: base,
      secret: key.secret,
      prepare: "#{base}/participants/#{route.key}/calls",
      input: input
    ]
  end

  test "opt-in binds a single expiring grant to a tenant, route, principal and actual call", c do
    assert request(c.secret, :post, c.prepare, put_in(c.input, [:diagnostics, :revision], 2)).status ==
             403

    assert request(c.secret, :post, c.prepare, Map.put(c.input, :variables, %{})).status == 400
    created = request(c.secret, :post, c.prepare, c.input)
    assert created.status == 201
    assert ["no-store"] == get_resp_header(created, "cache-control")

    assert %{
             "call" => %{"call_id" => id},
             "join_token" => %{"token" => token},
             "diagnostics" => %{
               "grant" => grant,
               "recording" => false,
               "transcription" => true,
               "revision" => 1
             }
           } =
             JSON.decode!(created.resp_body)

    assert request(c.secret, :post, c.prepare, c.input).status == 409

    assert request(
             c.secret,
             :post,
             c.prepare,
             put_in(c.input, [:diagnostics, :request_id], "second")
           ).status == 409

    path = "#{c.base}/calls/#{id}/diagnostics"
    assert access(c.secret, path, String.duplicate("x", 43)).status == 403
    assert access(c.secret, path <> "/renew", grant, :post).status == 200
    assert access(c.secret, "#{c.base}/calls/wrong/diagnostics", grant).status == 403
    {:ok, foreign, key} = Calls.bootstrap_tenant("Other", [:calls], c.options)

    assert access(key.secret, "/api/tenants/#{foreign.key}/calls/#{id}/diagnostics", grant).status ==
             403

    assert %{"state" => "prepared", "recording" => false} =
             access(c.secret, path, grant) |> body()

    session = "#{c.base}/calls/#{id}/participants/#{c.route}/sessions"
    joined = request(token, :post, session, %{})
    assert joined.status == 201
    assert request(token, :post, session, %{}).status == 409

    assert %{"state" => "running", "call_id" => ^id, "coverage" => _} =
             access(c.secret, path, grant) |> body()

    {:ok, call} = Calls.fetch_call(c.actor.tenant_key, id, c.options)

    {:ok, tracker} =
      Vxpipe.Gateway.CallCleanupSupervisor.lookup(%{
        tenant_key: c.actor.tenant_key,
        call_id: id,
        room_id: call.room_id,
        incarnation_id: call.incarnation_id
      })

    monitor = Process.monitor(tracker)
    ended = request(c.secret, :post, "#{c.base}/calls/#{id}/hangup", %{})
    assert ended.status == 200
    assert_receive {:DOWN, ^monitor, :process, ^tracker, :normal}, 5000
    assert %{"state" => "ended"} = access(c.secret, path, grant) |> body()
    Application.put_env(:vxpipe_gateway, :qa_profiles, %{})
    assert access(c.secret, path, grant).status == 403
  end

  @tag recording: true
  test "the recording grant scopes original Opus evidence and a credential revocation stops the room",
       c do
    profile = Map.put(c.profile, "recording", true)
    Application.put_env(:vxpipe_gateway, :qa_profiles, %{c.input.diagnostics.profile => profile})
    result = request(c.secret, :post, c.prepare, c.input)
    assert result.status == 201

    %{
      "call" => %{"call_id" => id},
      "join_token" => %{"token" => token},
      "diagnostics" => %{"grant" => grant, "recording" => true}
    } = JSON.decode!(result.resp_body)

    joined = request(token, :post, "#{c.base}/calls/#{id}/participants/#{c.route}/sessions", %{})
    assert joined.status == 201
    session = JSON.decode!(joined.resp_body)["session"]["session_id"]
    peer = connect(session)
    [%{sender: sender}] = PeerConnection.get_transceivers(peer)
    track = MediaStreamTrack.new(:audio)
    :ok = PeerConnection.replace_track(peer, sender.id, track)

    for sequence <- [100, 101, 102] do
      packet =
        ExRTP.Packet.new(<<0xF8, 0xFF, 0xFE>>,
          sequence_number: sequence,
          timestamp: sequence * 960,
          payload_type: 111
        )

      :ok = PeerConnection.send_rtp(peer, track.id, packet)
    end

    path = "#{c.base}/calls/#{id}/diagnostics"
    read = fn -> access(c.secret, path, grant) |> body() end
    observed = await_evidence(read, 80)
    assert observed["recording"]
    assert Enum.any?(observed["audio_quality"], &(&1["received"] == 3))
    ingress = Enum.find(observed["evidence"]["stages"], &(&1["stage"] == "caller_rtp"))
    assert length(ingress["windows"]) == 3
    assert Enum.all?(ingress["windows"], &(&1["data_b64"] == Base.encode64(<<0xF8, 0xFF, 0xFE>>)))

    {:ok, call} = Calls.fetch_call(c.actor.tenant_key, id, c.options)

    {:ok, tracker} =
      Vxpipe.Gateway.CallCleanupSupervisor.lookup(%{
        tenant_key: c.actor.tenant_key,
        call_id: id,
        room_id: call.room_id,
        incarnation_id: call.incarnation_id
      })

    monitor = Process.monitor(tracker)
    assert {:ok, _} = Calls.revoke_api_key(c.actor.tenant_key, c.actor.api_key_id, c.options)
    assert access(c.secret, path, grant).status == 403
    assert_receive {:DOWN, ^monitor, :process, ^tracker, :normal}, 6000
    assert {:ok, %{state: :ended}} = Calls.fetch_call(c.actor.tenant_key, id, c.options)
  end

  defp await_evidence(read, remaining) do
    result = read.()

    if remaining == 0 or Enum.any?(result["audio_quality"] || [], &(&1["received"] == 3)) do
      result
    else
      receive do
      after
        60 -> await_evidence(read, remaining - 1)
      end
    end
  end

  test "an expired reservation cannot be joined, renewed or retrieved", c do
    profile = Map.put(c.profile, "lease_ms", 1000)
    Application.put_env(:vxpipe_gateway, :qa_profiles, %{c.input.diagnostics.profile => profile})
    result = request(c.secret, :post, c.prepare, c.input)
    assert result.status == 201

    %{
      "call" => %{"call_id" => id},
      "join_token" => %{"token" => token},
      "diagnostics" => %{"grant" => grant}
    } = JSON.decode!(result.resp_body)

    [{run, _}] = Registry.lookup(Probe.Registry, {:call, c.actor.tenant_key, id})
    ref = Process.monitor(run)
    assert_receive {:DOWN, ^ref, :process, ^run, :normal}, 4000
    assert access(c.secret, "#{c.base}/calls/#{id}/diagnostics/renew", grant, :post).status == 403
    assert access(c.secret, "#{c.base}/calls/#{id}/diagnostics", grant).status == 403
    denied = request(token, :post, "#{c.base}/calls/#{id}/participants/#{c.route}/sessions", %{})
    assert denied.status in [403, 409]
  end

  test "staff probe reserves only the authorized account and registered extension", c do
    attrs = %{
      "name" => "Library",
      "server" => "pbx.example.test",
      "port" => 5061,
      "username" => "qa",
      "extension" => "2001",
      "password" => "fixture-only"
    }

    tenant = c.actor.tenant_key
    {:ok, account} = Calls.SIPAccounts.save(tenant, attrs, c.options)

    entry = %{
      service: account.service,
      connection_type: "sip",
      sip_credential_id: account.id,
      mode: "receive",
      admission: "start_call"
    }

    staff = %{
      type: "human",
      connection: %{entry | mode: "dial", admission: "transfer"} |> Map.put(:number, "1002")
    }

    flow =
      source()
      |> Map.put(:name, "Staff")
      |> put_in([:incoming_call], %{
        caller: "caller",
        handled_by: "staff",
        phone_handler: %{fallback: "backup"}
      })
      |> put_in([:participants], %{
        "caller" => %{type: "human", connection: entry},
        "staff" => staff,
        "backup" => put_in(staff.connection.number, "1003")
      })

    assert {:ok, draft} = Calls.save_flow(tenant, flow, c.options)
    assert {:ok, _} = Calls.publish_flow(tenant, draft.flow_id, 1, c.options)

    targets =
      for extension <- ["1002", "1003"], do: %{"account" => account.id, "extension" => extension}

    profile =
      Map.merge(c.profile, %{
        "transport" => "sip",
        "participant" => account.id,
        "flow_id" => draft.flow_id,
        "sip_extension" => "2001",
        "sip_transfers" => targets,
        "sip_phone_entry" => targets
      })

    name = c.input.diagnostics.profile
    path = "#{c.base}/participants/#{account.id}/calls"
    input = put_in(c.input, [:diagnostics, :transport], "sip")

    for denied <- [Map.delete(profile, "sip_phone_entry"), %{profile | "sip_extension" => "2002"}] do
      Application.put_env(:vxpipe_gateway, :qa_profiles, %{name => denied})
      assert request(c.secret, :post, path, input).status == 403
    end

    Application.put_env(:vxpipe_gateway, :qa_profiles, %{name => profile})
    plan = consume_reservation(c, path, input, account)
    scope = Vxpipe.CallEngine.Diagnostics.ProbePolicy.prepare(plan)
    assert scope.agents == []
    assert scope.scope.agent_id == nil

    assert scope.scope.staff_ids ==
             Enum.map(["staff", "backup"], &plan.participants[&1].participant_id)
  end

  test "only the designated Asterisk account and nonce may consume an approved SIP reservation",
       c do
    attrs = %{
      "name" => "Library",
      "server" => "pbx.example.test",
      "port" => 5061,
      "username" => "qa",
      "extension" => "2001",
      "password" => "fixture-only"
    }

    tenant = c.actor.tenant_key
    {:ok, account} = Calls.SIPAccounts.save(tenant, attrs, c.options)

    entry = %{
      service: account.service,
      connection_type: "sip",
      sip_credential_id: account.id,
      mode: "receive",
      admission: "start_call"
    }

    staff = %{
      type: "human",
      connection: %{entry | mode: "dial", admission: "transfer"} |> Map.put(:number, "1002")
    }

    flow =
      source()
      |> Map.put(:name, "Library")
      |> put_in([:participants, "caller", :connection], entry)
      |> put_in([:participants, "assistant", :transfers], ["reception"])
      |> put_in([:participants, "reception"], %{
        source().participants["assistant"]
        | transfers: ["staff"]
      })
      |> put_in([:participants, "unused"], source().participants["assistant"])
      |> put_in([:participants, "staff"], staff)

    {:ok, draft} = Calls.save_flow(tenant, flow, c.options)
    {:ok, _} = Calls.publish_flow(tenant, draft.flow_id, 1, c.options)

    profile =
      Map.merge(c.profile, %{
        "transport" => "sip",
        "participant" => account.id,
        "flow_id" => draft.flow_id,
        "sip_extension" => "2001",
        "sip_transfers" => [%{"account" => account.id, "extension" => "1002"}]
      })

    name = c.input.diagnostics.profile
    path = "#{c.base}/participants/#{account.id}/calls"
    input = put_in(c.input, [:diagnostics, :transport], "sip")

    Application.put_env(:vxpipe_gateway, :qa_profiles, %{
      name => Map.delete(profile, "sip_transfers")
    })

    assert request(c.secret, :post, path, input).status == 403
    Application.put_env(:vxpipe_gateway, :qa_profiles, %{name => profile})
    plan = consume_reservation(c, path, input, account)
    participants = plan.participants

    assert participants["assistant"].tools["transfer"].transfer.targets["reception"].participant_id ==
             participants["reception"].participant_id

    assert participants["reception"].tools["transfer"].transfer.targets["staff"].participant_id ==
             participants["staff"].participant_id

    unapproved = %{participants["unused"] | tools: %{"unsafe" => %{type: :host}}}
    changed = %{plan | participants: Map.put(participants, "unused", unapproved)}

    assert {:error, :probe_denied} =
             Calls.ProbePolicy.check(c.actor, account.id, changed, profile)
  end

  defp consume_reservation(c, path, input, account) do
    tenant = c.actor.tenant_key
    created = request(c.secret, :post, path, input)
    assert created.status == 201
    response = JSON.decode!(created.resp_body)
    refute Map.has_key?(response, "join_token")

    assert %{
             "call" => %{"call_id" => id},
             "diagnostics" => %{"sip_nonce" => nonce, "grant" => grant}
           } = response

    event = %Vxpipe.CallEngine.Telephony.Event{
      kind: :incoming,
      provider: :asterisk,
      provider_call_control_id: nil,
      provider_connection_id: account.id,
      connection_type: "sip",
      remote_attempt_id: "approved-" <> id,
      occurred_at: DateTime.utc_now(),
      from: "1001",
      to: "untrusted"
    }

    assert {:error, :probe_denied} =
             Probe.Run.incoming(tenant, account.service, event, "bad", c.options)

    assert {:error, :probe_denied} =
             Probe.Run.incoming(
               tenant,
               account.service,
               %{event | provider_connection_id: "another"},
               nonce,
               c.options
             )

    {:ok, service} =
      ConfiguredService.new(
        provider: :asterisk,
        connection_type: :sip,
        provider_connection_id: account.id,
        id: account.service,
        scope: {:tenant, tenant},
        ingress_key: "local"
      )

    assert {:error, :unknown_sip_invitation} =
             CallAdmission.claim_incoming(c.options, service.identity, event)

    config = %{service: service, ingress: {__MODULE__, {self(), c.options}}}
    incoming = %Incoming{from: "1001", to: "2001", diagnostic: {:ok, nonce}}
    assert {:ok, _task} = Incoming.admit(config, incoming, event.remote_attempt_id)
    assert_receive {:incoming, {:ok, claim}}, 5000
    assert claim.call.id == id
    assert claim.call.plan.diagnostic

    assert {:error, :probe_denied} =
             Probe.Run.incoming(tenant, account.service, event, nonce, c.options)

    Application.put_env(:vxpipe_gateway, :qa_profiles, %{})
    assert access(c.secret, "#{c.base}/calls/#{id}/diagnostics", grant).status == 403
    claim.call.plan
  end

  test "a platform key requires its own approved identity and a lost run owner ends the exact call",
       c do
    grants = Vxpipe.Identity.Permission.builtin_grants(:superadmin)

    operator = %Vxpipe.Identity.Principal{
      user_public_id: "fixture",
      session_public_id: "fixture",
      account_kind: :superadmin,
      grants: grants,
      assigned_tenants: %{},
      all_tenant_actions: grants
    }

    {:ok, %{secret: secret}} =
      Calls.ApiKeyManagement.create(operator, "Diagnostics", "platform", nil, c.options)

    {:ok, principal} = Calls.authenticate(c.actor.tenant_key, secret, :calls, c.options)
    assert request(secret, :post, c.prepare, c.input).status == 403
    profile = Map.put(c.profile, "api_key_id", principal.api_key_id)
    Application.put_env(:vxpipe_gateway, :qa_profiles, %{c.input.diagnostics.profile => profile})
    result = request(secret, :post, c.prepare, c.input)
    assert result.status == 201

    %{
      "call" => %{"call_id" => id},
      "join_token" => %{"token" => token},
      "diagnostics" => %{"grant" => grant}
    } = JSON.decode!(result.resp_body)

    joined = request(token, :post, "#{c.base}/calls/#{id}/participants/#{c.route}/sessions", %{})
    assert joined.status == 201
    path = "#{c.base}/calls/#{id}/diagnostics"
    assert access(secret, path, grant).status == 200
    assert access(c.secret, path, grant).status == 403
    {:ok, call} = Calls.fetch_call(c.actor.tenant_key, id, c.options)

    {:ok, tracker} =
      Vxpipe.Gateway.CallCleanupSupervisor.lookup(%{
        tenant_key: c.actor.tenant_key,
        call_id: id,
        room_id: call.room_id,
        incarnation_id: call.incarnation_id
      })

    monitor = Process.monitor(tracker)
    [{run, _}] = Registry.lookup(Probe.Registry, {:call, c.actor.tenant_key, id})
    Process.exit(run, :kill)
    assert_receive {:DOWN, ^monitor, :process, ^tracker, :normal}, 6000
    assert {:ok, %{state: :ended}} = Calls.fetch_call(c.actor.tenant_key, id, c.options)
    assert access(secret, path, grant).status == 403
  end

  def handle_event({owner, options}, service, event, _) do
    send(owner, {:incoming, CallAdmission.claim_incoming(options, service.identity, event)})
    :ok
  end

  defp body(conn) do
    assert conn.status == 200
    JSON.decode!(conn.resp_body)
  end

  defp access(secret, path, grant, method \\ :get) do
    Phoenix.ConnTest.build_conn()
    |> put_req_header("content-type", "application/json")
    |> put_req_header("authorization", "Bearer " <> secret)
    |> put_req_header("x-vxpipe-probe-grant", grant)
    |> Phoenix.ConnTest.dispatch(Endpoint, method, "https://localhost" <> path, "{}")
  end

  defp source do
    %{
      schema_version: "20261128.01",
      name: "Diagnostic",
      incoming_call: %{caller: "caller", handled_by: "assistant"},
      defaults: %{
        model_type: "llm",
        capabilities: %{
          model_inference: %{provider: "fixture", model: "test"},
          text_to_speech: %{provider: "morse", model: "morse"},
          speech_to_text: %{provider: "morse", model: "morse"}
        }
      },
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "assistant" => %{
          type: "agent",
          prompt: "Help the caller.",
          first_message: %{mode: "wait_for_input"},
          tools: %{},
          transfers: []
        }
      }
    }
  end
end
