defmodule Vxpipe.Gateway.HTTP.VariablePatches do
  @moduledoc "Separate machine routes for silent variable edits and one-shot data request responses."
  import Plug.Conn
  alias Vxpipe.Calls

  @errors %{
    unauthorized: 401,
    forbidden: 403,
    not_found: 404,
    conflict: 409,
    expired: 410,
    invalid_patch: 422,
    unavailable: 503,
    overloaded: 503
  }

  def request(conn, %{enabled: false}, _, _), do: send_resp(conn, 404, "not found")

  def request(conn, options, tenant, call) do
    result =
      with {:ok, token} <- bearer(conn),
           :ok <- parameters(conn.query_string),
           {:ok, key} <- key(conn) do
        Calls.patch_variables(token, tenant, call, conn.body_params, key, options.calls_options)
      end

    respond(conn, result)
  end

  def complete(conn, %{enabled: false}, _), do: send_resp(conn, 404, "not found")

  def complete(conn, options, id) do
    result =
      with {:ok, token} <- bearer(conn),
           :ok <- parameters(conn.query_string),
           {:ok, key} <- key(conn),
           :ok <- response_key(is_nil(key), key == id) do
        Calls.respond_to_data_request(token, id, conn.body_params, options.calls_options)
      end

    respond(conn, result)
  end

  @doc false
  def response_key(true, _), do: :ok
  def response_key(false, true), do: :ok
  def response_key(false, false), do: {:error, :invalid_patch}

  defp parameters(""), do: :ok
  defp parameters(_), do: {:error, :invalid_patch}

  defp bearer(conn) do
    case get_req_header(conn, "authorization") do
      ["Bearer " <> token] when byte_size(token) in 1..256 -> {:ok, token}
      _ -> {:error, :unauthorized}
    end
  end

  defp key(conn) do
    case get_req_header(conn, "idempotency-key") do
      [] -> {:ok, nil}
      [key] -> {:ok, key}
      _ -> {:error, :invalid_patch}
    end
  end

  defp respond(
         conn,
         {:ok,
          %{
            request_id: id,
            failed_at: %DateTime{} = time,
            failure_reason: :participant_unavailable
          }}
       )
       when is_binary(id) do
    json(conn, 200, %{request_id: id, failed_at: time, failure_reason: "participant_unavailable"})
  end

  defp respond(conn, {:ok, %{committed_at: %DateTime{}} = receipt}) do
    public = Map.take(receipt, [:global_revision, :section_revisions, :committed_at, :event_id])

    case receipt do
      %{request_id: id, queued_at: queued, superseded_at: superseded} when is_binary(id) ->
        fields = Map.take(receipt, [:request_id, :success, :queued_at, :superseded_at])
        json(conn, status(queued, superseded), Map.merge(public, fields))

      %{request_id: id} when is_binary(id) ->
        respond(conn, {:error, :unavailable})

      _ ->
        json(conn, 200, public)
    end
  end

  defp respond(conn, {:error, reason}) when is_map_key(@errors, reason) do
    status = Map.fetch!(@errors, reason)
    json(conn, status, %{error: %{code: reason, retryable: status == 503}})
  end

  defp respond(conn, _), do: respond(conn, {:error, :unavailable})

  @doc false
  def status(nil, nil), do: 202
  def status(_, _), do: 200

  defp json(conn, status, body) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_content_type("application/json")
    |> send_resp(status, JSON.encode!(body))
  end
end
