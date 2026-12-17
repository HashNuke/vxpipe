defmodule Vxpipe.Gateway.HTTP.Probes do
  @moduledoc false

  import Plug.Conn
  alias Vxpipe.Gateway.CallAdmission
  alias Vxpipe.Gateway.Probe.{Grant, Run}

  def prepare(conn, %{backend: {CallAdmission, options}}, actor, participant, secret) do
    with %{"diagnostics" => input} = body when map_size(body) == 1 <- conn.body_params,
         {:ok, grant} <- Grant.fetch(actor, participant, input) do
      Run.prepare(grant, Grant.credential(secret), options)
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_request}
    end
  end

  def prepare(_, _, _, _, _), do: {:error, :probe_denied}

  def route(conn, %{enabled: true, backend: {CallAdmission, options}}, tenant, id, action) do
    with ["Bearer " <> key] <- get_req_header(conn, "authorization"),
         {:ok, actor} <- CallAdmission.authenticate(options, tenant, key),
         [secret] when byte_size(secret) == 43 <- get_req_header(conn, "x-vxpipe-probe-grant"),
         true <- action == :read or conn.body_params == %{},
         {:ok, result} <- Run.access(actor, id, secret, action) do
      respond(conn, 200, result)
    else
      _ -> respond(conn, 403, %{error: %{code: "probe_denied"}})
    end
  end

  def route(conn, _, _, _, _), do: send_resp(conn, 404, "not found")

  defp respond(conn, status, result) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_content_type("application/json")
    |> send_resp(status, JSON.encode!(result))
  end
end
