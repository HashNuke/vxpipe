defmodule Vxpipe.CallEngine.Flow.OpeningAudio do
  @moduledoc """
  A validated source for audio played before participant media is admitted.

  The opening lives on the Entry participant and carries no voice. The custom
  inspection keeps configured text and URLs out of routine process logs.
  """

  alias Vxpipe.CallEngine.FlowValidation

  @derive {Inspect, only: [:type]}
  @enforce_keys [:type]
  defstruct [:type, :text, :url]

  @type t ::
          %__MODULE__{
            type: :text,
            text: String.t(),
            url: nil
          }
          | %__MODULE__{type: :file_url, text: nil, url: String.t()}

  @code :invalid_flow
  @message "The flow is invalid."
  @path ["participants", "__entry__", "opening"]

  @spec new(nil | map()) :: {:ok, nil | t()} | {:error, Vxpipe.CallEngine.Error.t()}
  def new(nil), do: {:ok, nil}

  def new(value) when is_map(value) do
    with {:ok, input} <-
           FlowValidation.normalize_map(
             value,
             [:type, :text, :url],
             @code,
             @message,
             @path
           ),
         {:ok, type_input} <-
           FlowValidation.fetch(input, :type, @code, @message, @path),
         {:ok, type} <-
           FlowValidation.enum(
             type_input,
             [text: "text", file_url: "file_url", none: "none"],
             @code,
             @message,
             @path ++ ["type"]
           ) do
      build(type, input)
    end
  end

  def new(_value) do
    FlowValidation.invalid(@code, @message, @path, "must be an object")
  end

  defp build(:none, input) do
    with :ok <- reject_present(input, :text),
         :ok <- reject_present(input, :url) do
      {:ok, nil}
    end
  end

  defp build(:text, input) do
    with :ok <- reject_present(input, :url),
         {:ok, text_input} <-
           FlowValidation.fetch(input, :text, @code, @message, @path),
         {:ok, text} <-
           FlowValidation.string(
             text_input,
             @code,
             @message,
             @path ++ ["text"],
             maximum: 4_096
           ) do
      {:ok, %__MODULE__{type: :text, text: text, url: nil}}
    end
  end

  defp build(:file_url, input) do
    with :ok <- reject_present(input, :text),
         {:ok, url_input} <-
           FlowValidation.fetch(input, :url, @code, @message, @path),
         {:ok, url} <- valid_https_url(url_input) do
      {:ok, %__MODULE__{type: :file_url, text: nil, url: url}}
    end
  end

  defp reject_present(input, key) do
    if Map.has_key?(input, key) do
      invalid([Atom.to_string(key)], "is not supported for this opening audio type")
    else
      :ok
    end
  end

  defp valid_https_url(value) do
    with {:ok, url} <-
           FlowValidation.string(
             value,
             @code,
             @message,
             @path ++ ["url"],
             maximum: 2_048
           ),
         %URI{scheme: "https", host: host, userinfo: nil, fragment: nil} when is_binary(host) <-
           URI.parse(url),
         true <- String.trim(host) != "" do
      {:ok, url}
    else
      _invalid -> invalid(["url"], "must be an HTTPS URL without credentials or a fragment")
    end
  end

  defp invalid(relative_path, reason) do
    FlowValidation.invalid(@code, @message, @path ++ relative_path, reason)
  end
end
