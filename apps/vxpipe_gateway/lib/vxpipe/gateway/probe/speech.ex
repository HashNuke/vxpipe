defmodule Vxpipe.Gateway.Probe.Speech do
  @moduledoc "Bounded, owner-scoped speech adapters for 16 kHz diagnostic peers."
  alias Vxpipe.CallEngine.Media.PCMResampler
  alias Vxpipe.CallEngine.Speech.{Audio, Event, Session}

  def format(%{provider: {module, options}}, kind) do
    case module.configure(options) do
      {:ok,
       %{
         kind: ^kind,
         format: %{
           encoding: :linear16,
           container: :raw,
           channels: 1,
           byte_order: :little,
           signed?: true,
           sample_rate: rate
         }
       }}
      when rate in [8000, 16000, 24000, 48000] ->
        {:ok, rate}

      _ ->
        {:error, :speech_unavailable}
    end
  end

  def format(_, _), do: {:error, :speech_unavailable}

  @doc "The listener owner must stop on {:vxpipe_speech_closed, session, reason} for its allocation."
  def listen(scope, runtime), do: open(scope, runtime, :stt)

  def feed({session, rate}, pcm) do
    {input, _} = PCMResampler.resample(pcm, 0, 16000, rate)
    Session.push_audio(session, input)
  end

  def receive_event({session, _}, %Event{session: session} = event) do
    with :ok <- Session.ack(session, event) do
      case event.kind do
        :turn_ended -> {:heard, event.text}
        :failed -> {:error, :speech_failed}
        _ -> :ok
      end
    end
  end

  def synthesize(scope, runtime, text) when is_binary(text) and byte_size(text) in 1..4096 do
    with {:ok, {session, rate}} <- open(scope, runtime, :tts) do
      try do
        with {:ok, request} <- Session.speak(session, text),
             {:ok, pcm} <-
               collect(
                 session,
                 request.ref,
                 rate,
                 <<>>,
                 System.monotonic_time(:millisecond) + 15000
               ) do
          {output, _} = PCMResampler.resample(pcm, 0, rate, 16000)
          {:ok, output}
        end
      after
        Session.close(session)
      end
    end
  end

  def synthesize(_, _, _), do: {:error, :invalid_text}

  defp open(scope, %{provider: {module, options}, provider_private: private} = runtime, kind) do
    with {:ok, rate} <- format(runtime, kind),
         {:ok, session, :starting} <-
           Session.start(scope, provider: module, options: options, private: private, usage: true) do
      case ready(session) do
        :ok ->
          {:ok, {session, rate}}

        error ->
          Session.close(session)
          error
      end
    end
  end

  defp open(_, _, _), do: {:error, :speech_unavailable}

  defp ready(session) do
    receive do
      {:vxpipe_speech, %Event{session: ^session, kind: :ready} = event} ->
        if Session.ack(session, event) == :ok, do: :ok, else: {:error, :speech_failed}

      {:vxpipe_speech, %Event{session: ^session}} ->
        {:error, :speech_failed}

      {:vxpipe_speech_closed, ^session, _} ->
        {:error, :speech_failed}
    after
      10000 -> {:error, :speech_timeout}
    end
  end

  defp collect(session, ref, rate, pcm, deadline) do
    receive do
      {:vxpipe_speech_closed, ^session, _} ->
        {:error, :speech_failed}

      {:vxpipe_speech_audio, %Audio{session: ^session, request_ref: ^ref, payload: data} = audio} ->
        with :ok <- Session.validate_audio(session, audio),
             :ok <- Session.ack_audio(session, audio) do
          append(session, ref, rate, pcm <> data, deadline)
        end

      {:vxpipe_speech, %Event{session: ^session} = event} ->
        with :ok <- Session.ack(session, event) do
          finish(event, session, ref, rate, pcm, deadline)
        end
    after
      max(deadline - System.monotonic_time(:millisecond), 0) -> {:error, :speech_timeout}
    end
  end

  defp append(session, ref, rate, pcm, deadline) do
    if bounded?(byte_size(pcm), rate),
      do: collect(session, ref, rate, pcm, deadline),
      else: {:error, :too_long}
  end

  defp finish(%Event{kind: :completed, request_ref: ref}, _, ref, _, pcm, _) when pcm != <<>>,
    do: {:ok, pcm}

  defp finish(%Event{kind: :input_submitted}, session, ref, rate, pcm, deadline),
    do: collect(session, ref, rate, pcm, deadline)

  defp finish(_, _, _, _, _, _), do: {:error, :speech_failed}
  @doc false
  def bounded?(bytes, rate), do: bytes <= rate * 60
end
