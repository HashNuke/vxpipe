defmodule Vxpipe.Providers.Twilio.AudioOutputPipeline do
  @moduledoc """
  Encodes acknowledged direct playout as paced Twilio PCMU media messages.
  """

  use Membrane.Pipeline

  import Membrane.ChildrenSpec

  alias Membrane.Pipeline
  alias Vxpipe.CallEngine.Media.RoomFormat
  alias Vxpipe.Gateway.Media.{PCMSource, PlaybackFrame}
  alias Vxpipe.Providers.Twilio.AudioEgressPipeline.SocketSink
  alias Vxpipe.Providers.Twilio.PCMU.{Downsampler, Encoder}

  @children MapSet.new([:source, :downsampler, :encoder, :realtimer, :sink])

  @spec start_link(keyword()) :: Pipeline.on_start()
  def start_link(options) do
    pipeline_id = Keyword.fetch!(options, :pipeline_id)
    Pipeline.start_link(__MODULE__, options, name: via(pipeline_id))
  end

  @spec push(String.t(), PlaybackFrame.t()) :: :ok | {:error, atom()}
  def push(pipeline_id, %PlaybackFrame{} = frame) do
    Pipeline.call(via(pipeline_id), {:push, frame})
  end

  @impl true
  def handle_init(_context, options) do
    format = RoomFormat.from_options(options)

    raw = Keyword.get(options, :raw_output, false)

    state = %{
      children: if(raw, do: MapSet.new([:source, :realtimer, :sink]), else: @children),
      format: format,
      pipeline_id: Keyword.fetch!(options, :pipeline_id),
      owner: Keyword.fetch!(options, :owner),
      last_sequence_number: nil,
      playing_children: MapSet.new()
    }

    source = child(:source, %PCMSource{sample_rate: format.sample_rate})

    audio =
      if raw,
        do: source,
        else: source |> child(:downsampler, Downsampler) |> child(:encoder, Encoder)

    specification =
      audio
      |> child(:realtimer, Membrane.Realtimer)
      |> child(
        :sink,
        struct!(Keyword.get(options, :sink_module, SocketSink),
          room_sample_rate: format.sample_rate,
          socket_owner: Keyword.fetch!(options, :socket_owner),
          stream_id: Keyword.fetch!(options, :stream_id)
        )
      )

    {[spec: specification], state}
  end

  @impl true
  def handle_child_playing(child, _context, state) do
    playing_children = MapSet.put(state.playing_children, child)

    if MapSet.equal?(playing_children, state.children) do
      send(state.owner, {:vxpipe_audio_output_pipeline_ready, state.pipeline_id})
    end

    {[], %{state | playing_children: playing_children}}
  end

  @impl true
  def handle_call({:push, %PlaybackFrame{} = frame}, _context, state) do
    case validate(frame, state) do
      :ok ->
        state = %{state | last_sequence_number: frame.sequence_number}
        {[notify_child: {:source, {:push, frame}}, reply: :ok], state}

      {:error, reason} ->
        {[reply: {:error, reason}], state}
    end
  end

  @impl true
  def handle_child_notification({:sent, timestamp}, :sink, _context, state) do
    send(state.owner, {:vxpipe_audio_output_pipeline_sent, state.pipeline_id, timestamp})
    {[], state}
  end

  defp validate(%PlaybackFrame{sample_rate: rate}, %{format: format})
       when rate != format.sample_rate,
       do: {:error, :unsupported_audio}

  defp validate(%PlaybackFrame{payload: payload}, %{format: format})
       when byte_size(payload) != format.frame_samples * 2,
       do: {:error, :unsupported_audio}

  defp validate(%PlaybackFrame{sequence_number: sequence, timestamp: timestamp}, %{format: format})
       when timestamp != sequence * format.frame_samples,
       do: {:error, :unaligned_frame}

  defp validate(%PlaybackFrame{sequence_number: sequence}, %{last_sequence_number: previous})
       when not is_nil(previous) and sequence <= previous,
       do: {:error, :stale_sequence}

  defp validate(_frame, _state), do: :ok

  defp via(pipeline_id) do
    {:via, Registry, {Vxpipe.Gateway.Media.Registry, {:twilio_audio_output, pipeline_id}}}
  end
end
