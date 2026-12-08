defmodule Vxpipe.Identity.Ports.DiagnosticsSettings do
  @moduledoc "Durable installation diagnostics opt-ins; adapters revalidate current session and built-in role."
  alias Vxpipe.Identity.Principal

  @type settings :: %{
          enabled: boolean(),
          morse_provider_enabled: boolean(),
          revision: non_neg_integer(),
          updated_at: DateTime.t() | nil,
          updated_by: String.t() | nil
        }

  @callback snapshot() :: {:ok, map()} | {:error, atom()}
  @callback fetch(Principal.t()) :: {:ok, settings()} | {:error, atom()}
  @callback update(
              Principal.t(),
              boolean() | %{enabled: boolean(), morse_provider_enabled: boolean()},
              non_neg_integer()
            ) ::
              {:ok, settings()} | {:error, atom()}
end
