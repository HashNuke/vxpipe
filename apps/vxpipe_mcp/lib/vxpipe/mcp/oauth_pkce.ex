defmodule Vxpipe.MCP.OAuthPkce do
  @moduledoc "Owned S256 PKCE helpers; uses :crypto only."

  def generate_code_verifier do
    :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)
  end

  def generate_code_challenge(verifier) when is_binary(verifier) do
    :crypto.hash(:sha256, verifier) |> Base.url_encode64(padding: false)
  end

  def valid_verifier?(value) when is_binary(value) and byte_size(value) in 43..128,
    do: Regex.match?(~r/\A[A-Za-z0-9._~-]+\z/, value)

  def valid_verifier?(_), do: false
end
