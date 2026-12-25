defmodule Vxpipe.Console.Test.SavedMCPTelephonyCase do
  @moduledoc false

  import ExUnit.Assertions
  import Vxpipe.Console.Test.SavedMCPRuntimeCase

  alias Vxpipe.Calls

  alias Vxpipe.Console.Test.{
    ManagedPhoneCall,
    SavedMCPLegacyAdmission,
    SavedMCPWireConnectionProvider
  }

  alias Vxpipe.Gateway.CallAdmission
  alias Vxpipe.Gateway.Telephony.CallIngress

  def configure(c) do
    configure_admission(c.options)

    options =
      Keyword.put(c.options, :remote_mcp_connection_provider, SavedMCPWireConnectionProvider)

    ManagedPhoneCall.configure(%{c | options: options},
      prepare_endpoint: &legacy_options(&1, Map.get(c, :legacy, false)),
      verify: &assert_private_absent/2
    )
  end

  def incoming(c, published) do
    active = ManagedPhoneCall.incoming(c, published)

    if Map.get(c, :legacy, false) do
      id = active.call.id
      assert_receive {:saved_mcp_legacy_started, ^id}
    end

    active
  end

  defdelegate outgoing(c, published), to: ManagedPhoneCall
  defdelegate model_input(c, active, sequence, text), to: ManagedPhoneCall
  defdelegate close(c, active), to: ManagedPhoneCall

  def publish(c, direction) do
    source = phone_source(c.connection.id, direction)
    assert {:ok, draft} = Calls.save_flow(c.tenant, source, c.options)
    assert draft.validation_errors == []

    assert {:ok, published} =
             Calls.publish_flow(c.tenant, draft.flow_id, draft.revision, c.options)

    published
  end

  def tool_result(c, active, id) do
    ManagedPhoneCall.settle_speech(c, active, "Checking records.")
    assert_receive {:test_agent_runtime_stream, provider, result}, 5_000
    assert_private_absent(c, result)

    assert Enum.any?(result.messages, fn message ->
             message.role == :tool and message.tool_call_id == id and
               JSON.decode!(message.content) == %{"invocation_id" => id, "status" => "running"}
           end)

    {provider, result}
  end

  def finish_speech(c, active, provider, text) do
    reply_text(provider, text)
    ManagedPhoneCall.settle_speech(c, active, text)
  end

  defp legacy_options(options, false), do: options

  defp legacy_options(options, true) do
    endpoint = Vxpipe.Gateway.HTTP.Endpoint.init(options)
    {CallIngress, handler} = endpoint.router.telephony.handler
    {CallAdmission, configured} = Keyword.fetch!(handler, :backend)

    configured =
      configured |> Keyword.delete(:managed_cleanup) |> Keyword.put(:legacy_observer, self())

    Keyword.update!(options, :telephony, fn telephony ->
      Keyword.put(
        telephony,
        :handler,
        {CallIngress, backend: {SavedMCPLegacyAdmission, configured}}
      )
    end)
  end

  defp phone_source(id, direction) do
    original = source(id)
    connection = %{service: "saved-phone", number: "+15550001000"}

    connection =
      if direction == :incoming,
        do: Map.merge(connection, %{mode: "receive", admission: "start_call"}),
        else: connection |> Map.delete(:number) |> Map.put(:mode, "dial")

    caller = %{
      type: "human",
      connection: connection
    }

    caller_stt = %{
      provider: "deepgram",
      model: "flux-general-multi",
      credential_name: "saved-phone",
      options: %{encoding: "opus", sample_rate: 16_000}
    }

    assistant =
      put_in(original.participants["assistant"].capabilities[:text_to_speech], %{
        provider: "deepgram",
        model: "flux-test-voice",
        credential_name: "saved-phone",
        options: %{encoding: "linear16", sample_rate: 48_000}
      })

    source = %{
      schema_version: Vxpipe.CallEngine.FlowDefinition.schema_version(),
      defaults: %{model_type: "llm", capabilities: %{speech_to_text: caller_stt}},
      wait_sounds: nil,
      participants: Map.put(assistant.participants, "caller", caller),
      limits: %{max_duration_ms: 60_000}
    }

    if direction == :incoming,
      do: Map.put(source, :incoming_call, %{caller: "caller", handled_by: "assistant"}),
      else:
        Map.put(source, :outgoing_call, %{
          callee: "caller",
          handled_by: "assistant",
          ring_timeout_ms: 15_000
        })
  end
end
