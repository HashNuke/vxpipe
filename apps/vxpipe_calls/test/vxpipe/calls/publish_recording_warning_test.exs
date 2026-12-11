defmodule Vxpipe.Calls.PublishRecordingWarningTest do
  use ExUnit.Case, async: false

  alias Vxpipe.Calls.{Administration, Flows}
  alias Vxpipe.Calls.TestMemoryRepository

  setup do
    repository = start_supervised!(TestMemoryRepository)

    options = [
      credential_repository: TestMemoryRepository.credential_repository(repository),
      flow_repository: TestMemoryRepository.flow_repository(repository),
      registries: %{host_tools: %{}}
    ]

    {:ok, tenant, _} = Administration.bootstrap_tenant("Example", [:admin], options)

    options =
      Keyword.put(
        options,
        :telephony_service_repository,
        Vxpipe.Calls.TestTelephonyServiceRepository.repository([tenant])
      )

    [tenant: tenant, options: options]
  end

  test "publish recalculates storage warning with current capability, not frozen draft", %{
    tenant: tenant,
    options: options
  } do
    source = Map.put(flow_input(), :media_policy, %{record_audio: true})

    # Draft saved when storage available: silent.
    assert {:ok, draft} = Flows.save(tenant.key, source, options)
    assert draft.validation_warnings == []

    # Storage goes away before publish: publish must warn.
    unavailable = Keyword.put(options, :recording_available, false)
    assert {:ok, published} = Flows.publish(tenant.key, draft.flow_id, 1, unavailable)

    assert [%{"code" => "recording_unavailable"}] = published.validation_warnings

    # Re-publish after storage returns: warning clears.
    assert {:ok, republished} = Flows.publish(tenant.key, draft.flow_id, 1, options)
    assert republished.validation_warnings == []
  end

  test "runtime application setting supplies capability when option is omitted", %{
    tenant: tenant,
    options: options
  } do
    source = Map.put(flow_input(), :media_policy, %{record_audio: true})
    previous = Application.fetch_env(:vxpipe_calls, :recording_available)

    try do
      Application.put_env(:vxpipe_calls, :recording_available, false)

      assert {:ok, draft} =
               Flows.save(tenant.key, source, Keyword.delete(options, :recording_available))

      assert [%{"code" => "recording_unavailable"}] = draft.validation_warnings

      Application.put_env(:vxpipe_calls, :recording_available, true)

      assert {:ok, published} =
               Flows.publish(
                 tenant.key,
                 draft.flow_id,
                 1,
                 Keyword.delete(options, :recording_available)
               )

      assert published.validation_warnings == []
    after
      case previous do
        {:ok, value} -> Application.put_env(:vxpipe_calls, :recording_available, value)
        :error -> Application.delete_env(:vxpipe_calls, :recording_available)
      end
    end
  end

  defp flow_input do
    %{
      schema_version: "20261128.01",
      name: "Example",
      incoming_call: %{caller: "caller", handled_by: "assistant"},
      defaults: %{
        model_type: "llm",
        capabilities: %{
          model_inference: %{provider: "fixture", model: "test"},
          text_to_speech: %{provider: "morse", model: "morse"},
          speech_to_text: %{provider: "morse", model: "morse"}
        }
      },
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "assistant" => %{
          type: "agent",
          prompt: "Help.",
          first_message: %{mode: "wait_for_input"},
          tools: %{},
          transfers: []
        }
      }
    }
  end
end
