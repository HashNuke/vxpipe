defmodule Vxpipe.Console.Integration.DataRequestPhoneTest do
  use ExUnit.Case, async: false
  import Vxpipe.Console.TestDataRequestFlow
  alias Vxpipe.Calls
  alias Vxpipe.AgentRuntime.{ModelResponse, ToolCall}
  alias Vxpipe.Console.Test.ManagedPhoneCall, as: Phone
  alias Vxpipe.Persistence.{DataRequestStore, Repo}

  @moduletag :integration
  @moduletag capture_log: true

  setup do
    c = configure_flow()
    {:ok, principal} = Calls.authenticate_api_key(c.secret, c.options)
    c = Phone.configure(Map.merge(c, %{principal: principal, context: c.store}))

    c = %{
      c
      | private_values: [
          c.secret,
          c.issued.signing_key,
          c.issued.callback_token | c.private_values
        ]
    }

    {:ok, draft} =
      Calls.save_flow(c.tenant, phone_flow(), Keyword.put(c.options, :flow_id, c.spec))

    assert draft.validation_errors == []
    {:ok, published} = Calls.publish_flow(c.tenant, c.spec, draft.revision, c.options)
    Map.put(c, :active, Phone.incoming(c, published))
  end

  test "an incoming call waits through caller speech and resumes once after a signed response",
       c do
    receiver = receiver(c, c.issued)
    active = c.active
    {model, original} = Phone.model_input(c, active, 0, "Please check.")
    {:ok, tool} = ToolCall.new(id: "lookup", name: "data_request", arguments: %{})
    {:ok, response} = ModelResponse.new(text: "", tool_calls: [tool])
    send(model, {:test_agent_runtime_response, {:ok, response}})
    assert_receive {:test_agent_runtime_stream, speaker, request}, 5_000
    assert List.last(request.messages).content =~ "requested"
    assert_receive {:delivery, worker, "/crm", _headers, raw}, 3_000
    c.verify_phone.(c, [raw, request.messages])
    body = JSON.decode!(raw)
    id = body["request_id"]
    assert {:ok, %{target: target, receipt: nil}} = DataRequestStore.fetch(Repo, c.pin, id)
    participant = active.call.plan.participants["intake"].participant_id
    assert target.participant_key == "intake"
    assert target.participant_id == participant
    assert target.activation_id == original.correlation.tool_context.activation_id
    assert body["agent"] == %{"participant_id" => participant}
    assert target.incarnation_id == active.call.incarnation_id
    assert body["call_id"] == active.call.id

    assert body["flow"] == %{
             "flow_id" => c.spec,
             "name" => "Phone lookup",
             "published_version" => 2
           }

    assert body["caller"] == %{
             "phone_number" => "+15550001001",
             "participant_id" => active.call.plan.participants["caller"].participant_id,
             "messages" => ["Please check."]
           }

    assert Enum.sort(Map.keys(body["variables"])) == ["crm_info", "customer"]
    reply(speaker, participant, "speaker", "I will check.")
    Phone.settle_speech(c, active, "I will check.")
    for _ <- 1..3, do: assert_wait_media(active, true)
    stt = active.stt
    spoken = Phone.send_audio(active, 2, :binary.copy(<<1_800::little-signed-16>>, 320))
    assert_receive {:test_stt_audio, ^stt, held}, 1_000
    refute held == spoken
    assert held == <<0xF8, 0xFF, 0xFE>>
    Phone.transcript(active, 1, "Skip the check.")
    for _ <- 1..3, do: assert_wait_media(active, false)
    refute_receive {:test_agent_runtime_stream, _, _}, 200

    drain_wait_media(active.socket)
    assert_wait_media(active, false)
    send(worker, {:deliver, receiver})
    assert_receive {:ack, 204}, 3_000
    Phone.await_clear(c, active)
    assert_receive {:test_agent_runtime_stream, resumed, input}, 5_000
    assert_quiet_phone(active.socket, System.monotonic_time(:millisecond) + 120)
    c.verify_phone.(c, input.messages)
    expected = values()
    event = List.last(input.messages)
    assert event.origin == :engine
    assert input.correlation.tool_context.agent_participant_id == participant
    assert input.correlation.tool_context.activation_id == target.activation_id
    refute Enum.any?(input.messages, &(&1.content =~ "Skip the check."))

    assert %{
             "event" => "call_variables_updated",
             "data" => %{
               "request_id" => ^id,
               "success" => true,
               "changes" => ^expected,
               "event_id" => event_id
             }
           } = JSON.decode!(event.content)

    assert %{status: 200, body: receipt} = callback(c, id, c.issued)
    assert is_binary(receipt["queued_at"])
    assert receipt["global_revision"] == 1
    assert receipt["event_id"] == event_id
    assert_quiet_phone(active.socket, System.monotonic_time(:millisecond))
    reply(resumed, participant, "speaker", "I found your record.")
    Phone.settle_speech(c, active, "I found your record.")
    refute_receive {:test_agent_runtime_stream, _, _}, 200
    heard = Phone.send_audio(active, 3, :binary.copy(<<2_400::little-signed-16>>, 320))
    assert_receive {:test_stt_audio, ^stt, ^heard}, 1_000
    {next, later} = Phone.model_input(c, active, 2, "Thank you.")
    refute Enum.any?(later.messages, &(&1.content =~ "Skip the check."))
    reply(next, participant, "listener", nil)
    refute_receive {:delivery, _, _, _, _}, 1_300
    Phone.close(c, active)
    assert callback(c, id, c.issued).status == 410
  end

  defp assert_quiet_phone(socket, deadline) do
    receive do
      {:test_phone_output, ^socket, raw} ->
        assert JSON.decode!(raw)["event"] == "mark"
        assert_quiet_phone(socket, deadline)
    after
      max(0, deadline - System.monotonic_time(:millisecond)) -> :ok
    end
  end

  defp drain_wait_media(socket) do
    receive do
      {:test_phone_output, ^socket, raw} ->
        assert JSON.decode!(raw)["event"] in ["mark", "media"]
        drain_wait_media(socket)
    after
      0 -> :ok
    end
  end

  defp assert_wait_media(active, starting?) do
    socket = active.socket
    assert_receive {:test_phone_output, ^socket, payload}, 2_000

    case JSON.decode!(payload) do
      %{"event" => kind} when kind == "mark" or (kind == "clear" and starting?) ->
        assert_wait_media(active, starting?)

      %{"event" => "media", "media" => %{"payload" => pcm}} ->
        assert byte_size(Base.decode64!(pcm)) > 0
    end
  end

  defp phone_flow do
    source()
    |> Map.put("name", "Phone lookup")
    |> Map.put("wait_sounds", %{"call_setup" => nil})
    |> put_in(["participants", "caller", "connection"], %{
      "service" => "saved-phone",
      "number" => "+15550001000",
      "mode" => "receive",
      "admission" => "start_call"
    })
    |> put_in(["defaults", "capabilities", "speech_to_text"], %{
      "provider" => "deepgram",
      "model" => "flux-general-multi",
      "credential_name" => "saved-phone",
      "options" => %{"encoding" => "opus", "sample_rate" => 16_000}
    })
    |> put_in(["defaults", "capabilities", "text_to_speech"], %{
      "provider" => "deepgram",
      "model" => "flux-test-voice",
      "credential_name" => "saved-phone",
      "options" => %{"encoding" => "linear16", "sample_rate" => 48_000}
    })
  end
end
