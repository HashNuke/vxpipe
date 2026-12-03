defmodule Vxpipe.MCP.HouseGetWorker do
  @moduledoc false
  use GenServer

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

  @impl true
  def init(opts), do: {:ok, %{base: Keyword.fetch!(opts, :base), operation: nil, watcher: nil}}

  @impl true
  def handle_cast(:listen, state) do
    case McpHouse.Client.open_session_stream(state.base, on_notification: fn _ -> :ok end) do
      {:ok, operation} ->
        receiver = self()

        {:ok, watcher} =
          Task.start_link(fn ->
            send(receiver, {:stream_finished, McpHouse.Client.await(operation, :infinity)})
          end)

        {:noreply, %{state | operation: operation, watcher: watcher}}

      {:error, _} ->
        {:stop, :normal, state}
    end
  end

  @impl true
  def handle_info({:stream_finished, {:error, reason}}, state)
      when reason in [{:http, 404}, :session_expired] and is_binary(state.base.session_id),
      do: {:stop, {:shutdown, :session_expired}, state}

  def handle_info({:stream_finished, _result}, state), do: {:stop, :normal, state}

  @impl true
  def handle_call(:get_operation, _from, state), do: {:reply, {:ok, state.operation}, state}

  @impl true
  def format_status(status), do: Map.new(status, fn {key, _} -> {key, :redacted} end)
end
