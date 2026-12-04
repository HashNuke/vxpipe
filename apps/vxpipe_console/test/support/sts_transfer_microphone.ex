defmodule Vxpipe.Console.Test.STSTransferMicrophone do
  @moduledoc "Continuous embedded caller microphone for the hosted STS transfer test."
  use GenServer, restart: :temporary

  alias Vxpipe.CallEngine
  alias Vxpipe.CallEngine.Media.{AudioFrame, PCMResampler}
  alias Vxpipe.CallEngine.TestTransferConnection

  @frame_bytes 640
  @frame_ms 20
  # Low-level line noise keeps real provider input flowing between utterances.
  @quiet :binary.copy(<<8::little-signed-16, -8::little-signed-16>>, 160)

  def start_link(options), do: GenServer.start_link(__MODULE__, options)

  def speak(pid, pcm, pause_ms \\ 0) when rem(pause_ms, @frame_ms) == 0 do
    pause = :binary.copy(@quiet, div(pause_ms, @frame_ms))
    GenServer.call(pid, {:speak, pause <> pcm})
  end

  @impl true
  def init(options) do
    {command, attachment} = options
    send(self(), :tick)
    {:ok, %{command: command, attachment: attachment, audio: <<>>, sequence: 0}}
  end

  @impl true
  def handle_call({:speak, pcm}, _from, %{audio: <<>>} = state) do
    {:reply, :ok, %{state | audio: pcm}}
  end

  def handle_call({:speak, _pcm}, _from, state), do: {:reply, {:error, :speaking}, state}

  @impl true
  def handle_info(:tick, state) do
    {chunk, rest} = next_frame(state.audio)

    result =
      TestTransferConnection.run(state.command, fn ->
        with {:ok, %{format: %{sample_rate: rate}}} <-
               CallEngine.speech_to_speech_input_configuration(state.attachment) do
          {pcm, timestamp} = PCMResampler.resample(chunk, state.sequence * 320, 16_000, rate)

          frame = %AudioFrame{
            tenant_id: state.command.tenant_id,
            room_id: state.command.room_id,
            incarnation_id: state.command.incarnation_id,
            participant_id: state.command.participant_id,
            connection_id: state.command.connection_id,
            track_id: "microphone",
            codec: :linear16,
            sample_rate: rate,
            channels: 1,
            sequence_number: state.sequence,
            timestamp: timestamp,
            payload: pcm,
            received_at: System.monotonic_time(:millisecond)
          }

          caller_frame = %{
            frame
            | sample_rate: 16_000,
              timestamp: state.sequence * 320,
              payload: chunk
          }

          with :ok <- CallEngine.push_audio(state.attachment, caller_frame),
               do: CallEngine.push_speech_to_speech_audio(state.attachment, frame)
        end
      end)

    case result do
      :ok ->
        Process.send_after(self(), :tick, @frame_ms)
        {:noreply, %{state | audio: rest, sequence: state.sequence + 1}}

      {:error, reason} ->
        {:stop, {:microphone_input_failed, reason}, state}
    end
  end

  defp next_frame(<<chunk::binary-size(@frame_bytes), rest::binary>>), do: {chunk, rest}
  defp next_frame(<<>>), do: {@quiet, <<>>}

  defp next_frame(tail),
    do: {tail <> binary_part(@quiet, 0, @frame_bytes - byte_size(tail)), <<>>}
end
