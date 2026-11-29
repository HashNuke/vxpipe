defmodule Vxpipe.Providers.AssemblyAI do
  @moduledoc "AssemblyAI service capabilities."
  @behaviour Vxpipe.Providers

  @impl true
  def id, do: "assemblyai"

  @impl true
  def capabilities, do: %{credential: Vxpipe.Providers.APIKeyCredential}
end
