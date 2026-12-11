defmodule Vxpipe.Gateway.Telephony.KeypadInput do
  @moduledoc false

  require Logger

  alias Vxpipe.CallEngine
  alias Vxpipe.CallEngine.Telephony.Event
  alias Vxpipe.Gateway.Telephony.MediaBinding

  def forward(
        %MediaBinding{} = binding,
        %Event{kind: :dtmf, stream_id: stream} = event,
        :media_stream
      )
      when is_binary(stream) and stream != "" do
    case CallEngine.keypad_input(
           binding.tenant_id,
           binding.room_id,
           binding.incarnation_id,
           binding.participant_id,
           event.digit,
           %{event_id: event.provider_event_id, source: :media_stream}
         ) do
      {:ok, _outcome} ->
        :ok

      {:error, reason} ->
        Logger.warning("Could not forward telephony keypad input: #{inspect(reason)}",
          room_id: binding.room_id
        )

        :ok
    end
  end

  def forward(%MediaBinding{}, %Event{kind: :dtmf}, _source), do: :ok
end
