defmodule Vxpipe.Gateway.TestSIPCall do
  @moduledoc "Own both QA legs independently of the test assertions and the tone sender."
  use GenServer, restart: :temporary

  alias Vxpipe.Gateway.Telephony.DirectOwner

  # Allow the direct owner's five-second deadline to run before failing the test.
  @end_timeout 6_000
  @call_limit 30_000

  def start_link(args), do: GenServer.start_link(__MODULE__, args)

  def attach(guard, direction, pid, binding),
    do: GenServer.call(guard, {:attach, direction, pid, binding})

  def hangup(guard, id), do: GenServer.call(guard, {:hangup, id})

  def close(guard), do: GenServer.call(guard, :close, @end_timeout + 1_000)

  @impl true
  def init({observer, stop}) do
    Process.send_after(self(), :deadline, @call_limit)
    send(self(), :check_stop)

    {:ok,
     %{
       observer: observer,
       monitor: Process.monitor(observer),
       stop: stop,
       legs: %{},
       closing: false,
       waiter: nil,
       result: :ok
     }}
  end

  @impl true
  def handle_call({:attach, direction, pid, binding}, _, state) do
    if state.closing or File.exists?(state.stop) do
      {:reply, {:error, :stopping}, state}
    else
      if direction == :outgoing do
        # No INVITE before DirectOwner.attach. Allow for small carrier clock skew.
        since = DateTime.add(DateTime.utc_now(:second), -3, :second)
        File.write!(state.stop <> ".started", DateTime.to_iso8601(since))
      end

      handle = DirectOwner.attach(pid, direction, binding)
      {:reply, :ok, put_in(state.legs[binding.client_state_leg_id], {handle, binding})}
    end
  end

  def handle_call({:event, event}, {pid, _}, state) do
    case Map.fetch(state.legs, event.leg_id) do
      {:ok, {{^pid, monitor}, _}} ->
        if event.kind == :answered, do: File.touch!(state.stop <> ".answered")
        send(state.observer, {:sip_event, event})

        if event.kind == :ended do
          Process.demonitor(monitor, [:flush])
          {:reply, :ok, retire(state, event.leg_id)}
        else
          {:reply, :ok, state}
        end

      _ ->
        {:reply, {:error, :unowned}, state}
    end
  end

  def handle_call({:hangup, id}, _, state) do
    case Map.fetch(state.legs, id) do
      {:ok, leg} ->
        request_end(leg)
        {:reply, :ok, state}

      :error ->
        {:reply, {:error, :ended}, state}
    end
  end

  def handle_call(:close, _, %{legs: legs} = state) when map_size(legs) == 0,
    do: {:reply, state.result, state}

  def handle_call(:close, from, state) do
    Process.send_after(self(), :unconfirmed, @end_timeout)
    {:noreply, stop_legs(%{state | waiter: from})}
  end

  @impl true
  def handle_info(:check_stop, state) do
    if File.exists?(state.stop) do
      {:noreply, stop_legs(state)}
    else
      Process.send_after(self(), :check_stop, 200)
      {:noreply, state}
    end
  end

  def handle_info(:deadline, state), do: {:noreply, stop_legs(state)}

  def handle_info({:DOWN, ref, :process, _, _}, %{monitor: ref} = state),
    do: {:noreply, stop_legs(state)}

  def handle_info({:DOWN, ref, :process, pid, _}, state) do
    case Enum.find(state.legs, fn {_, {handle, _}} -> handle == {pid, ref} end) do
      nil ->
        {:noreply, state}

      {id, _} ->
        send(state.observer, :unconfirmed_sip_end)
        {:noreply, state |> unknown() |> retire(id) |> stop_legs()}
    end
  end

  def handle_info(:unconfirmed, %{waiter: from} = state) when not is_nil(from) do
    state = unknown(state)
    GenServer.reply(from, state.result)
    {:noreply, %{state | waiter: nil}}
  end

  def handle_info(_, state), do: {:noreply, state}

  defp unknown(state), do: %{state | result: {:error, :unconfirmed_sip_end}}

  defp retire(state, id) do
    state = %{state | legs: Map.delete(state.legs, id)}

    if state.waiter && map_size(state.legs) == 0 do
      GenServer.reply(state.waiter, state.result)
      %{state | waiter: nil}
    else
      state
    end
  end

  defp stop_legs(%{closing: true} = state), do: state

  defp stop_legs(state) do
    Enum.each(state.legs, fn {_, leg} -> request_end(leg) end)
    %{state | closing: true}
  end

  defp request_end({handle, binding}), do: DirectOwner.request_end(handle, binding, :hangup)
end
