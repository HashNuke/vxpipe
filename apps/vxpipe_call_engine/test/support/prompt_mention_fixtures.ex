defmodule Vxpipe.CallEngine.Test.PromptMentionFixtures do
  @moduledoc false
  alias Vxpipe.CallEngine.CallInvocation
  @schema_version "20261128.01"

  def mention_range(prompt, needle) do
    case :binary.match(prompt, needle) do
      {start, len} -> {start, len}
      :nomatch -> raise "needle #{inspect(needle)} not found in #{inspect(prompt)}"
    end
  end

  def flow_input do
    %{
      schema_version: @schema_version,
      incoming_call: %{caller: "caller", handled_by: "reception"},
      defaults: %{
        model_type: "llm",
        capabilities: %{
          speech_to_text: %{provider: "morse", model: "morse"},
          model_inference: %{provider: "fixture", model: "default"},
          text_to_speech: %{provider: "morse", model: "morse"}
        }
      },
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "reception" => %{
          type: "agent",
          prompt: "Answer clearly.",
          transfers: []
        }
      }
    }
  end

  def variable_flow_input(prompt, mentions, fields \\ ["status"]) do
    properties =
      Map.new(fields, fn field -> {field, %{"type" => "string"}} end)

    %{
      schema_version: @schema_version,
      incoming_call: %{caller: "caller", handled_by: "reception"},
      defaults: %{
        model_type: "llm",
        capabilities: %{
          speech_to_text: %{provider: "morse", model: "morse"},
          model_inference: %{provider: "fixture", model: "default"},
          text_to_speech: %{provider: "morse", model: "morse"}
        }
      },
      call_variables: %{
        sections: %{
          "case" => %{schema: %{"type" => "object", "properties" => properties}}
        }
      },
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "reception" => %{
          type: "agent",
          prompt: prompt,
          prompt_mentions: mentions,
          transfers: ["billing"],
          variable_permissions: %{"case" => ["read"]}
        },
        "billing" => %{
          type: "agent",
          prompt: "Help with billing.",
          transfers: []
        }
      }
    }
  end

  def invocation do
    {:ok, invocation} =
      CallInvocation.new(
        %{flow: %{id: "support", revision: 1}, initial_variables: %{}, transport: %{type: "web"}},
        tenant_id: "tenant-demo",
        actor_id: "actor-demo"
      )

    invocation
  end
end
