defmodule Vxpipe.CallEngine.CallSpec.CapabilitySelection do
  @moduledoc false

  alias Vxpipe.CallEngine.{CapabilityCatalog, CallSpecValidation}

  @enforce_keys [:kind, :provider, :model, :credential_name, :options, :provider_options]
  defstruct @enforce_keys ++ [vad: false, languages: []]

  @type kind ::
          :speech_to_text
          | :model_inference
          | :text_to_speech
          | :speech_to_speech
          | :output_speech_to_text
          | :decisions

  @type t :: %__MODULE__{
          kind: kind(),
          provider: String.t(),
          model: String.t(),
          credential_name: String.t() | nil,
          options: map(),
          provider_options: map(),
          languages: [String.t()],
          vad: boolean()
        }

  @code :invalid_call_spec
  @message "The call spec is invalid."
  @fields [:provider, :model, :credential_name, :options, :provider_options]

  def new(input, kind, path) do
    fields = if kind == :speech_to_text, do: @fields ++ [:vad], else: @fields

    fields = if kind in [:model_inference, :decisions], do: fields, else: [:languages | fields]

    with {:ok, input} <- CallSpecValidation.normalize_map(input, fields, @code, @message, path),
         {:ok, provider} <- required_string(input, :provider, path),
         {:ok, model} <- required_string(input, :model, path),
         {:ok, options} <- json_object(Map.get(input, :options, %{}), path ++ ["options"]),
         {:ok, provider_options} <-
           json_object(Map.get(input, :provider_options, %{}), path ++ ["provider_options"]),
         {:ok, credential_name} <- credential_name(input, provider, path),
         {:ok, vad} <- vad(input, kind, path),
         selection <- %__MODULE__{
           kind: kind,
           provider: provider,
           model: model,
           credential_name: credential_name,
           options: options,
           provider_options: provider_options,
           languages: Map.get(input, :languages, []),
           vad: vad
         },
         :ok <- validate_legacy_language(input, options, path),
         :ok <- validate(selection, path) do
      {:ok, selection}
    end
  end

  def validate(%__MODULE__{kind: :model_inference, provider: "inworld"}, path) do
    invalid(path, "Inworld supports speech only. Choose another model provider.")
  end

  def validate(%__MODULE__{} = selection, path) do
    cond do
      not valid_shape?(selection) ->
        invalid(path, "must select a supported provider, model and options")

      not valid_languages?(selection) ->
        invalid(path ++ ["languages"], "must list distinct languages supported by this model")

      CapabilityCatalog.validate(selection) == :ok ->
        :ok

      true ->
        invalid(path, "must select a supported provider, model and options")
    end
  end

  defp valid_shape?(selection) do
    keys = MapSet.new(Map.keys(selection))

    MapSet.difference(keys, MapSet.new([:vad, :languages])) ==
      MapSet.new([:__struct__ | @enforce_keys]) and
      valid_vad?(selection) and
      selection.kind in [
        :speech_to_text,
        :model_inference,
        :text_to_speech,
        :speech_to_speech,
        :output_speech_to_text,
        :decisions
      ] and
      is_binary(selection.provider) and is_binary(selection.model) and
      String.valid?(selection.model) and byte_size(selection.model) in 1..256 and
      valid_binding?(selection) and is_map(selection.options) and
      is_map(selection.provider_options) and
      not CallSpecValidation.private_data?(selection.options) and
      not CallSpecValidation.private_data?(selection.provider_options)
  end

  defp valid_binding?(%{provider: provider, credential_name: name})
       when provider in ["fixture", "morse"],
       do: is_nil(name)

  defp valid_binding?(%{credential_name: name}),
    do: is_binary(name) and Regex.match?(~r/\A[A-Za-z0-9_-]{1,128}\z/, name)

  def identity(%__MODULE__{} = selection, tenant_id) do
    # False is also the meaning of old snapshots without this optional field.
    # Preserve their identity rather than rehashing existing pinned selections.
    selection = if vad?(selection), do: selection, else: Map.delete(selection, :vad)

    selection =
      if languages(selection) == [], do: Map.delete(selection, :languages), else: selection

    {tenant_id, selection}
    |> :erlang.term_to_binary([:deterministic])
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end

  def languages(%__MODULE__{languages: values}), do: values
  def languages(%__MODULE__{}), do: []

  defp validate_legacy_language(%{languages: []}, %{"language_code" => code}, path)
       when not is_nil(code),
       do:
         invalid(
           path ++ ["languages"],
           "automatic conflicts with the explicit language_code option"
         )

  defp validate_legacy_language(_input, _options, _path), do: :ok

  defp valid_languages?(selection) do
    kind =
      case selection.kind do
        kind when kind in [:speech_to_text, :output_speech_to_text] -> :stt
        :text_to_speech -> :tts
        :speech_to_speech -> :sts
        _ -> nil
      end

    codes = languages(selection)

    compatible =
      case {kind, selection.provider, codes} do
        {:stt, "elevenlabs", [code | _]} ->
          Map.get(selection.options, "language_code", code) == code

        _ ->
          true
      end

    compatible and
      Vxpipe.CallEngine.Speech.ModelLanguages.valid?(
        kind,
        selection.provider,
        selection.model,
        codes
      )
  end

  def vad?(%__MODULE__{vad: enabled}) when is_boolean(enabled), do: enabled
  def vad?(%__MODULE__{}), do: false

  defp vad(input, :speech_to_text, path) do
    case Map.get(input, :vad, false) do
      value when is_boolean(value) -> {:ok, value}
      _invalid -> invalid(path ++ ["vad"], "must be a boolean")
    end
  end

  defp vad(_input, _kind, _path), do: {:ok, false}

  defp valid_vad?(%__MODULE__{vad: value, kind: kind}) do
    is_boolean(value) and (kind == :speech_to_text or value == false)
  end

  defp valid_vad?(%__MODULE__{}), do: true

  defp required_string(input, key, path) do
    with {:ok, value} <- CallSpecValidation.fetch(input, key, @code, @message, path) do
      CallSpecValidation.string(value, @code, @message, path ++ [Atom.to_string(key)],
        maximum: 256
      )
    end
  end

  defp credential_name(input, provider, path) when provider in ["fixture", "morse"] do
    if Map.has_key?(input, :credential_name),
      do: invalid(path ++ ["credential_name"], "is not supported for a local provider"),
      else: {:ok, nil}
  end

  defp credential_name(input, _provider, path) do
    CallSpecValidation.identifier(
      Map.get(input, :credential_name, "default"),
      @code,
      @message,
      path ++ ["credential_name"]
    )
  end

  defp json_object(%_struct{}, path), do: invalid(path, "must contain only public JSON data")

  defp json_object(value, path) when is_map(value) do
    if CallSpecValidation.private_data?(value) do
      invalid(path, "must contain only public JSON data")
    else
      case value |> JSON.encode!() |> JSON.decode() do
        {:ok, normalized} -> {:ok, normalized}
        _invalid -> invalid(path, "must contain only public JSON data")
      end
    end
  rescue
    _exception -> invalid(path, "must contain only public JSON data")
  end

  defp json_object(_value, path), do: invalid(path, "must be an object")

  defp invalid(path, reason), do: CallSpecValidation.invalid(@code, @message, path, reason)
end
