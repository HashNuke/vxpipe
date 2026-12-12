defmodule Vxpipe.CallEngine.ProcessNames.RegistryAdapter do
  @moduledoc false
  @behaviour Vxpipe.CallEngine.ProcessNames
  alias Vxpipe.CallEngine.RoomRegistry

  @impl true
  def register_name(key, pid), do: Registry.register_name({RoomRegistry, key}, pid)
  @impl true
  def unregister_name(key), do: Registry.unregister_name({RoomRegistry, key})
  @impl true
  def whereis_name(key), do: Registry.whereis_name({RoomRegistry, key})
  @impl true
  def send(key, message), do: Registry.send({RoomRegistry, key}, message)

  @impl true
  def register(key, value) do
    case Registry.register(RoomRegistry, key, value) do
      {:ok, _owner} -> :ok
      {:error, {:already_registered, _pid}} = error -> error
    end
  end

  @impl true
  def unregister(key), do: Registry.unregister(RoomRegistry, key)

  @impl true
  def update_value(key, fun), do: Registry.update_value(RoomRegistry, key, fun)

  @impl true
  def unregister_match(key, value), do: Registry.unregister_match(RoomRegistry, key, value)

  @impl true
  def child_spec(_options), do: Registry.child_spec(keys: :unique, name: RoomRegistry)

  @impl true
  def lookup(key) do
    case Registry.lookup(RoomRegistry, key) do
      [{pid, value}] -> {pid, value}
      [] -> nil
    end
  end

  @impl true
  def select(tenant, room, participant) do
    owner = [
      {:"=:=", {:element, 1, :"$1"}, :speech},
      {:"=:=", {:element, 2, :"$1"}, tenant},
      {:"=:=", {:element, 3, :"$1"}, room},
      {:"=:=", {:element, 4, :"$1"}, participant}
    ]

    tts = [{:"=:=", {:tuple_size, :"$1"}, 5}, {:"=:=", {:element, 5, :"$1"}, :tts}]
    sts = [{:"=:=", {:tuple_size, :"$1"}, 5}, {:"=:=", {:element, 5, :"$1"}, :sts}]
    stt = [{:"=:=", {:tuple_size, :"$1"}, 6}, {:"=:=", {:element, 5, :"$1"}, :stt}]

    RoomRegistry
    |> Registry.select(
      for kind <- [tts, sts, stt] do
        {{:"$1", :"$2", :_}, [{:is_tuple, :"$1"} | kind ++ owner], [{{:"$1", :"$2"}}]}
      end
    )
    |> Enum.filter(fn {_key, pid} -> Process.alive?(pid) end)
  end
end
