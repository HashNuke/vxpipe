defmodule Vxpipe.Calls.CallSpecVoiceRequirements do
  @moduledoc false

  alias Vxpipe.CallEngine.Error
  alias Vxpipe.Providers.Registry

  def validate(source) do
    participants =
      for {id, participant} <- map(field(source, "participants")) do
        {selection(participant), ["participants", id, "capabilities", "text_to_speech"]}
      end

    fields = [
      {selection(field(source, "defaults")), ["defaults", "capabilities", "text_to_speech"]},
      {field(field(source, "opening_audio"), "text_to_speech"),
       ["opening_audio", "text_to_speech"]}
      | participants
    ]

    Enum.find_value(fields, :ok, fn {selection, path} -> missing_voice(selection, path) end)
  end

  defp missing_voice(%{"provider" => provider, "model" => model} = selection, path)
       when is_binary(provider) and is_binary(model) do
    with {:ok, adapter} <- Registry.resolve_capability(provider, :tts),
         %{voices: %{parameter: parameter}} <- Enum.find(adapter.models(), &(&1.id == model)),
         false <- selected?(field(field(selection, "options"), parameter)) do
      {:error,
       Error.new(:invalid_call_spec, "The call spec is invalid.",
         details: %{
           "path" => path ++ ["options", parameter],
           "reason" => "Choose a voice before saving or publishing."
         }
       )}
    else
      _ -> nil
    end
  end

  defp missing_voice(_selection, _path), do: nil

  defp selected?(value) when is_binary(value), do: String.trim(value) != ""
  defp selected?(_value), do: false

  defp selection(group), do: field(field(group, "capabilities"), "text_to_speech")
  defp field(value, key), do: Map.get(map(value), key)
  defp map(value) when is_map(value), do: value
  defp map(_value), do: %{}
end
