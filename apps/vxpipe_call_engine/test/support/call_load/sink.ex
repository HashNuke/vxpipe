defmodule Vxpipe.CallEngine.CallLoad.Sink do
  @moduledoc "Clock-paced, bounded local PCM consumer for comparative call loads."
  use GenServer

  alias Vxpipe.CallEngine.CallLoad.Playback
  alias Vxpipe.CallEngine.Provider.MorseCode.{Config, Decoder}

  def start_link(options), do: GenServer.start_link(__MODULE__, options)
  def stats(pid), do: GenServer.call(pid, :stats)

  @impl true
  def init(options) do
    {:ok, config} = Config.new(unit_duration_ms: 20, sample_rate: 48_000)

    {:ok,
     %{
       observer: Keyword.fetch!(options, :observer),
       clock: Keyword.get(options, :clock, fn -> System.monotonic_time(:microsecond) / 1_000 end),
       schedule_finish:
         Keyword.get(options, :schedule_finish, fn message, delay ->
           Process.send_after(self(), message, delay)
         end),
       config: config,
       active: nil,
       stats: %{
         received_chunks: 0,
         rejected_chunks: 0,
         interrupted_chunks: 0,
         cleared_chunks: 0,
         decoded_replies: 0,
         incorrect_replies: 0,
         completed_playbacks: 0
       }
     }}
  end

  @impl true
  def handle_call(:stats, _from, state), do: {:reply, state.stats, state}

  def handle_call({:vxpipe_audio_output, frame}, _from, state) do
    now = state.clock.()
    active = state.active || new_turn(frame, state.config, now)

    with true <-
           frame.codec == :linear16 and frame.channels == 1 and
             frame.sample_rate in [16_000, 48_000] and frame.sample_rate == active.rate and
             frame.audio_scope == active.scope,
         true <- active.turn == frame.correlation_id,
         {:ok, ledger} <-
           Playback.accept(active.ledger, byte_size(frame.payload), frame.sample_rate, now),
         {:ok, decoder, events} <- decode(active.decoder, frame.payload) do
      if state.active == nil do
        if active.decoder, do: notify(state, {:first_audio, frame.correlation_id, now})
        send(frame.reply_to, {:vxpipe_audio_playback, self(), frame.correlation_id, :started})
      end

      active = %{
        active
        | ledger: ledger,
          decoder: decoder,
          chunks: [ledger.total_ms | active.chunks]
      }

      state = %{state | active: active}
      {:reply, :ok, record_reply(state, decoder, events)}
    else
      _ ->
        {:reply, {:error, :output_bound_or_format},
         update_in(state.stats.rejected_chunks, &(&1 + 1))}
    end
  end

  def handle_call(
        {:vxpipe_audio_output_finish, turn, callback},
        _from,
        %{active: %{turn: turn}} = state
      ) do
    delay = max(0, ceil(state.active.ledger.due - state.clock.()))
    state.schedule_finish.({:finish, state.active.token}, delay)
    {:reply, :ok, put_in(state.active.callback, callback)}
  end

  def handle_call(
        {:vxpipe_audio_output_interrupt, turn, _callback},
        _from,
        %{active: %{turn: turn}} = state
      ) do
    played = Playback.played_ms(state.active.ledger, state.clock.())
    dropped = Enum.count(state.active.chunks, &(&1 > played))
    if state.active.decoder, do: notify(state, {:sink_interrupted, turn, state.clock.()})
    state = record_chunks(state, :interrupted_chunks, dropped)
    {:reply, {:ok, played}, %{state | active: nil}}
  end

  def handle_call({:vxpipe_audio_output_interrupt, _, _}, _from, state),
    do: {:reply, {:error, :wrong_turn}, state}

  def handle_call(:vxpipe_audio_output_clear, _from, %{active: nil} = state),
    do: {:reply, {:ok, 0}, state}

  def handle_call(:vxpipe_audio_output_clear, _from, state) do
    played = Playback.played_ms(state.active.ledger, state.clock.())
    dropped = Enum.count(state.active.chunks, &(&1 > played))
    state = record_chunks(state, :cleared_chunks, dropped)
    {:reply, {:ok, played}, %{state | active: nil}}
  end

  def handle_call(:vxpipe_audio_output_drain, _from, state), do: {:reply, :ok, state}
  def handle_call({:vxpipe_audio_output_hold, _}, _from, state), do: {:reply, :ok, state}
  def handle_call({:vxpipe_audio_output_release, _}, _from, state), do: {:reply, :ok, state}
  def handle_call({:vxpipe_bind_recording_egress, _}, _from, state), do: {:reply, :ok, state}

  @impl true
  def handle_info({:finish, token}, %{active: %{token: token} = active} = state) do
    played = Playback.played_ms(active.ledger, state.clock.())
    send(active.callback, {:vxpipe_audio_playback, self(), active.turn, {:completed, played}})
    if active.decoder, do: notify(state, {:playback_ack, active.turn, state.clock.()})
    state = record_chunks(state, :completed_playbacks, 1)
    {:noreply, %{state | active: nil}}
  end

  def handle_info({:finish, _old}, state), do: {:noreply, state}

  defp new_turn(frame, config, now) do
    {rate, decoder} =
      if frame.audio_scope == :private do
        {frame.sample_rate, nil}
      else
        {:ok, decoder} = Decoder.new(config)
        {config.sample_rate, decoder}
      end

    %{
      turn: frame.correlation_id,
      callback: frame.reply_to,
      ledger: Playback.new(now),
      scope: frame.audio_scope,
      rate: rate,
      decoder: decoder,
      chunks: [],
      token: make_ref()
    }
  end

  # Entry's wait sound and cue use the same paced playout ledger as speech.
  # Only conversational Morse contributes to the measured workload.
  defp decode(nil, _payload), do: {:ok, nil, []}
  defp decode(decoder, payload), do: Decoder.push(decoder, payload)

  defp record_reply(state, nil, _events), do: state

  defp record_reply(state, _decoder, events) do
    decoded = Enum.count(events, &match?({:final, _}, &1))

    incorrect =
      Enum.count(events, fn
        {:final, text} -> text != "RECEIVED HI"
        _ -> false
      end)

    state = update_in(state.stats.received_chunks, &(&1 + 1))
    state = update_in(state.stats.decoded_replies, &(&1 + decoded))
    update_in(state.stats.incorrect_replies, &(&1 + incorrect))
  end

  defp record_chunks(%{active: %{decoder: nil}} = state, _stat, _count), do: state
  defp record_chunks(state, stat, count), do: update_in(state.stats[stat], &(&1 + count))

  defp notify(state, event), do: send(state.observer, {:call_load, event})
end
