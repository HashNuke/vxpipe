defmodule Vxpipe.Providers.AssemblyAI.STTSocket do
  @moduledoc false
  @behaviour Vxpipe.CallEngine.Speech.Socket
  alias Vxpipe.CallEngine.Speech.Socket

  def start_link(options) do
    Socket.start_link(Keyword.put(options, :connect_mode, :deferred), __MODULE__, %{
      owner: Keyword.fetch!(options, :owner),
      awaiting_begin?: true,
      shutdown_payload: nil
    })
  end

  def send_audio(socket, audio) when byte_size(audio) in 640..32_000,
    do: Socket.send_frame(socket, {:binary, audio})

  def force_endpoint(socket), do: Socket.send_frame(socket, {:text, ~s({"type":"ForceEndpoint"})})

  def finish_input(socket),
    do: Socket.send_frame(socket, {:text, ~s({"type":"Terminate"})}, :terminated)

  @impl true
  def handle_frame({:text, payload}, %{awaiting_begin?: true} = state)
      when byte_size(payload) <= 262_144 do
    goodbye =
      if match?({:ok, %{"type" => "Begin"}}, JSON.decode(payload)), do: ~s({"type":"Terminate"})

    notify(%{state | awaiting_begin?: false, shutdown_payload: goodbye}, {:message, payload})
  end

  def handle_frame({:text, payload}, state), do: notify(state, {:message, payload})
  def handle_frame(_invalid, state), do: notify(state, {:closed, :invalid_frame})

  @impl true
  def handle_disconnect(_reason, state), do: notify(state, {:closed, :connection_lost})

  @impl true
  def handle_peer_close(status, state), do: notify(state, {:peer_closed, status})

  @impl true
  def handle_sent(:terminated, state), do: %{state | shutdown_payload: nil}

  defp notify(state, event) do
    send(state.owner, {:vxpipe_stt_transport, self(), event})
    {:ok, state}
  end
end
