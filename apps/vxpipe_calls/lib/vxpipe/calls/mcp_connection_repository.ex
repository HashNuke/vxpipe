defmodule Vxpipe.Calls.MCPConnectionRepository do
  @moduledoc """
  Trusted MCP persistence port.

  Exact-owner management uses `list/2`, `get/2` and `resolve/3`.
  Tenant effective reads use `list_effective/2` and `resolve_effective/3`,
  returning the actual `:platform` atom or tenant binary in `.tenant_key`.
  """

  @callback create(term(), String.t() | :platform, map(), map()) ::
              {:ok, map()} | {:error, term()}
  @callback create_oauth(term(), String.t() | :platform, String.t(), map(), map()) ::
              {:ok, map()} | {:error, term()}
  @callback list(term(), String.t() | :platform) :: {:ok, [map()]} | {:error, atom()}
  @callback authorize_effective(term(), String.t(), String.t(), pos_integer()) ::
              :ok | {:error, atom()}
  @callback list_effective(term(), String.t()) :: {:ok, [map()]} | {:error, atom()}
  @callback get(term(), String.t() | :platform, String.t()) :: {:ok, map()} | {:error, atom()}
  @doc "Metadata without decryption, including revoked identity; callers enforce authority and status."
  @callback get_retained(term(), String.t() | :platform, String.t()) ::
              {:ok, map()} | {:error, atom()}
  @doc "Finds the deterministic owner-scoped endpoint-or-directory match, including revoked metadata, without decryption."
  @callback find_identity(term(), String.t() | :platform, map()) ::
              {:ok, map() | nil} | {:error, atom()}
  @callback resolve(term(), String.t() | :platform, String.t()) ::
              {:ok, Vxpipe.Calls.ResolvedMCPConnection.t()} | {:error, atom()}
  @callback resolve_effective(term(), String.t(), String.t()) ::
              {:ok, Vxpipe.Calls.ResolvedMCPConnection.t()} | {:error, atom()}
  @callback replace(term(), String.t() | :platform, String.t(), pos_integer(), map(), map()) ::
              {:ok, map()} | {:error, term()}
  @callback revoke(term(), String.t() | :platform, String.t(), pos_integer()) ::
              {:ok, map()} | {:error, atom()}
  @doc "Publishes only while generation and the observed freshness/scheduling timestamps still match."
  @callback refresh_catalog(
              term(),
              String.t() | :platform,
              String.t(),
              pos_integer(),
              map(),
              map()
            ) ::
              {:ok, map()} | {:error, atom()}

  @optional_callbacks list_effective: 2, resolve_effective: 3
end
