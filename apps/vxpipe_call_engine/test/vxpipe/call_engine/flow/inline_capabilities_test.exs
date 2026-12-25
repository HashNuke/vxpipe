defmodule Vxpipe.CallEngine.Flow.InlineCapabilitiesTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.{FlowDefinition, CallInvocation, FlowDefinitionCompiler}

  test "compiles actual providers and whole-selection overrides without a profile registry" do
    source = source()

    assert {:ok, flow} = FlowDefinition.new(source, resource_id: "inline", revision: 1)

    assert {:ok, invocation} =
             CallInvocation.new(
               %{flow: %{id: "inline", revision: 1}, transport: %{type: "web"}},
               tenant_id: "tenant-inline",
               actor_id: "operator-inline"
             )

    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation, %{host_tools: %{}})
    selection = plan.participants["assistant"].capabilities.model_inference
    assert selection.provider == "google"
    assert selection.model == "gemini-2.5-flash"
    assert selection.credential_name == "default"
    assert selection.options == %{"temperature" => 0.2}
    refute Map.has_key?(Map.from_struct(selection), :profile)
    assert plan.participants["caller"].capabilities.speech_to_text.provider == "deepgram"
    entry = plan.participants["__entry__"]
    assert entry.opening.type == :text
    assert entry.opening.text == "E"
    assert entry.capabilities.text_to_speech.provider == "morse"
    assert entry.opening_voice_path == ["defaults", "capabilities", "text_to_speech"]

    overridden =
      put_in(source, [:participants, "assistant", :capabilities], %{
        model_inference: %{provider: "fixture", model: "echo", options: %{}}
      })

    assert {:ok, flow} = FlowDefinition.new(overridden, resource_id: "inline", revision: 1)
    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation, %{host_tools: %{}})
    selection = plan.participants["assistant"].capabilities.model_inference
    assert selection.provider == "fixture"
    assert selection.options == %{}
    assert selection.credential_name == nil
  end

  test "VAD inherits as part of the whole selection and an omitted override defaults to false" do
    source = put_in(source(), [:defaults, :capabilities, :speech_to_text, :vad], true)
    assert {:ok, spec} = FlowDefinition.new(source, resource_id: "inline", revision: 1)
    assert compile_spec(spec).participants["caller"].capabilities.speech_to_text.vad

    source =
      put_in(source, [:participants, "caller", :capabilities], %{
        speech_to_text: %{provider: "morse", model: "morse"}
      })

    assert {:error, error} = FlowDefinition.new(source, resource_id: "inline", revision: 1)
    assert error.details["path"] == ["participants", "caller", "capabilities"]

    staff_source =
      put_in(source(), [:defaults, :capabilities, :speech_to_text, :vad], true)
      |> put_in([:participants, "support"], %{
        type: "human",
        connection: %{service: "web", mode: "receive", admission: "transfer"}
      })
      |> put_in([:participants, "support", :capabilities], %{
        speech_to_text: %{provider: "morse", model: "morse"}
      })

    assert {:ok, staff_spec} =
             FlowDefinition.new(staff_source, resource_id: "inline", revision: 1)

    refute staff_spec.participants["support"].capabilities.speech_to_text.vad
    assert staff_spec.participants["support"].capabilities.speech_to_text.provider == "morse"
    assert staff_spec.default_capabilities.speech_to_text.vad
  end

  test "rejects profile strings, internal adapters and credential or transport option injection" do
    path = ["defaults", "capabilities", "model_inference"]

    for selection <- [
          "old-google-profile",
          %{provider: "req_llm", model: "google:gemini-2.5-flash"},
          %{provider: "google", model: "google:gemini-2.5-flash"},
          %{provider: "google", model: "gemini-2.5-flash", credential_name: "../other"},
          %{provider: "google", model: "gemini-2.5-flash", options: %{api_key: "private-marker"}},
          %{provider: "google", model: "gemini-2.5-flash", options: %{temperature: "warm"}},
          %{
            provider: "google",
            model: "gemini-2.5-flash",
            provider_options: %{base_url: "https://private-marker.example.test"}
          }
        ] do
      input = put_in(source(), [:defaults, :capabilities, :model_inference], selection)
      assert {:error, error} = FlowDefinition.new(input, resource_id: "inline", revision: 1)
      assert Enum.take(error.details["path"], 3) == path
      refute inspect(error) =~ "private-marker"
    end
  end

  test "validates provider option conflicts and speech format before compilation" do
    input =
      put_in(source(), [:defaults, :capabilities, :model_inference, :provider_options], %{
        google_thinking_budget: 1024,
        google_thinking_level: "high"
      })

    assert {:error, _} = FlowDefinition.new(input, resource_id: "inline", revision: 1)

    input =
      put_in(source(), [:defaults, :capabilities, :speech_to_text, :options, :encoding], "mp3")

    assert {:error, _} = FlowDefinition.new(input, resource_id: "inline", revision: 1)
  end

  defp compile_spec(spec) do
    assert {:ok, invocation} =
             CallInvocation.new(
               %{flow: %{id: "inline", revision: 1}, transport: %{type: "web"}},
               tenant_id: "tenant-inline",
               actor_id: "operator-inline"
             )

    assert {:ok, plan} = FlowDefinitionCompiler.compile(spec, invocation, %{host_tools: %{}})
    plan
  end

  defp source do
    %{
      schema_version: FlowDefinition.schema_version(),
      name: "Inline tenant voice",
      incoming_call: %{caller: "caller", handled_by: "assistant"},
      defaults: %{
        model_type: "llm",
        capabilities: %{
          speech_to_text: %{
            provider: "deepgram",
            model: "flux-general-en",
            options: %{encoding: "opus", sample_rate: 48_000}
          },
          model_inference: %{
            provider: "google",
            model: "gemini-2.5-flash",
            options: %{temperature: 0.2}
          },
          text_to_speech: %{provider: "morse", model: "morse", options: %{sample_rate: 48_000}}
        }
      },
      participants: %{
        "__entry__" => %{
          type: "entry",
          opening: %{type: "text", text: "E"}
        },
        "caller" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "assistant" => %{
          type: "agent",
          prompt: "Answer briefly.",
          first_message: %{mode: "wait_for_input"},
          tools: %{},
          transfers: []
        }
      }
    }
  end
end
