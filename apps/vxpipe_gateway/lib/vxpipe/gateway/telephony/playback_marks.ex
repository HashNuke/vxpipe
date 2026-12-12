defmodule Vxpipe.Gateway.Telephony.PlaybackMarks do
  @moduledoc false

  alias Vxpipe.CallEngine.Telephony.Event

  @derive {Inspect, only: []}
  defstruct pending: nil, briefing_receipt: nil

  def command(%__MODULE__{pending: pending}, _provider, _stream, action, _receiver, _request)
      when action in [:drain, :briefing_drain] and not is_nil(pending), do: {:error, :busy}

  def command(%__MODULE__{} = state, provider, stream, action, receiver, request)
      when action in [:drain, :briefing_drain, :clear] and is_pid(receiver) and
             is_reference(request) do
    if state.pending, do: reply(state.pending, {:error, :cleared})
    name = "vxpipe-" <> Base.url_encode64(:crypto.strong_rand_bytes(16), padding: false)
    mark = envelope(provider, stream, "mark") |> Map.put("mark", %{"name" => name})
    frames = if action == :clear, do: [envelope(provider, stream, "clear"), mark], else: [mark]

    state = %{
      state
      | pending: %{name: name, receiver: receiver, request: request, action: action}
    }

    {:ok, Enum.map(frames, &{:text, JSON.encode!(&1)}), state}
  end

  def acknowledge(%__MODULE__{pending: %{name: name} = pending} = state, name) do
    reply(pending, :ok)

    receipt =
      if pending.action == :briefing_drain, do: pending.request, else: state.briefing_receipt

    %{state | pending: nil, briefing_receipt: receipt}
  end

  def acknowledge(%__MODULE__{} = state, _name), do: state

  def stamp_dtmf(marks, %Event{kind: :dtmf} = event),
    do: %{event | briefing_receipt: marks.briefing_receipt}

  def stamp_dtmf(_marks, %Event{} = event), do: event

  defp envelope(:twilio, stream, event), do: %{"event" => event, "streamSid" => stream}
  defp envelope(:telnyx, _stream, event), do: %{"event" => event}

  defp reply(pending, result),
    do: send(pending.receiver, {:vxpipe_playback_ack, pending.request, result})
end
