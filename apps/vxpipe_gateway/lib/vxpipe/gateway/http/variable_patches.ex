defmodule Vxpipe.Gateway.HTTP.VariablePatches do
  @moduledoc "Machine-only updates to live call variables. Agent notification is opt-in."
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
           {:ok, key} <- key(conn),
           {:ok, live} <- notification(conn.query_string) do
        Calls.patch_variables(
          token,
          tenant,
          call,
          conn.body_params,
          key,
          live,
          options.calls_options
        )
      end

    respond(conn, result)
  end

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

  defp notification(query) do
    # Decoding to a map would silently discard duplicate opt-ins.
    case for({"live", value} <- URI.query_decoder(query), do: value) do
      [] -> {:ok, false}
      ["0"] -> {:ok, false}
      ["1"] -> {:ok, true}
      _ -> {:error, :invalid_patch}
    end
  rescue
    ArgumentError -> {:error, :invalid_patch}
  end

  defp respond(conn, {:ok, %{notification: notification} = receipt})
       when notification in [:accepted, :not_requested, :pending] do
    public =
      receipt
      |> Map.take([
        :global_revision,
        :section_revisions,
        :notification,
        :success,
        :request_id,
        :event_id
      ])
      |> Map.reject(fn {_, value} -> is_nil(value) end)

    json(conn, status(notification), public)
  end

  defp respond(conn, {:error, reason}) when is_map_key(@errors, reason) do
    status = Map.fetch!(@errors, reason)
    json(conn, status, %{error: %{code: reason, retryable: status == 503}})
  end

  defp respond(conn, _), do: respond(conn, {:error, :unavailable})

  @doc false
  def status(:pending), do: 202
  def status(:not_requested), do: 200
  def status(:accepted), do: 200

  defp json(conn, status, body) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_content_type("application/json")
    |> send_resp(status, JSON.encode!(body))
  end
end
