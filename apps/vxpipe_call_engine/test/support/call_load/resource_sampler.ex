defmodule Vxpipe.CallEngine.CallLoad.ResourceSampler do
  @moduledoc "Samples all active benchmark rooms in one sweep, then waits before the next."
  use GenServer

  alias Vxpipe.CallEngine.CallLoad.Room

  @interval_ms 100

  def start_link, do: GenServer.start_link(__MODULE__, %{})

  def register(pid, context),
    do: GenServer.call(pid, {:register, self(), context.root, context.sink, context.connection})

  def finish(pid), do: GenServer.call(pid, {:finish, self()})

  @impl true
  def init(rooms) do
    schedule()
    {:ok, rooms}
  end

  @impl true
  def handle_call({:register, owner, root, sink, connection}, _from, rooms) do
    room = %{
      root: root,
      owner: owner,
      helpers: [sink, connection],
      samples: 0,
      mailbox: 0,
      memory: 0,
      exceeded: false
    }

    room = snapshot(room, :erlang.memory(:total))
    {:reply, :ok, Map.put(rooms, owner, Map.put(room, :initial, room.mailbox))}
  end

  def handle_call({:finish, owner}, _from, rooms) do
    {room, rooms} = Map.pop!(rooms, owner)
    {:reply, snapshot(room, :erlang.memory(:total)), rooms}
  end

  @impl true
  def handle_info(:sample, rooms) do
    memory = :erlang.memory(:total)
    rooms = Map.new(rooms, fn {owner, room} -> {owner, snapshot(room, memory)} end)
    schedule()
    {:noreply, rooms}
  end

  defp schedule, do: Process.send_after(self(), :sample, @interval_ms)

  defp snapshot(room, vm_memory) do
    {mailbox, memory} =
      Enum.reduce([room.owner | room.helpers] ++ Room.members(room.root), {0, 0}, fn pid,
                                                                                     {queue,
                                                                                      bytes} ->
        case Process.info(pid, [:message_queue_len, :memory]) do
          nil ->
            {queue, bytes}

          info ->
            {queue + Keyword.fetch!(info, :message_queue_len),
             bytes + Keyword.fetch!(info, :memory)}
        end
      end)

    exceeded = mailbox > 2_000 or memory > 128_000_000 or vm_memory > 1_000_000_000
    if exceeded and not room.exceeded, do: send(room.owner, :load_resource_bound)

    %{
      room
      | samples: room.samples + 1,
        mailbox: max(room.mailbox, mailbox),
        memory: max(room.memory, memory),
        exceeded: room.exceeded or exceeded
    }
  end
end
