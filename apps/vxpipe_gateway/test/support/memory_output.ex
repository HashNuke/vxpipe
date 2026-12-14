defmodule Vxpipe.Gateway.MemoryOutput do
  use GenServer

  def start_link(options) do
    GenServer.start_link(__MODULE__, options, name: via(Keyword.fetch!(options, :pipeline_id)))
  end

  defp via(id), do: {:via, Registry, {Vxpipe.Gateway.Media.Registry, {__MODULE__, id}}}
  def push(id, frame), do: GenServer.call(via(id), {:push, frame})

  @impl true
  def init(options) do
    owner = Keyword.fetch!(options, :owner)
    id = Keyword.fetch!(options, :pipeline_id)
    send(owner, {:vxpipe_audio_output_pipeline_ready, id})
    {:ok, {owner, id, Keyword.fetch!(options, :socket_owner)}}
  end

  @impl true
  def handle_call({:push, frame}, _, {owner, id, peer} = state) do
    send(peer, {:memory_audio, frame})
    send(owner, {:vxpipe_audio_output_pipeline_sent, id, frame.timestamp})
    {:reply, :ok, state}
  end
end
