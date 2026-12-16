defmodule Vxpipe.Console.Integration.DataRequestFlowTest do
  use ExUnit.Case, async: false
  import Vxpipe.Console.TestManagedWebCall
  alias ExWebRTC.PeerConnection
  alias Vxpipe.{Calls, CallEngine}
  alias Vxpipe.AgentRuntime.{ModelResponse, ToolCall}
  alias Vxpipe.Console.{CallInspectionQuery, CallInspectionPresenter, CallsInspectionBackend}
  alias Vxpipe.Examples.DataRequestReceiver, as: Receiver

  alias Vxpipe.Persistence.{
    CredentialKeyring,
    DataDestinationStore,
    DataRequestStore,
    VariableGrants,
    Repo
  }

  @moduletag :integration
  @moduletag capture_log: true
  @url "https://example.com/crm"
  @fields %{
    "crm_info" => ["acquired", "customer_id"],
    "customer" => ["name", "tier", "marketing_opt_in"]
  }
  @values %{
    "crm_info" => %{"acquired" => true, "customer_id" => "C42"},
    "customer" => %{"name" => "Sam", "tier" => "gold", "marketing_opt_in" => false}
  }

  setup do
    {:ok, keyring} = CredentialKeyring.new("local", %{"local" => :crypto.strong_rand_bytes(32)})
    store = [repo: Repo, keyring: keyring]

    options =
      configure(
        usage_repository: {Vxpipe.Persistence.UsageStore, Repo},
        data_destination_repository: {DataDestinationStore, store},
        data_request_repository: {DataRequestStore, Repo},
        variable_grant_repository: {VariableGrants, Repo}
      )

    api = serve(:api, Vxpipe.Console.Endpoint)
    {:ok, tenant, key} = Calls.bootstrap_tenant("Local CRM", [:calls], options)
    {:ok, other, _} = Calls.bootstrap_tenant("Other CRM", [:calls], options)
    {:ok, issued} = DataDestinationStore.create(store, tenant.key, @url, @fields)
    {:ok, foreign} = DataDestinationStore.create(store, other.key, @url, @fields)
    {:ok, pin} = DataDestinationStore.resolve(store, tenant.key, @url)
    {:ok, draft} = Calls.save_flow(tenant.key, source(), options)
    assert draft.validation_errors == []
    {:ok, published} = Calls.publish_flow(tenant.key, draft.flow_id, draft.revision, options)

    owner = self()

    configure_engine(options, fn {93, 184, 216, 34},
                                 %URI{host: "example.com"},
                                 "/crm",
                                 headers,
                                 raw,
                                 _deadline ->
      send(owner, {:delivery, self(), headers, raw})

      receive do
        {:deliver, receiver} ->
          {:ok, response} =
            Req.post(receiver <> "/crm", headers: headers, body: raw, retry: false)

          send(owner, {:ack, response.status})
          {:ok, response.status}
      after
        4_000 -> {:error, :timeout}
      end
    end)

    %{
      tenant: tenant.key,
      secret: key.secret,
      spec: published.flow_id,
      api: api,
      options: options,
      issued: issued,
      foreign: foreign,
      pin: pin,
      store: store
    }
  end

  test "a managed web call delivers only the pinned view and accepts one early response from its own tenant",
       c do
    receiver = receiver(c, c.issued)
    options = Keyword.put(c.options, :flow_id, c.spec)
    {:ok, _} = Calls.save_flow(c.tenant, Map.put(source(), "name", "Unpublished"), options)
    {:ok, draft} = Calls.save_flow(c.tenant, Map.put(source(), "name", "CRM published"), options)
    assert draft.revision == 3
    {:ok, _} = Calls.publish_flow(c.tenant, c.spec, draft.revision, options)
    active = start_call(c)
    {:ok, _} = Calls.publish_flow(c.tenant, c.spec, 1, options)
    {speaker, worker, _headers, raw} = lookup(active)
    body = JSON.decode!(raw)
    id = body["request_id"]
    assert {:ok, %{target: target, receipt: nil}} = DataRequestStore.fetch(Repo, c.pin, id)
    assert target.participant_key == "intake"
    assert target.incarnation_id == active.call.incarnation_id
    assert target.room_id == active.call.room_id
    assert is_binary(target.activation_id)
    assert body["tenant"] == c.tenant
    assert body["call_id"] == active.call.id

    assert body["flow"] == %{
             "flow_id" => c.spec,
             "name" => "CRM published",
             "published_version" => 2
           }

    assert body["agent"] == %{"participant_id" => target.participant_id}
    assert body["caller"]["messages"] == ["Please check"]
    assert Enum.sort(Map.keys(body["caller"])) == ["messages", "participant_id"]

    assert Enum.sort(Map.keys(body)) ==
             ~w(agent call_id caller expires_at flow request_id tenant variables)

    assert {:ok, expiry, _} = DateTime.from_iso8601(body["expires_at"])
    assert DateTime.diff(expiry, DateTime.utc_now()) in 110..120

    assert body["variables"] == %{
             "crm_info" => %{"value" => %{"acquired" => nil}, "revision" => 0},
             "customer" => %{"value" => nil, "revision" => 0}
           }

    assert callback(c, id, c.foreign).status == 404

    for invalid <- [
          Map.delete(@values, "crm_info"),
          put_in(@values, ["crm_info", "acquired"], nil),
          put_in(@values, ["crm_info", "acquired"], "yes"),
          put_in(@values, ["customer", "name"], false)
        ] do
      assert callback(c, id, c.issued, invalid).status == 422
    end

    assert callback(c, id, c.issued, put_in(@values, ["customer", "unknown"], "value")).status ==
             403

    assert {:ok, %{receipt: nil, digest: nil}} = DataRequestStore.fetch(Repo, c.pin, id)
    send(worker, {:deliver, receiver})
    assert_receive {:ack, 204}, 3_000
    assert {:ok, %{receipt: receipt}} = DataRequestStore.fetch(Repo, c.pin, id)

    assert %{global_revision: 1, queued_at: nil, committed_at: %DateTime{}, success: true} =
             receipt

    assert %{status: 202, body: pending} = callback(c, id, c.issued)

    assert %{
             "global_revision" => 1,
             "success" => true,
             "queued_at" => nil,
             "superseded_at" => nil
           } = pending

    assert pending["committed_at"] == DateTime.to_iso8601(receipt.committed_at)
    assert pending["event_id"] == receipt.event_id

    assert callback(c, id, c.issued, put_in(@values, ["crm_info", "acquired"], false)).status ==
             409

    assert callback(c, id, c.issued, put_in(@values, ["customer", "tier"], "silver")).status ==
             409

    resume(speaker, target.participant_id, id)
    assert %{status: 200, body: queued} = callback(c, id, c.issued)
    assert is_binary(queued["queued_at"])
    assert Map.put(queued, "queued_at", nil) == pending
    refute_received {:test_agent_runtime_stream, _, _}
    assert %{status: 200, body: ^queued} = callback(c, id, c.issued)
    finish(c, active)
    assert callback(c, id, c.issued).status == 410
  end

  test "an old callback credential triggers HTTP redelivery under the rotated signing keys", c do
    old_receiver = receiver(c, c.issued)
    active = start_call(c)
    {speaker, worker, headers, raw} = lookup(active)
    id = JSON.decode!(raw)["request_id"]
    assert header(headers, "webhook-id") == id
    assert [first] = String.split(header(headers, "webhook-signature"))
    assert String.starts_with?(first, "v1,")
    {:ok, rotated} = DataDestinationStore.rotate(c.store, c.tenant, c.pin.id)
    assert callback(c, id, c.issued).status == 401
    send(worker, {:deliver, old_receiver})
    assert_receive {:ack, 503}, 3_000
    assert {:ok, %{receipt: nil}} = DataRequestStore.fetch(Repo, c.pin, id)

    receiver = receiver(c, rotated, :rotated)
    assert_receive {:delivery, ^worker, next, ^raw}, 3_000
    assert header(next, "webhook-id") == id

    assert String.to_integer(header(next, "webhook-timestamp")) >
             String.to_integer(header(headers, "webhook-timestamp"))

    assert [_, _] = String.split(header(next, "webhook-signature"))
    # The previous verifier still authenticates during overlap. The rotated
    # callback credential is required independently of signature validity.
    assert {:ok, %{status: 503}} =
             Req.post(old_receiver <> "/crm", headers: next, body: raw, retry: false)

    assert {:ok, %{status: 400}} =
             Req.post(receiver <> "/crm", headers: next, body: raw <> " ", retry: false)

    {:ok, old} =
      Calls.DataRequestSignature.headers(
        id,
        raw,
        [rotated.signing_key],
        System.system_time(:second) - 301
      )

    assert {:ok, %{status: 400}} =
             Req.post(receiver <> "/crm", headers: old, body: raw, retry: false)

    assert {:ok, %{receipt: nil}} = DataRequestStore.fetch(Repo, c.pin, id)
    send(worker, {:deliver, receiver})
    assert_receive {:ack, 204}, 3_000

    assert {:ok, %{receipt: %{global_revision: 1}, target: target}} =
             DataRequestStore.fetch(Repo, c.pin, id)

    resume(speaker, target.participant_id, id)
    assert :ok = DataDestinationStore.retire_previous(c.store, c.tenant, c.pin.id)
    assert %{status: 200, body: %{"global_revision" => 1}} = callback(c, id, rotated)
    finish(c, active)
    refute_received {:test_agent_runtime_stream, _, _}
    refute_received {:delivery, _, _, _}
  end

  test "a live callback and silent API edit retain exact, separate setter links after hangup",
       c do
    receiver = receiver(c, c.issued)
    active = start_call(c)
    {:ok, principal} = Calls.authenticate_api_key(c.secret, c.options)
    {speaker, worker, _, raw} = lookup(active)
    id = JSON.decode!(raw)["request_id"]
    {:ok, %{target: target}} = DataRequestStore.fetch(Repo, c.pin, id)
    send(worker, {:deliver, receiver})
    assert_receive {:ack, 204}, 3_000
    assert %{status: 202, body: pending} = callback(c, id, c.issued)
    response = pending["event_id"]
    resume(speaker, target.participant_id, id)
    assert %{status: 200, body: %{"event_id" => ^response}} = callback(c, id, c.issued)

    fields = %{"customer" => %{"tier" => "silver"}}
    assert patch(c, active, fields).status == 403

    assert :ok =
             VariableGrants.replace(Repo, c.tenant, principal.api_key_id, c.spec, %{
               "customer" => ["tier"]
             })

    assert patch(c, active, fields, "?live=1").status == 422
    assert patch(c, active, @values).status == 403
    assert %{status: 200, body: edit} = patch(c, active, fields)
    assert edit["global_revision"] == 2
    assert is_binary(edit["committed_at"])
    refute Map.has_key?(edit, "queued_at")
    refute Map.has_key?(edit, "superseded_at")
    api = edit["event_id"]
    assert is_binary(api) and api != response
    assert %{status: 200, body: ^edit} = patch(c, active, fields)
    assert patch(c, active, %{"customer" => %{"tier" => "gold"}}).status == 409
    assert :ok = VariableGrants.replace(Repo, c.tenant, principal.api_key_id, c.spec, %{})
    assert patch(c, active, fields).status == 403

    assert {:ok, live} = Calls.inspect_live_call(principal, active.call.id, c.options)
    assert live.live_variable_revision == 2

    assert [
             %{event_id: ^api, request_id: nil, variable_source: :api, variable_revision: 2},
             %{
               event_id: ^response,
               request_id: ^id,
               variable_source: :data_request,
               success: true,
               variable_revision: 1
             },
             %{variable_revision: 0}
           ] = Enum.filter(live.timeline, &(&1.kind == :variable_snapshot))

    running = details(c, active, principal, 2)
    assert running["call"]["state"] == "running"
    assert_setters(running, response, api)
    refute_receive {:test_agent_runtime_stream, _, _}, 150
    finish(c, active)
    ended = details(c, active, principal, 2)
    assert ended["call"]["state"] == "ended"
    assert_setters(ended, response, api)
    assert ended["variables"] == running["variables"]
  end

  defp patch(c, active, fields, query \\ "") do
    {:ok, response} =
      Req.patch(c.api <> active.base <> "/variables" <> query,
        headers: [{"authorization", "Bearer " <> c.secret}, {"idempotency-key", "edit"}],
        json: %{variables: fields},
        retry: false
      )

    Map.take(response, [:status, :body])
  end

  defp details(c, active, principal, revision) do
    options =
      Keyword.merge(c.options,
        inspection_repository: {Vxpipe.Persistence.InspectionStore, Repo},
        artifact_repository: {Vxpipe.Persistence.ArtifactStore, Repo}
      )

    fetch = fn ->
      CallInspectionQuery.run(principal, active.call.id,
        backend: {CallsInspectionBackend, options}
      )
    end

    await_revision(fetch, revision, System.monotonic_time(:millisecond) + 3_000)
  end

  defp await_revision(fetch, revision, deadline) do
    assert {:ok, result} = fetch.()

    case result.history.variable_snapshots.latest do
      %{global_revision: ^revision} ->
        CallInspectionPresenter.present(result)

      _ ->
        assert System.monotonic_time(:millisecond) < deadline,
               "archive did not reach revision #{revision}"

        receive do
        after
          20 -> await_revision(fetch, revision, deadline)
        end
    end
  end

  defp assert_setters(details, response, api) do
    assert [
             %{
               "id" => original,
               "value" => %{
                 "variable_update" => %{
                   "event_id" => ^response,
                   "source" => "data_request",
                   "success" => true
                 }
               }
             },
             %{
               "id" => later,
               "value" => %{"variable_update" => %{"event_id" => ^api, "source" => "api"}}
             }
           ] =
             Enum.filter(
               details["timeline"],
               &(&1["value"]["event_kind"] == "call_variables_updated")
             )

    refute original == later
    sections = details["variables"]["value"]["sections"]

    for {section, name, event, item} <- [
          {"crm_info", "acquired", response, original},
          {"crm_info", "customer_id", response, original},
          {"customer", "name", response, original},
          {"customer", "marketing_opt_in", response, original},
          {"customer", "tier", api, later}
        ] do
      assert %{"last_setter" => %{"event_id" => ^event, "conversation_item_id" => ^item}} =
               Enum.find(sections[section]["properties"], &(&1["path"] == [name]))
    end
  end

  defp header(headers, name), do: Map.fetch!(Map.new(headers), name)

  defp configure_engine(options, transport) do
    original = Application.fetch_env!(:vxpipe_call_engine, CallEngine.Application)

    settings =
      original
      |> Keyword.update!(
        :agent_runtime,
        &Keyword.put(&1, :fixture, {CallEngine.TestAgentRuntimeModelProvider, [owner: self()]})
      )
      |> Keyword.put(:data_request_source, {Calls.DataDestinations, options})
      |> Keyword.put(:data_request_webhook,
        resolver: fn "example.com" -> {:ok, [{93, 184, 216, 34}]} end,
        transport: transport
      )

    Application.put_env(:vxpipe_call_engine, CallEngine.Application, settings)
    on_exit(fn -> Application.put_env(:vxpipe_call_engine, CallEngine.Application, original) end)
  end

  defp serve(id, plug) do
    server =
      start_supervised!({Bandit, plug: plug, ip: {127, 0, 0, 1}, port: 0, startup_log: false},
        id: id
      )

    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    "http://127.0.0.1:#{port}"
  end

  defp receiver(c, issued, name \\ :receiver) do
    seen = start_supervised!({Agent, fn -> %{} end}, id: {:seen, name})

    config =
      Receiver.init(
        tenant: c.tenant,
        signing_keys: [issued.signing_key],
        callback_token: issued.callback_token,
        origin: c.api,
        seen: seen
      )

    serve(name, {Receiver, config})
  end

  defp callback(c, id, issued, values \\ @values) do
    {:ok, response} =
      Req.post(c.api <> "/api/data-requests/" <> id,
        headers: [{"authorization", "Bearer " <> issued.callback_token}],
        json: %{variables: values},
        retry: false
      )

    Map.take(response, [:status, :body])
  end

  defp lookup(active) do
    {peer, channel} = connect(active.session_id, chat: true)

    send_rtvi(peer, channel, "client-ready", %{
      version: "2.1.0",
      about: %{library: "@pipecat-ai/client-js", library_version: "1.13.0"}
    })

    await_ready(peer, channel, System.monotonic_time(:millisecond) + 5_000)

    send_rtvi(peer, channel, "send-text", %{
      content: "Please check",
      options: %{run_immediately: true, audio_response: true}
    })

    assert_receive {:test_agent_runtime_stream, model, _}, 5_000
    {:ok, tool} = ToolCall.new(id: "lookup", name: "data_request", arguments: %{})
    {:ok, response} = ModelResponse.new(text: "", tool_calls: [tool])
    send(model, {:test_agent_runtime_response, {:ok, response}})
    assert_receive {:test_agent_runtime_stream, speaker, request}, 5_000
    assert List.last(request.messages).content =~ "requested"
    assert_receive {:delivery, worker, headers, raw}, 3_000
    {speaker, worker, headers, raw}
  end

  defp await_ready(peer, channel, deadline) do
    remaining = max(0, deadline - System.monotonic_time(:millisecond))

    receive do
      {:ex_webrtc, ^peer, {:data, ^channel, raw}} ->
        case JSON.decode!(raw)["type"] do
          "bot-ready" -> :ok
          "server-message" -> await_ready(peer, channel, deadline)
          type -> flunk("unexpected RTVI readiness message #{type}")
        end
    after
      remaining -> flunk("RTVI readiness timed out")
    end
  end

  defp send_rtvi(peer, channel, type, data) do
    :ok =
      PeerConnection.send_data(
        peer,
        channel,
        JSON.encode!(%{id: type, label: "rtvi-ai", type: type, data: data})
      )
  end

  defp resume(speaker, participant, id) do
    reply(speaker, participant, "speaker", "OK")
    assert_receive {:test_agent_runtime_stream, model, request}, 8_000

    assert %{
             "event" => "call_variables_updated",
             "data" => %{"request_id" => ^id, "changes" => @values, "success" => true}
           } = JSON.decode!(List.last(request.messages).content)

    reply(model, participant, "listener", nil)
  end

  defp reply(provider, participant, mode, text) do
    envelope = %{
      type: "participant_message",
      participant_id: participant,
      agent_mode: mode,
      message: text
    }

    {:ok, response} = ModelResponse.new(text: JSON.encode!(envelope))
    send(provider, {:test_agent_runtime_response, {:ok, response}})
  end

  defp finish(c, active) do
    monitor = Process.monitor(active.tracker)
    assert request(c.secret, :post, active.base <> "/hangup", %{}).status == 200
    assert_receive {:DOWN, ^monitor, :process, _, :normal}, 5_000
  end

  defp source do
    %{
      "schema_version" => CallEngine.Flow.schema_version(),
      "name" => "CRM",
      "incoming_call" => %{"caller" => "caller", "handled_by" => "intake"},
      "defaults" => %{
        "model_type" => "llm",
        "capabilities" => %{
          "model_inference" => %{"provider" => "fixture", "model" => "test"},
          "speech_to_text" => %{"provider" => "morse", "model" => "morse"},
          "text_to_speech" => %{"provider" => "morse", "model" => "morse"}
        }
      },
      "call_variables" => %{
        "sections" => %{
          "crm_info" => section(%{"acquired" => "boolean", "customer_id" => "string"}),
          "customer" =>
            section(%{"name" => "string", "tier" => "string", "marketing_opt_in" => "boolean"}),
          "internal" => section(%{"private" => "string"})
        }
      },
      "participants" => %{
        "caller" => %{
          "type" => "human",
          "connection" => %{"service" => "web", "mode" => "receive", "admission" => "start_call"}
        },
        "intake" => %{
          "type" => "agent",
          "prompt" => "Help the caller.",
          "first_message" => %{"mode" => "wait_for_input"},
          "variable_permissions" => %{"crm_info" => ["read"], "customer" => ["read"]},
          "tools" => %{
            "data_request" => %{
              "type" => "platform",
              "tool" => "data_request",
              "settings" => %{
                "url" => @url,
                "success_field" => %{"section" => "crm_info", "variable" => "acquired"},
                "export_approved" => true
              }
            }
          },
          "transfers" => []
        }
      }
    }
  end

  defp section(fields),
    do: %{
      "schema" => %{
        "type" => "object",
        "properties" => Map.new(fields, fn {name, type} -> {name, %{"type" => type}} end)
      }
    }
end
