defmodule Vxpipe.MCP.OAuthSessionHeaders do
  @moduledoc "Captures saved OAuth headers when a transport starts. Cleanup checks the current grant."
  @derive {Inspect, only: []}
  @enforce_keys [:descriptor, :headers]
  defstruct @enforce_keys

  alias Vxpipe.MCP.RuntimeAuthProvider

  def init(%RuntimeAuthProvider{auth_method: "oauth"} = descriptor) do
    {:ok, headers, ^descriptor} = RuntimeAuthProvider.get_headers(descriptor)
    {:ok, %__MODULE__{descriptor: descriptor, headers: headers}}
  end

  def get_headers(state), do: {:ok, state.headers, state}

  def get_token(state) do
    {"authorization", "Bearer " <> token} = List.keyfind(state.headers, "authorization", 0)
    {:ok, token, state}
  end

  def get_cleanup_headers(state) do
    {:ok, headers, _descriptor} = RuntimeAuthProvider.get_cleanup_headers(state.descriptor)
    {:ok, headers, state}
  end

  def authorize_submission(%__MODULE__{descriptor: descriptor}) do
    RuntimeAuthProvider.authorize_submission(descriptor)
  end

  defdelegate handle_unauthorized(challenge, scopes, state), to: RuntimeAuthProvider

  defdelegate handle_forbidden(challenge, scopes, state), to: RuntimeAuthProvider
end
