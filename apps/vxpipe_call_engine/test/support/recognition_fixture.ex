defmodule Vxpipe.CallEngine.RecognitionFixture do
  @moduledoc false

  @path Path.expand("../fixtures/speech/quick-brown-fox_16k_mono_s16le.pcm", __DIR__)

  def sentence_pcm, do: File.read!(@path)

  def sentence_recognized?(transcript) do
    Regex.match?(~r/\bbrown fox\b.*\blazy dog\b/i, transcript)
  end
end
