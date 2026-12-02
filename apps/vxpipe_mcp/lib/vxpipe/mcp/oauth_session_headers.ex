defmodule Vxpipe.MCP.OAuthSessionHeaders do
  @moduledoc "Captures saved OAuth headers when a transport starts. Cleanup checks the current grant."
  @behaviour ExMCP.Authorization.Provider
  @derive {Inspect, only: []}
  @enforce_keys [:descriptor, :headers]
  defstruct @enforce_keys

  alias Vxpipe.MCP.RuntimeAuthProvider

  @impl true
  def init(%RuntimeAuthProvider{auth_method: "oauth"} = descriptor) do
    {:ok, headers, ^descriptor} = RuntimeAuthProvider.get_headers(descriptor)
    {:ok, %__MODULE__{descriptor: descriptor, headers: headers}}
  end

  def get_headers(state), do: {:ok, state.headers, state}

  @impl true
  def get_token(state) do
    {"authorization", "Bearer " <> token} = List.keyfind(state.headers, "authorization", 0)
    {:ok, token, state}
  end

  def get_cleanup_headers(state) do
    {:ok, headers, _descriptor} = RuntimeAuthProvider.get_cleanup_headers(state.descriptor)
    {:ok, headers, state}
  end

  @impl true
  defdelegate handle_unauthorized(challenge, scopes, state), to: RuntimeAuthProvider

  @impl true
  defdelegate handle_forbidden(challenge, scopes, state), to: RuntimeAuthProvider
end
