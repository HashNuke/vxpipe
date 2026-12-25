defmodule Vxpipe.Console.ConfiguredTelephonyTransferFixtureTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.FlowDefinition
  alias Vxpipe.CallEngine.Flow.CapabilityRequirements
  alias Vxpipe.Console.Test.ConfiguredTelephonyFixture

  test "transfer publication publishes three distinct sources before any dial" do
    fixture = %ConfiguredTelephonyFixture{
      settings: %{numbers: %{"twilio" => "+15550001001", "telnyx" => "+15550001002"}}
    }

    publication =
      ConfiguredTelephonyFixture.publish_transfer(fixture, fn ^fixture, source ->
        id = make_ref()
        send(self(), {:published_transfer_source, id, source})
        %{flow_id: id, flow_definition: source}
      end)

    assert MapSet.new(Map.keys(publication)) == MapSet.new([:caller, :reception, :destination])

    for {_role, published} <- publication do
      id = published.flow_id
      source = published.flow_definition
      assert_receive {:published_transfer_source, ^id, ^source}
    end

    assert publication.caller.flow_definition.outgoing_call.callee == "human"
    assert publication.reception.flow_definition.incoming_call.caller == "human"
    assert publication.destination.flow_definition.incoming_call.caller == "human"
    refute_received {:published_transfer_source, _, _}
  end

  test "the GPT-Live pair dials with a speech-to-speech handler and a carrier receiver" do
    fixture = %ConfiguredTelephonyFixture{
      settings: %{numbers: %{"twilio" => "+15550001001", "telnyx" => "+15550001002"}}
    }

    sources = ConfiguredTelephonyFixture.sts_sources(fixture, "twilio", "telnyx")

    for {name, source} <- sources do
      assert {:ok, spec} =
               FlowDefinition.new(source, resource_id: "live-sts-#{name}", revision: 1)

      assert CapabilityRequirements.missing_models(spec) == []
    end

    assert {:ok, outgoing} =
             FlowDefinition.new(sources.outgoing, resource_id: "live-sts-outgoing", revision: 1)

    assert CapabilityRequirements.model_type(
             outgoing.participants["assistant"],
             outgoing
           ) == :speech_to_speech

    assert {:ok, incoming} =
             FlowDefinition.new(sources.incoming, resource_id: "live-sts-incoming", revision: 1)

    assert CapabilityRequirements.model_type(incoming.participants["assistant"], incoming) ==
             :llm

    assistant = sources.outgoing.participants["assistant"]

    assert assistant.capabilities.speech_to_speech == %{
             provider: "openai",
             model: "gpt-live-1",
             credential_name: "live-telephony",
             options: %{backend_model: "gpt-6-luna"}
           }

    refute Map.has_key?(assistant.capabilities, :model_inference)
    refute Map.has_key?(assistant.capabilities, :text_to_speech)
    assert assistant.first_message == %{mode: "fixed", text: "Alpha."}
    assert assistant.prompt =~ "Charlie"
    assert sources.outgoing.outgoing_call.callee == "human"
    refute Map.has_key?(sources.outgoing.participants["human"].connection, :number)
    assert sources.incoming.incoming_call.caller == "human"
    assert sources.incoming.participants["assistant"].first_message.text == "Bravo."
  end

  test "the GPT-Live barge-in pair puts a second GPT-Live on the receiving number" do
    fixture = %ConfiguredTelephonyFixture{
      settings: %{numbers: %{"twilio" => "+15550001001", "telnyx" => "+15550001002"}}
    }

    sources = ConfiguredTelephonyFixture.sts_sources(fixture, "twilio", "telnyx", :barge_in)

    for {name, source} <- sources do
      assert {:ok, spec} =
               FlowDefinition.new(source, resource_id: "live-barge-#{name}", revision: 1)

      assert CapabilityRequirements.missing_models(spec) == []

      assert CapabilityRequirements.model_type(spec.participants["assistant"], spec) ==
               :speech_to_speech
    end

    model = sources.outgoing.participants["assistant"]
    assert model.capabilities.speech_to_speech.provider == "openai"
    assert model.prompt =~ "count slowly from one to thirty"
    assert model.prompt =~ "single response"
    assert model.prompt =~ "say only: I have stopped."

    receiver = sources.incoming.participants["assistant"]
    assert receiver.capabilities.speech_to_speech.provider == "openai"
    assert receiver.first_message == %{mode: "generated"}
    assert receiver.prompt =~ "say: Stop counting now"
  end

  test "the GPT-Live long-session pair trades Ping and Pong within a raised call limit" do
    fixture = %ConfiguredTelephonyFixture{
      settings: %{numbers: %{"twilio" => "+15550001001", "telnyx" => "+15550001002"}}
    }

    sources =
      ConfiguredTelephonyFixture.sts_sources(
        fixture,
        "twilio",
        "telnyx",
        {:long_session, 600_000}
      )

    for {name, source} <- sources do
      assert {:ok, spec} =
               FlowDefinition.new(source, resource_id: "live-long-#{name}", revision: 1)

      assert CapabilityRequirements.missing_models(spec) == []
      assert source.limits.max_duration_ms == 780_000
    end

    model = sources.outgoing.participants["assistant"]
    assert model.first_message == %{mode: "fixed", text: "Ping."}
    # The long call proves the session stays alive, not word recognition: Gemini heard the
    # phone's one-syllable "Pong" as "com." or Hindi "haan" and stalled (2026-10-08).
    assert model.prompt =~ "Whenever the other party speaks, reply with exactly: Ping."
    refute model.prompt =~ "says Pong"

    assert sources.incoming.participants["assistant"].prompt =~
             "Whenever the other party speaks, reply with exactly: Pong."

    assert sources.incoming.participants["assistant"].first_message == %{mode: "wait_for_input"}
  end

  test "the barge-in counter waits for the receiving model's audible readiness signal" do
    fixture = %ConfiguredTelephonyFixture{
      settings: %{numbers: %{"telnyx" => "+15550001001", "telnyx-b" => "+15550001002"}}
    }

    for provider <- ["google", "openai"] do
      sources =
        ConfiguredTelephonyFixture.sts_sources(fixture, "telnyx", "telnyx-b", :barge_in, provider)

      assert sources.outgoing.participants["assistant"].first_message ==
               %{mode: "wait_for_input"}

      receiver = sources.incoming.participants["assistant"]
      assert receiver.first_message == %{mode: "generated"}
      assert receiver.prompt =~ "Begin by saying exactly: Ready."
    end
  end

  test "the Gemini phone scenarios select the saved Google STS and retain their contracts" do
    fixture = %ConfiguredTelephonyFixture{
      settings: %{numbers: %{"twilio" => "+15550001001", "telnyx" => "+15550001002"}}
    }

    for scenario <- [:round_trip, :barge_in, {:long_session, 600_000}] do
      sources =
        ConfiguredTelephonyFixture.sts_sources(fixture, "twilio", "telnyx", scenario, "google")

      for {name, source} <- sources do
        assert {:ok, spec} =
                 FlowDefinition.new(source, resource_id: "gemini-#{name}", revision: 1)

        assert CapabilityRequirements.missing_models(spec) == []
      end

      model = sources.outgoing.participants["assistant"]

      assert model.capabilities.speech_to_speech == %{
               provider: "google",
               model: "gemini-3.8-live",
               credential_name: "live-telephony",
               options: %{voice: "Kore", turn_control: "provider"}
             }

      refute Map.has_key?(model.capabilities, :model_inference)
      refute Map.has_key?(model.capabilities, :text_to_speech)

      case scenario do
        :round_trip ->
          assert model.first_message == %{mode: "fixed", text: "Alpha."}
          assert model.prompt =~ "Charlie"

        :barge_in ->
          assert model.prompt =~ "count slowly from one to thirty"
          assert model.prompt =~ "single response"
          receiver = sources.incoming.participants["assistant"]
          assert receiver.capabilities.speech_to_speech.provider == "openai"
          assert receiver.first_message == %{mode: "generated"}
          assert receiver.prompt =~ "Stop counting now"

        {:long_session, _duration} ->
          assert model.first_message == %{mode: "fixed", text: "Ping."}
          assert sources.outgoing.limits.max_duration_ms == 780_000
          assert sources.incoming.limits.max_duration_ms == 780_000

          assert sources.incoming.participants["assistant"].first_message == %{
                   mode: "wait_for_input"
                 }
      end
    end
  end

  test "a Telnyx-to-Telnyx pair dials and receives through the one Telnyx service" do
    fixture = %ConfiguredTelephonyFixture{
      settings: %{numbers: %{"telnyx" => "+15550001002", "telnyx-b" => "+15550001003"}}
    }

    sources = ConfiguredTelephonyFixture.sts_sources(fixture, "telnyx", "telnyx-b")

    for {name, source} <- sources do
      assert {:ok, spec} =
               FlowDefinition.new(source, resource_id: "telnyx-pair-#{name}", revision: 1)

      assert CapabilityRequirements.missing_models(spec) == []
    end

    assert sources.outgoing.participants["human"].connection.service == "live-telnyx"
    incoming = sources.incoming.participants["human"].connection
    assert incoming.service == "live-telnyx"
    assert incoming.number == "+15550001003"
  end

  test "the three-party carrier fixture validates portable receive and private-transfer contracts" do
    fixture = %ConfiguredTelephonyFixture{
      settings: %{numbers: %{"twilio" => "+15550001001", "telnyx" => "+15550001002"}}
    }

    sources = ConfiguredTelephonyFixture.transfer_sources(fixture)

    for {name, source} <- sources do
      assert {:ok, spec} = FlowDefinition.new(source, resource_id: "live-#{name}", revision: 1)
      assert CapabilityRequirements.missing_models(spec) == []
      refute Map.has_key?(source, :wait_sounds)
      assert source.media_policy == %{save_transcripts: true, record_audio: false}
      assert source.limits.max_duration_ms == 90_000

      assert source.participants["assistant"].capabilities.model_inference == %{
               provider: "fixture",
               model: "test:telephony-#{name}"
             }
    end

    assert sources.caller.outgoing_call.callee == "human"

    assert sources.caller.participants["human"].connection == %{
             service: "live-telnyx",
             mode: "dial",
             number: "+15550001001"
           }

    reception = sources.reception
    assert reception.incoming_call == %{caller: "human", handled_by: "assistant"}
    assert reception.participants["human"].connection.service == "live-twilio"
    assert reception.participants["assistant"].transfers == ["support"]
    assert reception.transfer_policy.attempt_timeout_ms == 30_000
    support = reception.participants["support"]
    assert support.type == "human"

    assert support.connection == %{
             service: "live-twilio",
             mode: "dial",
             caller_id: %{type: "incoming_number"},
             number: "+15550001002"
           }

    assert support.transfer_notice == "Private destination check. The transfer code is Delta."
    assert support.capabilities.speech_to_text.provider == "deepgram"
    refute Map.has_key?(support.connection, :number_from_variable)
    assert sources.destination.participants["human"].connection.service == "live-telnyx"
    assert sources.destination.incoming_call.caller == "human"
  end
end
