defmodule Vxpipe.Providers.AssemblyAI.TTSSession do
  @moduledoc false
  @behaviour Vxpipe.CallEngine.Speech.TTSProvider
  @behaviour Vxpipe.CallEngine.Speech.ContextTTSProvider
  alias Vxpipe.CallEngine.Speech.{ContextTTSSession, Descriptor}
  alias Vxpipe.Providers.AssemblyAI.TTS

  @impl true
  defdelegate models(), to: Vxpipe.Providers.AssemblyAI.TTS

  @impl true
  def configure(options) do
    with {:ok, public} <- TTS.public_options(options) do
      Descriptor.new(
        kind: :tts,
        settings: public,
        format: %{
          encoding: :linear16,
          container: :raw,
          channels: 1,
          byte_order: :little,
          signed?: true,
          sample_rate: public.sample_rate
        },
        usage_identity: %{
          provider: :assemblyai,
          model: public.model,
          provenance: :locally_measured
        },
        readiness: :provider_acknowledged,
        endpointing: :none,
        cache_identity:
          :crypto.hash(:sha256, :erlang.term_to_binary({:assemblyai_tts, 1, public}))
      )
    end
  end

  @impl true
  def start_link(options),
    do:
      ContextTTSSession.start_link(
        options,
        __MODULE__,
        {Vxpipe.Providers.AssemblyAI.TTSSocket, 1500}
      )

  @impl true
  defdelegate speak(pid, reference, text), to: ContextTTSSession
  @impl true
  defdelegate cancel(pid, reference, playback), to: ContextTTSSession
  @impl true
  defdelegate close(pid), to: ContextTTSSession
  @impl true
  defdelegate validate_text(text), to: TTS

  @impl true
  def request_configuration(%TTS{} = config) do
    configure(TTS.settings(config))
  end

  def request_configuration(_config), do: {:error, :invalid_configuration}

  @impl true
  defdelegate connection_options(config), to: TTS
  @impl true
  def new_context_id, do: {:ok, Base.encode16(:crypto.strong_rand_bytes(12))}
  @impl true
  def open_utterance(_config, context, text),
    do: [
      {:generate, context, JSON.encode!(%{type: "Generate", text: text})},
      ~s({"type":"Flush"})
    ]

  @impl true
  def close_utterance(_config, _context), do: ~s({"type":"Flush"})
  @impl true
  def cancel_utterance(_config, context), do: {:cancel, context, ~s({"type":"Cancel"})}
  @impl true
  def close_socket(_config), do: ~s({"type":"Terminate"})
  @impl true
  def keepalive_payload(_config, _context), do: ~s({"type":"KeepAlive"})
  @impl true
  def validate_audio(pcm)
      when is_binary(pcm) and byte_size(pcm) in 2..1_048_576 and rem(byte_size(pcm), 2) == 0,
      do: {:audio, pcm}

  def validate_audio(_), do: {:error, :invalid_audio}
end
