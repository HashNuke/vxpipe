defmodule Vxpipe.CallEngine.Flow.PhoneHandlerTest do
  use ExUnit.Case, async: true
  alias Vxpipe.CallEngine.{FlowDefinition, CallInvocation, FlowDefinitionCompiler}

  defp phone(number, seconds) do
    %{
      type: "human",
      connection: %{
        service: "office",
        mode: "dial",
        number: number,
        caller_id: %{type: "incoming_number"},
        ring_timeout_ms: seconds * 1000
      }
    }
  end

  defp source do
    %{
      schema_version: FlowDefinition.schema_version(),
      defaults: %{model_type: "llm", capabilities: %{}},
      incoming_call: %{caller: "caller", handled_by: "desk", phone_handler: %{fallback: "second"}},
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{
            service: "office",
            mode: "receive",
            admission: "start_call",
            number: "+15550001000"
          }
        },
        "desk" => phone("+15550001001", 20),
        "second" => phone("+15550001002", 15)
      }
    }
  end

  defp parse(input),
    do: FlowDefinition.from_json(JSON.encode!(input), resource_id: "library", revision: 1)

  test "a human-only call pins both phones without briefing credentials, even without explicit Entry" do
    for input <- [source(), put_in(source(), [:participants, "__entry__"], %{type: "entry"})] do
      assert {:ok, flow} = parse(input)

      assert {:ok, invocation} =
               CallInvocation.new(
                 %{flow: %{id: "library", revision: 1}, transport: %{type: "telephony"}},
                 tenant_id: "tenant",
                 actor_id: "actor",
                 call_id: "call",
                 room_id: "room"
               )

      assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation, %{host_tools: %{}})
      assert plan.phone_handler.fallback == "second"
      assert plan.participants["desk"].connection.ring_timeout_ms == 20000
      assert plan.participants["second"].connection.ring_timeout_ms == 15000
      assert plan.participants["__entry__"].transfers == ["desk", "second"]
    end
  end

  test "a marker enables direct dialing, while unmarked drafts and nonphone handlers stay protected" do
    input = put_in(source(), [:incoming_call, :phone_handler], %{})
    assert {:ok, flow} = parse(input)
    assert flow.phone_handler.fallback == nil
    assert {:error, _} = parse(update_in(input.incoming_call, &Map.delete(&1, :phone_handler)))
    agent = %{type: "agent", prompt: "Help the caller."}
    assert {:ok, _} = parse(put_in(source(), [:participants, "second"], agent))
    assert {:error, _} = parse(put_in(input, [:participants, "desk"], agent))

    for value <- [
          nil,
          %{fallback: nil},
          %{fallback: "caller"},
          %{fallback: "desk"},
          %{fallback: "absent"},
          %{ring_timeout_ms: 5000},
          %{fallback: %{fallback: "desk"}}
        ] do
      assert {:error, _} = parse(put_in(input, [:incoming_call, :phone_handler], value))
    end

    for target <- ["desk", "second"],
        number <- ["+15550001000", if(target == "desk", do: "+15550001002", else: "+15550001001")] do
      assert {:error, _} =
               parse(put_in(source(), [:participants, target, :connection, :number], number))
    end
  end

  test "only staff phones accept whole seconds, preserving absence on legacy transfers" do
    for invalid <- [nil, 4999, 5050, 61000, "5"] do
      assert {:error,
              %{details: %{"path" => ["participants", "desk", "connection", "ring_timeout_ms"]}}} =
               parse(
                 put_in(source(), [:participants, "desk", :connection, :ring_timeout_ms], invalid)
               )
    end

    assert {:error, _} =
             parse(
               put_in(source(), [:participants, "caller", :connection, :ring_timeout_ms], 5000)
             )

    assert {:ok, flow} =
             parse(
               update_in(
                 source(),
                 [:participants, "desk", :connection],
                 &Map.delete(&1, :ring_timeout_ms)
               )
             )

    assert flow.participants["desk"].connection.ring_timeout_ms == nil
  end

  test "an agent backup cannot require caller activity reserved to the primary" do
    agent = %{
      type: "agent",
      prompt: "Help.",
      model_type: "speech_to_speech",
      capabilities: %{
        speech_to_speech: %{
          provider: "morse",
          model: "morse",
          options: %{turn_control: "external"}
        }
      }
    }

    assert {:ok, flow} = parse(put_in(source(), [:participants, "second"], agent))

    assert [%{details: %{"path" => ["incoming_call", "phone_handler", "fallback"]}}] =
             Vxpipe.CallEngine.Flow.TransferTurnControl.issues(flow)
  end

  test "ordinary transfers to a phone handler still require a briefing" do
    agent = %{type: "agent", prompt: "Help.", transfers: ["desk"]}
    assert {:ok, flow} = parse(put_in(source(), [:participants, "second"], agent))

    assert Enum.any?(
             Vxpipe.CallEngine.Flow.CapabilityRequirements.runtimes(
               flow.participants["desk"],
               flow
             ),
             &(&1.purpose == :staff_briefing)
           )
  end

  test "legacy agent transfers preserve omission and screening" do
    input =
      source()
      |> put_in([:incoming_call], %{caller: "caller", handled_by: "second"})
      |> put_in([:participants, "second"], %{type: "agent", prompt: "Help.", transfers: ["desk"]})
      |> update_in([:participants, "desk", :connection], &Map.delete(&1, :ring_timeout_ms))

    assert {:ok, flow} = parse(input)
    assert is_nil(flow.phone_handler)
    assert is_nil(flow.participants["desk"].connection.ring_timeout_ms)

    assert Enum.any?(
             Vxpipe.CallEngine.Flow.CapabilityRequirements.runtimes(
               flow.participants["desk"],
               flow
             ),
             &(&1.purpose == :staff_briefing)
           )
  end
end
