defmodule Vxpipe.CallEngine.TestTurnCall do
  @moduledoc "Inline call setup shared by model and speech turn contract tests."

  import ExUnit.Assertions

  alias Vxpipe.CallEngine.{
    FlowDefinition,
    CallInvocation,
    FlowDefinitionCompiler,
    TestCallStartup
  }

  def flow(options \\ []) do
    morse_tts = %{provider: "morse", model: "morse", options: %{sample_rate: 48_000}}

    defaults_capabilities =
      case Keyword.get(options, :speech_to_text, %{provider: "morse", model: "morse"}) do
        false ->
          %{text_to_speech: morse_tts}

        true ->
          %{speech_to_text: speech("flux-general-en", "opus"), text_to_speech: morse_tts}

        selection when is_map(selection) ->
          %{speech_to_text: selection, text_to_speech: morse_tts}
      end

    model = %{model_inference: %{provider: "fixture", model: "test:turns"}}

    output =
      if Keyword.get(options, :text_to_speech, false),
        do: Map.put(model, :text_to_speech, speech("flux-haley-en", "linear16")),
        else: model

    caller = %{
      type: "human",
      connection: %{service: "web", mode: "receive", admission: "start_call"}
    }

    participants = %{
      "caller" => caller,
      "receiver" => %{
        type: "agent",
        prompt: "Answer as a compact test assistant.",
        first_message: %{mode: Keyword.get(options, :first_message, "wait_for_input")},
        capabilities: output,
        tools: Keyword.get(options, :tools, %{}),
        variable_permissions: Keyword.get(options, :variable_permissions, %{}),
        transfers: []
      }
    }

    participants =
      if Keyword.get(options, :billing_transfer, false) do
        billing = %{
          participants["receiver"]
          | prompt: "Answer billing questions.",
            tools: %{},
            variable_permissions: %{}
        }

        participants
        |> put_in(["receiver", :transfers], ["billing"])
        |> Map.put("billing", Map.put(billing, :description, "Billing specialist"))
      else
        participants
      end

    participants =
      if Keyword.get(options, :billing_transfer) == :keypad do
        keys = %{"caller" => %{"6" => %{type: "transfer", participant: "billing"}}}
        put_in(participants, ["receiver", :keypad_actions], keys)
      else
        participants
      end

    participants =
      if Keyword.get(options, :second_human, false),
        do: Map.put(participants, "second", caller),
        else: participants

    %{
      schema_version: FlowDefinition.schema_version(),
      incoming_call: %{caller: "caller", handled_by: "receiver"},
      defaults: %{model_type: "llm", capabilities: defaults_capabilities},
      wait_sounds: Keyword.get(options, :wait_sounds),
      call_variables: %{sections: Keyword.get(options, :call_variables, %{})},
      participants: participants,
      limits: %{max_duration_ms: 60_000}
    }
  end

  def start(room_id, options \\ []) do
    assert {:ok, flow} =
             FlowDefinition.new(flow(options), resource_id: "turn-flow", revision: 1)

    assert {:ok, invocation} =
             CallInvocation.new(
               %{
                 flow: %{id: "turn-flow", revision: 1},
                 initial_variables: %{},
                 transport: %{type: "web"}
               },
               tenant_id: "tenant-demo",
               actor_id: "actor-demo",
               call_id: room_id <> "-call",
               room_id: room_id
             )

    assert {:ok, plan} =
             FlowDefinitionCompiler.compile(flow, invocation, %{
               host_tools: Keyword.get(options, :host_tools, %{})
             })

    assert {:ok, plan} =
             Vxpipe.CallEngine.AgentProtocol.pin(plan, Keyword.get(options, :agent_protocol))

    plan =
      case Keyword.get(options, :prepare_plan) do
        nil -> plan
        prepare -> prepare.(plan, flow)
      end

    assert {:ok, room} = TestCallStartup.start_call(plan)
    {plan, room, Map.fetch!(plan.participants, plan.entry_caller)}
  end

  defp speech(model, encoding),
    do: %{provider: "deepgram", model: model, options: %{encoding: encoding, sample_rate: 48_000}}
end
