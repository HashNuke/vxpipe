defmodule Vxpipe.Calls.ProviderVisibility do
  @moduledoc "Installation-level provider visibility for discovery and setup."

  def hidden_ids do
    if Vxpipe.Identity.DiagnosticsSettings.morse_provider_enabled?(),
      do: [],
      else: ["morse_code_api"]
  end

  def filter(entries, id, hidden), do: Enum.reject(entries, &(id.(&1) in hidden))

  def bindings(entries, hidden \\ hidden_ids()), do: filter(entries, & &1.provider, hidden)

  def directory(directory, catalog, hidden) do
    directory
    |> Map.update!(:bindings, &bindings(&1, hidden))
    |> Map.put(:model_catalog, model_catalog(catalog, hidden))
  end

  def model_catalog(catalog, hidden) do
    Map.new(catalog, fn {capability, providers} -> {capability, Map.drop(providers, hidden)} end)
  end
end
