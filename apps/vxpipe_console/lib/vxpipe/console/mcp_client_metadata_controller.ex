defmodule Vxpipe.Console.MCPClientMetadataController do
  @moduledoc "Public CIMD document derived only from the saved Installation URL."
  use Phoenix.Controller, formats: [:json]

  def show(conn, _params) do
    conn = Plug.Conn.put_resp_header(conn, "cache-control", "no-store")

    with {:ok, origin} <- Vxpipe.Identity.InstallationSettings.public_url(),
         {:ok, metadata} <- document(origin, conn.path_params) do
      json(conn, metadata)
    else
      {:error, :invalid_issuer_hash} -> send_resp(conn, 404, "")
      {:error, :invalid_public_url} -> unavailable(conn, "installation_url_required")
      _error -> unavailable(conn, "unavailable")
    end
  end

  defp document(origin, %{"issuer_hash" => hash}),
    do: Vxpipe.MCP.ClientMetadata.scoped_document(origin, hash)

  defp document(origin, _params), do: Vxpipe.MCP.ClientMetadata.document(origin)

  defp unavailable(conn, code), do: conn |> put_status(503) |> json(%{error: %{code: code}})
end
