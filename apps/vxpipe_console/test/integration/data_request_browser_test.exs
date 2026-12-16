defmodule Vxpipe.Console.Integration.DataRequestBrowserTest do
  use ExUnit.Case, async: false

  import Vxpipe.Console.TestDataRequestFlow
  alias Vxpipe.AgentRuntime.{ModelResponse, ToolCall}
  alias Vxpipe.{Calls, CallEngine}
  alias Vxpipe.Console.Test.{StructuredBrowserDriver, StructuredBrowserSite}
  alias Vxpipe.Persistence.{DataRequestStore, Repo}

  @moduletag :integration
  @moduletag timeout: 120_000
  @moduletag capture_log: true

  test "a Chrome caller hears a lookup and the reply without seeing the private callback" do
    c = configure_flow()
    receiver = receiver(c, c.issued)
    {:ok, principal} = Calls.authenticate_api_key(c.secret, c.options)

    flow =
      source()
      |> Map.put("name", "Browser lookup")
      |> Map.put("wait_sounds", %{"call_setup" => nil})

    {:ok, draft} = Calls.save_flow(c.tenant, flow, Keyword.put(c.options, :flow_id, c.spec))
    assert draft.validation_errors == []
    {:ok, published} = Calls.publish_flow(c.tenant, c.spec, draft.revision, c.options)
    [route] = published.routes
    url = site(principal, route.key, c.options)

    evidence =
      StructuredBrowserDriver.run(url, [microphone: quiet_microphone()], fn command, session ->
        assert_receive {:structured_browser_call, prepared}, 5_000

        on_exit(fn -> StructuredBrowserDriver.end_call(prepared) end)
        assert {:ok, call} = Calls.fetch_call(c.tenant, prepared.id, c.options)
        assert call.state == :running
        StructuredBrowserDriver.send_input(command, "Please check")
        assert_receive {:test_agent_runtime_stream, model, input}, 8_000
        caller = List.last(input.messages)
        assert caller.origin == :caller
        assert JSON.decode!(caller.content)["message"] == "Please check"
        {:ok, tool} = ToolCall.new(id: "lookup", name: "data_request", arguments: %{})
        {:ok, request} = ModelResponse.new(text: "", tool_calls: [tool])
        send(model, {:test_agent_runtime_response, {:ok, request}})
        assert_receive {:test_agent_runtime_stream, speaker, prompt}, 5_000
        assert List.last(prompt.messages).content =~ "requested"
        assert_receive {:delivery, worker, "/crm", headers, raw}, 3_000
        body = JSON.decode!(raw)
        id = body["request_id"]
        assert body["call_id"] == call.id

        assert body["flow"] == %{
                 "flow_id" => c.spec,
                 "published_version" => 2,
                 "name" => "Browser lookup"
               }

        assert body["caller"]["messages"] == ["Please check"]
        assert Enum.sort(Map.keys(body["caller"])) == ["messages", "participant_id"]
        assert Enum.sort(Map.keys(body["variables"])) == ["crm_info", "customer"]
        assert {:ok, %{target: target}} = DataRequestStore.fetch(Repo, c.pin, id)
        participant = target.participant_id
        assert participant == input.correlation.tool_context.agent_participant_id
        assert target.activation_id == input.correlation.tool_context.activation_id
        reply(speaker, participant, "speaker", "CHECKING")
        # Simulate a receiver that acknowledges the delivery immediately,
        # then processes the exact signed bytes after caller audio starts.
        send(worker, :acknowledge)

        # An empty tool turn may finish before the announcement starts.
        command.([
          "wait",
          "--fn",
          """
          (() => {
            const item = structuredProbe.cases.at(-1);
            return item.output.join("").includes("CHECKING") &&
              item.completedAt > item.outputAt && performance.now() - item.completedAt > 800;
          })()
          """
        ])

        # Audio must already have been present during the announcement.
        assert true ==
                 command.([
                   "eval",
                   """
                   (() => {
                     const item = structuredProbe.cases.at(-1);
                     return item.firstAudioAt > 0 && item.firstAudioAt < item.completedAt - 500;
                   })()
                   """
                 ])

        # Count audible samples after the announcement has drained, excluding its tail.
        assert true ==
                 command.([
                   "eval",
                   """
                   (async () => {
                     const start = structuredProbe.speechFrames;
                     await new Promise(resolve => setTimeout(resolve, 700));
                     return structuredProbe.speechFrames - start >= 8;
                   })()
                   """
                 ])

        refute_received {:test_agent_runtime_stream, _, _}
        {:ok, response} = Req.post(receiver <> "/crm", headers: headers, body: raw, retry: false)
        assert response.status == 204
        assert_receive {:test_agent_runtime_stream, resumed, input}, 8_000
        event = List.last(input.messages)
        assert event.origin == :engine
        assert input.correlation.tool_context.activation_id == target.activation_id

        fields = values()

        assert %{
                 "event" => "call_variables_updated",
                 "data" => %{
                   "request_id" => ^id,
                   "success" => true,
                   "changes" => ^fields
                 }
               } = JSON.decode!(event.content)

        assert %{status: 200, body: queued} = callback(c, id, c.issued)
        assert is_binary(queued["queued_at"])
        assert queued["event_id"] == JSON.decode!(event.content)["data"]["event_id"]
        # The response must silence the wait loop before the model speaks.
        command.(["wait", "--fn", "performance.now() - structuredProbe.lastSpeechAt > 600"])
        command.(["eval", "structuredProbe.begin('RESULT')"])
        reply(resumed, participant, "speaker", "READY")

        command.([
          "wait",
          "--fn",
          """
          (() => {
            const item = structuredProbe.cases.at(-1);
            return item.output.join("").includes("READY") &&
              item.completedAt > item.outputAt && structuredProbe.lastSpeechAt > item.outputAt + 500 &&
              performance.now() - structuredProbe.lastSpeechAt > 500;
          })()
          """
        ])

        assert_public_conversation(command)
        evidence = StructuredBrowserDriver.capture(command, session)
        assert_public_conversation(command)

        assert {:ok, monitor} =
                 CallEngine.monitor_room_completion(c.tenant, call.room_id, call.incarnation_id)

        base = "/api/tenants/#{c.tenant}/calls/#{call.id}"

        assert Vxpipe.Console.TestManagedWebCall.request(c.secret, :post, base <> "/hangup", %{}).status ==
                 200

        assert_receive {:DOWN, ^monitor, :process, _, _}, 5_000
        assert callback(c, id, c.issued).status == 410
        evidence
      end)

    assert evidence["audioPackets"] > 0
    assert evidence["speechFrames"] > 0

    assert [
             %{"completed" => true, "audioFrames" => announcement},
             %{"completed" => true, "audioFrames" => answer}
           ] = evidence["cases"]

    assert announcement > 0 and answer > 0
    assert Enum.join(evidence["output"]) =~ "CHECKING"
    assert Enum.join(evidence["output"]) =~ "READY"
  end

  defp assert_public_conversation(command) do
    assert true ==
             command.([
               "eval",
               ~S"""
               !/(C42|call_variables_updated|crm_info|marketing_opt_in|\bSam\b|\bgold\b)/.test(
                 JSON.stringify(structuredProbe.events) + document.body.innerText
               )
               """
             ])

    refute_received {:test_agent_runtime_stream, _, _}
  end

  # Chrome's default fake microphone plays periodic tones. The local
  # Morse recognizer interprets them as a second caller turn.
  defp quiet_microphone do
    path =
      Path.join(
        System.tmp_dir!(),
        "vxpipe-mic-#{Base.url_encode64(:crypto.strong_rand_bytes(12))}.wav"
      )

    on_exit(fn -> File.rm(path) end)
    pcm = :binary.copy(<<0, 0>>, 48_000)
    bytes = byte_size(pcm)

    File.write!(
      path,
      <<"RIFF", 36 + bytes::little-32, "WAVEfmt ", 16::little-32, 1::little-16, 1::little-16,
        48_000::little-32, 96_000::little-32, 2::little-16, 16::little-16, "data",
        bytes::little-32, pcm::binary>>
    )

    path
  end

  defp site(principal, route, options) do
    config = %{
      owner: self(),
      assets: StructuredBrowserDriver.build_site!(),
      principal: principal,
      route: route,
      calls: options
    }

    server =
      start_supervised!(
        {Bandit,
         plug: {StructuredBrowserSite, config}, ip: {127, 0, 0, 1}, port: 0, startup_log: false},
        id: :browser
      )

    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    "http://127.0.0.1:#{port}/admin/samples/pipecat-console"
  end
end
