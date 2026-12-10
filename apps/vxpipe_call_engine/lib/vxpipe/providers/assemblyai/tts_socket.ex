defmodule Vxpipe.Providers.AssemblyAI.TTSSocket do
  @moduledoc false
  @behaviour Vxpipe.CallEngine.Speech.Socket
  alias Vxpipe.CallEngine.Speech.Socket
  alias Vxpipe.Providers.AssemblyAI.TTSSession

  def start_link(options),
    do:
      Socket.start_link(
        Keyword.put(options, :connect_mode, :deferred),
        __MODULE__,
        initial_state(
          Keyword.fetch!(options, :owner),
          Keyword.fetch!(options, :connection).sample_rate
        )
      )

  def initial_state(owner, sample_rate),
    do: %{
      owner: owner,
      sample_rate: sample_rate,
      ready?: false,
      shutdown_payload: nil,
      context: nil,
      cancelling?: false,
      flush: nil,
      last: -1,
      controls: []
    }

  def send_control(socket, {:generate, context, payload}),
    do: Socket.send_frame(socket, {:text, payload}, {:generate, context})

  def send_control(socket, {:cancel, context, payload}),
    do: Socket.send_frame(socket, {:text, payload}, {:cancel, context})

  def send_control(socket, payload), do: Socket.send_frame(socket, {:text, payload})
  def close(socket, goodbye), do: Socket.close(socket, goodbye)

  # The socket serializes all writes, including keepalive, cancel and terminate.
  @impl true
  def before_control(state) do
    now = System.monotonic_time(:millisecond)
    recent = Enum.filter(state.controls, &(&1 > now - 1_000))

    if length(recent) >= 20 do
      Process.sleep(List.last(recent) + 1_000 - now)
      before_control(%{state | controls: recent})
    else
      %{state | controls: [now | recent]}
    end
  end

  @impl true
  def handle_sent({:generate, context}, state), do: %{state | context: context}
  def handle_sent({:cancel, context}, state), do: %{state | cancelling?: true, context: context}

  @impl true
  def handle_frame({:text, payload}, state) when byte_size(payload) <= 1_400_000 do
    case JSON.decode(payload) do
      {:ok, message} -> received(message, state)
      _ -> failed(state)
    end
  end

  def handle_frame(_, state), do: failed(state)

  defp received(
         %{
           "type" => "Begin",
           "configuration" => %{
             "model" => "assemblyai-tts-1",
             "sample_rate" => rate,
             "encoding" => "pcm_s16le"
           }
         },
         %{ready?: false, sample_rate: rate} = state
       ) do
    control(%{state | ready?: true, shutdown_payload: ~s({"type":"Terminate"})}, :ready)
  end

  defp received(%{"type" => "Cancelled"}, %{cancelling?: true} = state), do: terminal(state)

  defp received(%{"type" => type, "flush_id" => id} = message, %{ready?: true} = state)
       when type in ["Audio", "FlushDone"] and is_integer(id) and id >= 0 do
    cond do
      id <= state.last -> {:ok, state}
      state.cancelling? -> {:ok, %{state | last: id}}
      is_nil(state.context) or state.flush not in [nil, id] -> failed(state)
      type == "FlushDone" -> terminal(%{state | flush: id})
      true -> audio(message, %{state | flush: id})
    end
  end

  defp received(%{"type" => "WordBoundaries"}, state), do: {:ok, state}
  defp received(_, state), do: failed(state)

  defp audio(message, state) do
    with %{"audio" => encoded} when is_binary(encoded) <- message,
         {:ok, pcm} <- Base.decode64(encoded),
         {:audio, pcm} <- TTSSession.validate_audio(pcm) do
      reference = make_ref()

      send(
        state.owner,
        {:vxpipe_tts_transport, self(), {:audio, reference, {state.context, pcm}}}
      )

      {:await, reference, state}
    else
      _ -> failed(state)
    end
  end

  defp terminal(state) do
    next = %{
      state
      | last: max(state.last, state.flush || -1),
        flush: nil,
        context: nil,
        cancelling?: false
    }

    kind = if state.cancelling?, do: :cancelled, else: :final
    control(next, {kind, state.context})
  end

  @impl true
  def handle_disconnect(_, state), do: failed(state)
  @impl true
  def handle_peer_close(_, state), do: failed(state)
  defp failed(state), do: control(state, {:error, :provider_failure})

  defp control(state, event) do
    send(state.owner, {:vxpipe_tts_transport, self(), {:control, event}})
    {:ok, state}
  end
end
