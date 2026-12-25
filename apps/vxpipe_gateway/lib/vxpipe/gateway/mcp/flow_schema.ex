defmodule Vxpipe.Gateway.MCP.FlowSchema do
  @moduledoc "Public portable authoring fields and constraints. Never project runtime structs."
  alias Vxpipe.CallEngine.FlowDefinition

  def describe(args) do
    version = FlowDefinition.schema_version()

    if Map.get(args, "schema_version", version) == version do
      sections = sections()
      selected = if args["section"], do: Map.take(sections, [args["section"]]), else: sections
      {:ok, %{schema_version: version, sections: selected, example: example(version)}}
    else
      {:error, :unsupported_flow_schema}
    end
  end

  defp sections do
    %{
      "call" => %{
        fields: FlowDefinition.source_fields(),
        exactly_one: ~w(incoming_call outgoing_call),
        defaults: %{model_type: ~w(llm speech_to_speech)},
        constraints: %{
          "transfer_policy.attempt_timeout_ms" => %{min: 1000, max: 120_000, default: 30000},
          "limits.max_duration_ms" => %{min: 1000, max: 86_400_000},
          "outgoing_call.ring_timeout_ms" => %{min: 5000, max: 60000, default: 30000},
          "incoming_call.phone_handler" => %{
            requires: "fixed dialed staff handler",
            fallback: "optional participant ID of one agent or a different staff phone",
            omitted_fallback: "end call"
          },
          "media_policy.record_audio" => %{default: false},
          "media_policy.save_transcripts" => %{default: "inherit"}
        },
        references: %{
          provider: "list_services",
          model: "list_provider_models",
          voice: "list_flow_voices",
          participant: "participants"
        }
      },
      "entry" => %{
        fields: Vxpipe.CallEngine.Flow.Participant.source_fields(:entry),
        key: "__entry__",
        opening: %{type: ~w(none text file_url)},
        on_no_key: ~w(hangup handoff),
        wait_for_key_ms: %{min: 1000, max: 30000, default: 7000},
        requires: "Only set keypad timing and no-key behavior with keypad actions."
      },
      "human" => %{
        fields: Vxpipe.CallEngine.Flow.Participant.source_fields(:human),
        connection: %{
          mode: ~w(receive dial),
          admission: ~w(start_call transfer),
          ring_timeout_ms: %{
            min: 5000,
            max: 60000,
            step: 1000,
            applies_to: "dialed staff",
            entry_default: 30000,
            transfer_limit: "remaining attempt timeout"
          }
        },
        references: %{connection: "list_flow_connections", number: "list_flow_numbers"},
        transfer_notice:
          "Private Liquid briefing on the destination. The transfer reason plays first."
      },
      "agent" => %{
        fields: Vxpipe.CallEngine.Flow.Participant.source_fields(:agent),
        data_request: %{
          settings: %{
            timeout_seconds: %{min: 1, default: 120},
            retry_limit: %{min: 0, default: 1},
            retry_mode: %{values: ~w(agent automatic), default: "agent"}
          },
          guidance:
            "The limit counts extra attempts. Automatic mode waits for the agent to announce each timeout and a quiet second before retrying. Caller interruption cancels the retry."
        },
        first_message: %{mode: ~w(wait_for_input agent_speaks_first fixed_text)},
        prompt: %{max_bytes: 32768, mention_offsets: "UTF-8 bytes, exclusive end"},
        inheritance:
          "Agent capability selections override call defaults. Participant privacy cannot lift a call denial.",
        references: %{
          tools: "list_flow_tools",
          data_request_url: "list_flow_destinations",
          transfers: "participants",
          variable_permissions: "call_variables.sections"
        }
      }
    }
  end

  defp example(version) do
    person = %{
      type: "human",
      connection: %{service: "web", mode: "receive", admission: "start_call"}
    }

    %{
      schema_version: version,
      defaults: %{model_type: "llm", capabilities: %{}},
      incoming_call: %{caller: "caller", handled_by: "desk"},
      participants: %{caller: person, desk: person}
    }
  end
end
