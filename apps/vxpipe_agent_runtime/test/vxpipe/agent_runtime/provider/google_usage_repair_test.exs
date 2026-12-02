defmodule Vxpipe.AgentRuntime.Provider.GoogleUsageRepairTest do
  use ExUnit.Case, async: false

  alias Vxpipe.AgentRuntime.{DialogueWireServer, Session, TestPendingContextSource}
  alias Vxpipe.AgentRuntime.Provider.ReqLLM, as: Provider

  @tag capture_log: true
  test "reported Google output usage allows the same bounded correction in both wire modes" do
    for streaming <- [false, true],
        strategy <- [:google_object, :portable_json],
        {usage, remaining} <- [
          {%{promptTokenCount: 20, candidatesTokenCount: 10, totalTokenCount: 30}, 290},
          {%{
             promptTokenCount: 20,
             candidatesTokenCount: 10,
             thoughtsTokenCount: 3,
             totalTokenCount: 33
           }, 287},
          {%{promptTokenCount: 20, candidatesTokenCount: 0, totalTokenCount: 20}, 300}
        ] do
      session = session(streaming, strategy, usage)

      assert {:ok, %{status: :completed, dialogue: %{agent_mode: :listener, message: nil}}} =
               Session.request(session, "Hello", %{}),
             inspect({streaming, strategy})

      assert_receive {:encoded_request, first}
      assert_receive {:encoded_request, second}
      assert first["generationConfig"]["maxOutputTokens"] == 300
      assert second["generationConfig"]["maxOutputTokens"] == remaining
      refute_receive {:encoded_request, _}
    end
  end

  @tag capture_log: true
  test "a Google object correction must have room for the SDK's 200-token minimum" do
    for streaming <- [false, true],
        {strategy, used, expected_cap} <- [
          {:google_object, 101, nil},
          {:google_object, 100, 200},
          {:portable_json, 101, 199}
        ] do
      usage = %{promptTokenCount: 20, candidatesTokenCount: used, totalTokenCount: 20 + used}
      session = session(streaming, strategy, usage)
      result = Session.request(session, "Hello", %{})
      assert_receive {:encoded_request, _first}

      if expected_cap do
        assert {:ok, %{status: :completed}} = result
        assert_receive {:encoded_request, second}
        assert second["generationConfig"]["maxOutputTokens"] == expected_cap
      else
        assert {:ok, %{status: :failed, reason: :invalid_dialogue}} = result
      end

      refute_receive {:encoded_request, _}
    end
  end

  @tag capture_log: true
  test "Google correction uses the SDK output count when the candidate count is omitted" do
    for streaming <- [false, true], strategy <- [:google_object, :portable_json] do
      session = session(streaming, strategy, %{promptTokenCount: 20})
      assert {:ok, %{status: :completed}} = Session.request(session, "Hello", %{})
      assert_receive {:encoded_request, _}
      assert_receive {:encoded_request, second}
      assert second["generationConfig"]["maxOutputTokens"] == 300
      refute_receive {:encoded_request, _}
    end
  end

  @tag capture_log: true
  test "a correction uses the accumulated stream count when the terminal event omits usage" do
    snapshots = [%{promptTokenCount: 20, candidatesTokenCount: 10}, :omitted]

    for strategy <- [:google_object, :portable_json] do
      session = session(true, strategy, snapshots)
      assert {:ok, %{status: :completed}} = Session.request(session, "Hello", %{})
      assert_receive {:encoded_request, _}
      assert_receive {:encoded_request, second}
      assert second["generationConfig"]["maxOutputTokens"] == 290
    end
  end

  defp session(streaming, strategy, usage) do
    url =
      DialogueWireServer.start(self(), fn body ->
        text =
          if JSON.encode!(body) =~ "malformed-usage",
            do:
              ~s({"type":"participant_message","participant_id":"agent","agent_mode":"listener","message":null}),
            else: "malformed-usage"

        if streaming do
          snapshots = if is_list(usage), do: usage, else: [usage]

          wire =
            snapshots
            |> Enum.with_index()
            |> Enum.map_join(fn {snapshot, index} ->
              last? = index == length(snapshots) - 1
              payload = payload(if(last?, do: text, else: ""), snapshot, last?)
              "data: " <> JSON.encode!(payload) <> "\n\n"
            end)

          {"text/event-stream", wire}
        else
          {"application/json", JSON.encode!(payload(text, usage, true))}
        end
      end)

    {:ok, config} =
      Provider.new(
        api_key: "test-only",
        model: "google:gemini-3.5-flash-lite",
        streaming: streaming,
        generation_options: [base_url: url, max_tokens: 300]
      )

    config = %{config | reply_strategy: strategy}

    session =
      start_supervised!(
        {Session,
         instructions: "Be concise",
         history_mode: :host_settled,
         reply_protocol: :mode_message_v1,
         model_provider: Provider,
         model: config,
         pending_context_source: {TestPendingContextSource, %{owner: self(), result: {:ok, []}}},
         event_destination: self()},
        id: make_ref()
      )

    session
  end

  defp payload(text, usage, last?) do
    candidate = %{content: %{role: "model", parts: [%{text: text}]}}
    candidate = if last?, do: Map.put(candidate, :finishReason, "STOP"), else: candidate
    body = %{candidates: [candidate]}
    if usage == :omitted, do: body, else: Map.put(body, :usageMetadata, usage)
  end
end
