defmodule Vxpipe.Console.TestDataRequestFlow do
  @moduledoc false
  import ExUnit.Callbacks
  import ExUnit.Assertions
  import Vxpipe.Console.TestManagedWebCall
  alias ExWebRTC.PeerConnection
  alias Vxpipe.{Calls, CallEngine}
  alias Vxpipe.AgentRuntime.{ModelResponse, ToolCall}
  alias Vxpipe.Console.{CallInspectionQuery, CallInspectionPresenter, CallsInspectionBackend}
  alias Vxpipe.Examples.DataRequestReceiver, as: Receiver

  alias Vxpipe.Persistence.{
    DataDestinationStore,
    DataRequestStore,
    TenantWebhookKeys,
    VariableGrants,
    Repo
  }

  @url "https://example.com/crm"
  @values %{
    "crm_info" => %{"acquired" => true, "customer_id" => "C42"},
    "customer" => %{"name" => "Sam", "tier" => "gold", "marketing_opt_in" => false}
  }

  def values, do: @values

  def configure_flow(repository \\ {DataRequestStore, Repo}) do
    store = TenantWebhookKeys.configured(Repo)

    options =
      configure(
        usage_repository: {Vxpipe.Persistence.UsageStore, Repo},
        data_destination_repository: {DataDestinationStore, store},
        data_request_repository: repository,
        variable_grant_repository: {VariableGrants, Repo}
      )

    api = serve(:api, Vxpipe.Console.Endpoint)
    {:ok, tenant, key} = Calls.bootstrap_tenant("Local CRM", [:calls], options)
    {:ok, _other, other_key} = Calls.bootstrap_tenant("Other CRM", [:calls], options)

    {:ok, issued} = DataDestinationStore.create(store, tenant.key, @url)
    {:ok, pin} = DataDestinationStore.resolve(store, tenant.key, @url)
    {:ok, draft} = Calls.save_flow(tenant.key, source(), options)
    assert draft.validation_errors == []
    {:ok, published} = Calls.publish_flow(tenant.key, draft.flow_id, draft.revision, options)

    owner = self()
    tokens = start_supervised!({Agent, fn -> %{} end}, id: :response_tokens)

    configure_engine(options, fn {93, 184, 216, 34},
                                 %URI{host: "example.com"},
                                 path,
                                 headers,
                                 raw,
                                 _deadline
                                 when path in ["/crm", "/billing"] ->
      %{"request_id" => id, "response_token" => token} = JSON.decode!(raw)
      Agent.update(tokens, &Map.put_new(&1, id, token))
      send(owner, {:delivery, self(), path, headers, raw})

      receive do
        :acknowledge ->
          {:ok, 204}

        {:deliver, receiver} ->
          {:ok, response} =
            Req.post(receiver <> path, headers: headers, body: raw, retry: false)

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
      tokens: tokens,
      foreign: other_key.secret,
      pin: pin,
      store: store
    }
  end

  def patch(c, active, fields, query \\ "") do
    {:ok, response} =
      Req.patch(c.api <> active.base <> "/variables" <> query,
        headers: [{"authorization", "Bearer " <> c.secret}, {"idempotency-key", "edit"}],
        json: %{variables: fields},
        retry: false
      )

    Map.take(response, [:status, :body])
  end

  def details(c, active, principal, revision) do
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

  def assert_setters(details, response, api) do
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

  def header(headers, name), do: Map.fetch!(Map.new(headers), name)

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

  def unavailable_api, do: serve(:unavailable_api, __MODULE__)
  def init(options), do: options
  def call(conn, _), do: Plug.Conn.send_resp(conn, 503, "")

  defp serve(id, plug) do
    server =
      start_supervised!({Bandit, plug: plug, ip: {127, 0, 0, 1}, port: 0, startup_log: false},
        id: id
      )

    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    "http://127.0.0.1:#{port}"
  end

  def receiver(c, issued, name \\ :receiver) do
    seen = start_supervised!({Agent, fn -> %{} end}, id: {:seen, name})

    config =
      Receiver.init(
        tenant: c.tenant,
        endpoint_id: issued.id,
        public_keys: issued.public_keys,
        origin: c.api,
        seen: seen
      )

    serve(name, {Receiver, config})
  end

  def response_token(c, id),
    do: Agent.get(c.tokens, &Map.get(&1, id, "vxdr_" <> String.duplicate("x", 43)))

  def token_digest(c, id), do: :crypto.hash(:sha256, response_token(c, id))

  def callback(c, id, values \\ @values),
    do: callback_with_token(c, id, response_token(c, id), values)

  def callback_with_token(c, id, token, values \\ @values) do
    {:ok, response} =
      Req.post(c.api <> "/api/data-requests/" <> id,
        headers: [{"authorization", "Bearer " <> token}],
        json: %{variables: values},
        retry: false
      )

    Map.take(response, [:status, :body])
  end

  def ready(active) do
    {peer, channel} = connect(active.session_id, chat: true)

    send_rtvi(peer, channel, "client-ready", %{
      version: "2.1.0",
      about: %{library: "@pipecat-ai/client-js", library_version: "1.13.0"}
    })

    await_ready(peer, channel, System.monotonic_time(:millisecond) + 5_000)

    {peer, channel}
  end

  def lookup(active) do
    {peer, channel} = ready(active)
    lookup(peer, channel)
  end

  def lookup(peer, channel) do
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
    assert_receive {:delivery, worker, "/crm", headers, raw}, 3_000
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

  def send_rtvi(peer, channel, type, data) do
    :ok =
      PeerConnection.send_data(
        peer,
        channel,
        JSON.encode!(%{id: type, label: "rtvi-ai", type: type, data: data})
      )
  end

  def reply(provider, participant, mode, text) do
    envelope = %{
      type: "participant_message",
      participant_id: participant,
      agent_mode: mode,
      message: text
    }

    {:ok, response} = ModelResponse.new(text: JSON.encode!(envelope))
    send(provider, {:test_agent_runtime_response, {:ok, response}})
  end

  def finish(c, active) do
    monitor = Process.monitor(active.tracker)
    assert request(c.secret, :post, active.base <> "/hangup", %{}).status == 200
    assert_receive {:DOWN, ^monitor, :process, _, :normal}, 5_000
  end

  def source do
    %{
      "schema_version" => CallEngine.FlowDefinition.schema_version(),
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

  def section(fields),
    do: %{
      "schema" => %{
        "type" => "object",
        "properties" => Map.new(fields, fn {name, type} -> {name, %{"type" => type}} end)
      }
    }
end
