defmodule Vxpipe.Calls.MCPOAuthAttemptRepository do
  @moduledoc "Trusted durable OAuth attempt port; Calls owns current browser authority checks. Owner is :platform or a tenant binary."
  @callback issue(term(), String.t() | :platform, map(), map()) :: {:ok, map()} | {:error, term()}
  @callback locate(term(), String.t(), map()) :: {:ok, String.t() | :platform} | {:error, term()}
  @callback claim(term(), String.t() | :platform, String.t(), map()) ::
              {:ok, Vxpipe.Calls.ResolvedMCPOAuthAttempt.t()} | {:error, term()}
end
