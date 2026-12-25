defmodule Vxpipe.Calls.STSTransferPublicationTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Calls.{Administration, FlowAuthoring, InstallationOperator, TestMemoryRepository}

  setup do
    repo = start_supervised!(TestMemoryRepository)

    options = [
      credential_repository: TestMemoryRepository.credential_repository(repo),
      flow_repository: TestMemoryRepository.flow_repository(repo),
      registries: %{host_tools: %{}}
    ]

    {:ok, tenant, _} = Administration.bootstrap_tenant("STS destinations", [:admin], options)
    %{tenant: tenant.key, options: options}
  end

  test "publication reports each authored edge to a different externally controlled agent", ctx do
    for mode <- ["external", "hybrid"] do
      input = source(mode)
      action = %{type: "transfer", participant: "alternate"}

      input =
        input
        |> put_in([:participants, "handler", :transfers], ["alternate"])
        |> put_in([:participants, "handler", :keypad_actions], %{caller: %{"3" => action}})
        |> put_in([:participants, "__entry__", :keypad_actions], %{caller: %{"*" => action}})
        |> put_in([:participants, "caller", :keypad_actions], %{self: %{"#" => action}})

      assert {:error, {:flow_not_publishable, issues}} = publish(input, ctx)
      projected = Vxpipe.Calls.FlowErrors.validation_errors(issues)
      assert Enum.map(projected, & &1.path) == Enum.map(issues, & &1["details"]["path"])
      assert Enum.all?(projected, &String.contains?(&1.reason, "alternate"))
      assert Enum.all?(issues, &(&1["details"]["target"] == "alternate"))
      paths = Enum.map(issues, & &1["details"]["path"])

      assert Enum.sort(paths) ==
               Enum.sort([
                 ~w(participants handler transfers 0),
                 ~w(participants handler keypad_actions caller 3 participant),
                 ~w(participants __entry__ keypad_actions caller * participant),
                 ~w(participants caller keypad_actions self # participant)
               ])
    end
  end

  test "Entry can hand off to the initial agent and unused external agents can publish", ctx do
    assert {:ok, _} = publish(source("external"), ctx)
  end

  test "a provider-controlled destination can override an inherited external profile", ctx do
    input =
      source("external")
      |> put_in([:participants, "handler", :transfers], ["alternate"])
      |> put_in([:participants, "alternate", :capabilities], %{
        speech_to_speech: native("provider")
      })

    assert {:ok, _} = publish(input, ctx)
  end

  test "file and silent openings publish with a staff voice and no call TTS", ctx do
    staff = %{
      type: "human",
      connection: %{service: "web", mode: "receive", admission: "transfer"},
      capabilities: %{text_to_speech: %{provider: "morse", model: "morse"}}
    }

    for opening <- [
          %{type: "file_url", url: "https://assets.example.org/menu.wav"},
          %{type: "none"}
        ] do
      input =
        source("provider")
        |> put_in([:participants, "staff"], staff)
        |> put_in([:participants, "__entry__", :opening], opening)
        |> put_in([:participants, "__entry__", :capabilities], %{
          text_to_speech: %{
            provider: "deepgram",
            model: "flux-haley-en",
            options: %{encoding: "linear16", sample_rate: 48_000},
            credential_name: "unused"
          }
        })

      assert {:ok, _} = publish(input, ctx)
    end
  end

  defp publish(input, ctx) do
    actor = InstallationOperator.authority()
    assert {:ok, saved} = FlowAuthoring.save(actor, ctx.tenant, input, ctx.options)
    FlowAuthoring.publish(actor, ctx.tenant, saved.flow_id, saved.revision, ctx.options)
  end

  defp source(mode) do
    %{
      schema_version: Vxpipe.CallEngine.FlowDefinition.schema_version(),
      incoming_call: %{caller: "caller", handled_by: "handler"},
      defaults: %{
        model_type: "speech_to_speech",
        capabilities: %{
          speech_to_speech: native(mode),
          speech_to_text: %{provider: "morse", model: "morse"}
        }
      },
      participants: %{
        "__entry__" => %{
          type: "entry",
          on_no_key: "handoff",
          keypad_actions: %{caller: %{"1" => %{type: "transfer", participant: "handler"}}}
        },
        "caller" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "handler" => %{type: "agent", prompt: "Help the caller."},
        "alternate" => %{type: "agent", prompt: "Help with billing."}
      }
    }
  end

  defp native(mode), do: %{provider: "morse", model: "morse", options: %{turn_control: mode}}
end
