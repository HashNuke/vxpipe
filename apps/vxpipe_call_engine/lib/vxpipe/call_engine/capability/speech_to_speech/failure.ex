defmodule Vxpipe.CallEngine.Capability.SpeechToSpeech.Failure do
  @moduledoc false

  require Logger

  # A sink or speech adapter may supply arbitrary terms, including private content.
  @reasons ~w(audio_output_failed busy cleared clearing closed command_timeout consumer_lost
              credit_timeout draining event_overflow held initialization_failed interrupted
              invalid_frame invalid_output_reply lease_lost moderation not_owner output_unavailable
              owner_lost pipeline_unavailable reseed_failed session_failed sink_unavailable
              stale_audio stale_output_generation startup_timeout timeout unsupported_audio
              wrong_connection wrong_incarnation wrong_room wrong_tenant wrong_turn)a

  def report(stage, reason)
      when stage in [:validation, :push, :credit, :finish, :session_closed] do
    safe_reason = if reason in @reasons, do: reason, else: :unknown
    Logger.warning("Speech-to-speech failure stage=#{stage} reason=#{safe_reason}")
  end
end
