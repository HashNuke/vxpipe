defmodule Vxpipe.Persistence.ResolvedPlanCodecTest do
  use ExUnit.Case, async: true

  test "normalizes legacy call definition plan fields and structs" do
    legacy = %{
      __struct__: Vxpipe.CallEngine.ResolvedCallPlan,
      definition_id: "legacy-call-definition",
      definition_revision: 3,
      schema_version: "20260915.01",
      tenant_id: "tenant",
      actor_id: "actor",
      call_id: "call",
      room_id: "room",
      transport: :web,
      entry_caller: "caller",
      entry_receiver: "agent",
      opening_audio: nil,
      wait_sounds: %{
        __struct__: Vxpipe.CallEngine.CallDefinition.WaitSounds
      },
      media_policy: %{
        __struct__: Vxpipe.CallEngine.CallDefinition.MediaPolicy
      },
      participants: %{
        "caller" => %{
          __struct__: Vxpipe.CallEngine.ResolvedCallPlan.Participant,
          definition_key: "caller",
          connection: nil,
          telephony_service: %{
            __struct__: Vxpipe.CallEngine.Telephony.ServiceReference,
            tenant_id: "tenant",
            service_id: "service",
            name: "phone",
            provider: "telnyx",
            provider_connection_id: "application",
            credential_id: "credential"
          },
          tools: %{
            "transfer" => %{
              __struct__: Vxpipe.CallEngine.ResolvedCallPlan.ToolBinding,
              transfer: %{
                __struct__: Vxpipe.CallEngine.Tool.ParticipantTransfer.Binding,
                source_definition_key: "caller",
                targets: %{
                  "agent" => %{
                    definition_key: "agent",
                    participant_id: "participant",
                    description: nil,
                    reason_required: false
                  }
                }
              }
            }
          }
        }
      },
      transfer_policy: %{
        __struct__: Vxpipe.CallEngine.CallDefinition.TransferPolicy
      },
      call_variables: %{
        __struct__: Vxpipe.CallEngine.ResolvedCallPlan.CallVariables,
        sections: %{
          "user_payload" => %{
            "definition_id" => "must-stay-definition-id",
            "definition_key" => "must-stay-definition-key"
          }
        }
      },
      tool_visibility: %{
        __struct__: Vxpipe.CallEngine.ResolvedCallPlan.ToolVisibility
      },
      max_duration_ms: 1_000
    }

    assert {:ok, plan} =
             legacy
             |> :erlang.term_to_binary([:deterministic])
             |> Vxpipe.Persistence.ResolvedPlanCodec.decode()

    assert plan.flow_id == "legacy-call-definition"
    assert plan.flow_revision == 3
    assert plan.direction == :incoming
    assert plan.ring_timeout_ms == nil
    assert plan.credential_bindings == nil
    assert plan.agent_protocol == nil
    assert plan.wait_sounds.__struct__ == Vxpipe.CallEngine.Flow.WaitSounds
    assert plan.transfer_policy.__struct__ == Vxpipe.CallEngine.Flow.TransferPolicy
    caller = Map.fetch!(plan.participants, "caller")
    assert caller.outbound_from == nil

    bound = %{
      caller
      | outbound_from: "+15550001201",
        connection: %Vxpipe.CallEngine.Flow.ConnectionIntent{
          mode: :dial,
          service: "phone",
          admission: :transfer,
          caller_id: %{type: :incoming_number}
        }
    }

    plan = put_in(plan.participants["caller"], bound)

    assert {:ok, decoded} =
             plan
             |> Vxpipe.Persistence.ResolvedPlanCodec.encode()
             |> Vxpipe.Persistence.ResolvedPlanCodec.decode()

    assert decoded.participants["caller"].outbound_from == "+15550001201"
    assert decoded.participants["caller"].connection.caller_id == %{type: :incoming_number}
    assert caller.telephony_service.credential_owner == nil
    assert caller.telephony_service.credential_name == nil
    assert caller.telephony_service.credential_id == "credential"
    transfer = Map.fetch!(caller.tools, "transfer").transfer
    assert transfer.source_flow_key == "caller"
    assert Map.fetch!(transfer.targets, "agent").flow_key == "agent"

    assert plan.call_variables.sections["user_payload"] == %{
             "definition_id" => "must-stay-definition-id",
             "definition_key" => "must-stay-definition-key"
           }
  end

  test "normalizes capability selections predating speech-to-speech" do
    old_resolved = %{
      __struct__: Vxpipe.CallEngine.ResolvedCallPlan.Capabilities,
      speech_to_text: nil,
      model_inference: nil,
      text_to_speech: nil
    }

    old_spec = %{
      __struct__: Vxpipe.CallEngine.Flow.Capabilities,
      speech_to_text: nil,
      model_inference: nil,
      text_to_speech: nil
    }

    for caps <- [old_resolved, old_spec],
        old <- [caps, Map.put(caps, :output_speech_to_text, %{provider: "morse"})] do
      assert {:ok, plan} =
               legacy_plan(old)
               |> :erlang.term_to_binary([:deterministic])
               |> Vxpipe.Persistence.ResolvedPlanCodec.decode()

      caller = Map.fetch!(plan.participants, "caller")
      assert caller.capabilities.speech_to_speech == nil
      refute Map.has_key?(caller.capabilities, :output_speech_to_text)
    end
  end

  test "stored onset choice and historical absence survive decoding without rewriting pinned identities" do
    alias Vxpipe.CallEngine.Flow.CapabilitySelection
    alias Vxpipe.CallEngine.SpeechToTextRuntime
    alias Vxpipe.CallEngine.Provider.MorseCodeSTT.Session, as: MorseSession

    assert {:ok, selection} =
             CapabilitySelection.new(%{provider: "morse", model: "morse"}, :speech_to_text, [
               "speech_to_text"
             ])

    for pinned <- [Map.delete(selection, :vad), selection, %{selection | vad: true}] do
      capabilities = %{
        __struct__: Vxpipe.CallEngine.ResolvedCallPlan.Capabilities,
        speech_to_text: pinned,
        model_inference: nil,
        text_to_speech: nil
      }

      encoded = :erlang.term_to_binary(legacy_plan(capabilities), [:deterministic])
      assert {:ok, plan} = Vxpipe.Persistence.ResolvedPlanCodec.decode(encoded)
      decoded = Map.fetch!(plan.participants, "caller").capabilities.speech_to_text
      assert decoded == pinned

      assert CapabilitySelection.identity(decoded, "tenant") ==
               CapabilitySelection.identity(pinned, "tenant")

      assert :ok = CapabilitySelection.validate(decoded, [])

      if not Map.has_key?(pinned, :vad) do
        assert {:ok, {MorseSession, []}, []} =
                 SpeechToTextRuntime.conversation(decoded, {MorseSession, []}, [])
      end
    end
  end

  test "preserves explicit outgoing direction and deadline across stored-plan decoding" do
    encoded =
      legacy_plan(%{})
      |> Map.put(:direction, :outgoing)
      |> Map.put(:ring_timeout_ms, 5_000)
      |> :erlang.term_to_binary([:deterministic])

    assert {:ok, plan} = Vxpipe.Persistence.ResolvedPlanCodec.decode(encoded)
    assert plan.direction == :outgoing
    assert plan.ring_timeout_ms == 5_000
  end

  test "stored plans retain the complete instruction bundle without adopting current defaults" do
    {:ok, snapshot} = Vxpipe.CallEngine.AgentProtocol.capture()

    stored =
      legacy_plan(%{})
      |> Map.put(:agent_protocol, snapshot)
      |> :erlang.term_to_binary([:deterministic])

    assert {:ok, plan} = Vxpipe.Persistence.ResolvedPlanCodec.decode(stored)
    assert plan.agent_protocol == snapshot

    assert {:ok, reloaded} =
             plan
             |> Vxpipe.Persistence.ResolvedPlanCodec.encode()
             |> Vxpipe.Persistence.ResolvedPlanCodec.decode()

    assert reloaded.agent_protocol == snapshot

    assert {:ok, historical} =
             legacy_plan(%{})
             |> :erlang.term_to_binary()
             |> Vxpipe.Persistence.ResolvedPlanCodec.decode()

    assert historical.agent_protocol == nil
  end

  test "stored transfer policies survive rollback to a release without the recovery field atom" do
    alias Vxpipe.CallEngine.Flow.TransferPolicy
    alias Vxpipe.Persistence.ResolvedPlanCodec

    policy = %{__struct__: TransferPolicy, attempt_timeout_ms: 20_000}

    for destination <- [nil, "support"] do
      for source <- [policy, Map.put(policy, :recovery_destination, destination)] do
        original = Map.put(legacy_plan(%{}), :transfer_policy, source)
        {:ok, plan} = ResolvedPlanCodec.decode(:erlang.term_to_binary(original))
        assert plan.transfer_policy.recovery_destination == Map.get(source, :recovery_destination)
        encoded = ResolvedPlanCodec.encode(plan)
        stored = :erlang.binary_to_term(encoded, [:safe])
        refute Map.has_key?(stored.transfer_policy, :recovery_destination)
        assert stored.transfer_policy.attempt_timeout_ms == 20_000
        assert {:ok, ^plan} = ResolvedPlanCodec.decode(encoded)
      end
    end
  end

  test "tenant timezone round-trips as a string key and legacy plans default to UTC" do
    alias Vxpipe.Persistence.ResolvedPlanCodec

    decoded_legacy =
      legacy_plan(%{})
      |> :erlang.term_to_binary([:deterministic])
      |> ResolvedPlanCodec.decode()

    assert {:ok, legacy} = decoded_legacy
    assert legacy.tenant_timezone == "UTC"

    buenos =
      legacy_plan(%{})
      |> Map.put(:tenant_id, "tenant-tz")
      |> then(fn m ->
        {:ok, plan} = ResolvedPlanCodec.decode(:erlang.term_to_binary(m))
        %{plan | tenant_timezone: "America/Argentina/Buenos_Aires"}
      end)

    encoded = ResolvedPlanCodec.encode(buenos)
    stored = :erlang.binary_to_term(encoded, [:safe])

    refute Map.has_key?(stored, :tenant_timezone)
    assert Map.get(stored, "tenant_timezone") == "America/Argentina/Buenos_Aires"
    assert {:ok, reloaded} = ResolvedPlanCodec.decode(encoded)
    assert reloaded.tenant_timezone == "America/Argentina/Buenos_Aires"
  end

  defp legacy_plan(capabilities) do
    %{
      __struct__: Vxpipe.CallEngine.ResolvedCallPlan,
      definition_id: "legacy-capabilities",
      definition_revision: 1,
      schema_version: "20260915.01",
      tenant_id: "tenant",
      actor_id: "actor",
      call_id: "call",
      room_id: "room",
      transport: :web,
      entry_caller: "caller",
      entry_receiver: "caller",
      opening_audio: nil,
      participants: %{
        "caller" => %{
          __struct__: Vxpipe.CallEngine.ResolvedCallPlan.Participant,
          definition_key: "caller",
          capabilities: capabilities
        }
      }
    }
  end
end
