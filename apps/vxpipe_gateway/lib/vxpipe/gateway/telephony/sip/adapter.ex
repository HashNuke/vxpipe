defmodule Vxpipe.Gateway.Telephony.SIP.Adapter do
  @moduledoc false
  @behaviour Vxpipe.CallEngine.Telephony.Adapter
  alias Vxpipe.Gateway.Telephony.SIP.{Incoming, Trunk}

  @number ~r/\A\+[1-9][0-9]{1,14}\z/

  @impl true
  def dial(options, dial) do
    cond do
      dial.from != options[:from] or not valid_number?(dial.from) ->
        {:error, :caller_id_rejected}

      not valid_number?(dial.to) or dial.answering_machine_detection != :disabled ->
        {:error, :invalid_dial}

      true ->
        Trunk.dial(options, dial)
    end
  end

  defp valid_number?(value), do: is_binary(value) and Regex.match?(@number, value)

  @impl true
  def answer(options, request), do: Incoming.request(options, request.leg, :claim)
  @impl true
  def end_leg(options, request), do: Incoming.request(options, request.leg, :decline)

  def input_format, do: %{codec: :pcmu, sample_rate: 8000, channels: 1}

  def media_pipelines do
    alias Vxpipe.Gateway.Telephony.{MediaPipelineSet, SIP}

    {:ok,
     %MediaPipelineSet{
       direct_output: SIP.Output,
       playback_clearer: Vxpipe.Gateway.Media.PlaybackClearer.Noop,
       room_egress: SIP.Egress,
       room_ingress: Vxpipe.Providers.Twilio.AudioIngressPipeline
     }}
  end
end
