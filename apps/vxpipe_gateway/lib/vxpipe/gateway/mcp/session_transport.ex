defmodule Vxpipe.Gateway.MCP.SessionTransport do
  @moduledoc """
  Binds MCP House's request handler to the Gateway's grant-scoped sessions.
  Vxpipe claims request IDs before tool execution and retains the negotiated
  wire revision for every request in the session.
  """
  import Plug.Conn
  alias Vxpipe.Gateway.MCP.{Handler, SessionStore}

  @latest "2025-11-25"
  @oldest "2024-11-05"
  @revisions [@latest, "2025-06-18", "2025-03-26", @oldest]
  @session_id_max_bytes 128

  def call(conn, %{"method" => "initialize"} = body, opts) do
    case init_reference(conn) do
      {:error, :invalid_session_id} ->
        json_error(conn, 400, nil, -32600, "Invalid session ID", nil, @latest, nil)

      {:ok, nil} ->
        init_new(conn, body, opts)

      {:ok, session} ->
        init_existing(conn, body, opts, session)
    end
  catch
    :exit, _ ->
      json_error(
        conn,
        503,
        nil,
        -32603,
        "Service unavailable",
        unavailable_data(),
        @latest,
        nil,
        true
      )
  end

  def call(conn, body, opts) when is_map(body) do
    case post_reference(conn) do
      {:ok, session} ->
        header =
          case get_req_header(conn, "mcp-protocol-version") do
            [] -> nil
            [single] -> single
            _multiple -> :duplicate
          end

        admit_once(conn, body, opts, session, header)

      {:error, :invalid_session_id} ->
        json_error(conn, 400, nil, -32600, "Invalid session ID", nil, @latest, nil)

      {:error, :session_required} ->
        json_error(conn, 400, nil, -32600, "Session ID required", nil, @latest, nil)
    end
  catch
    :exit, _ ->
      json_error(
        conn,
        503,
        nil,
        -32603,
        "Service unavailable",
        unavailable_data(),
        @latest,
        nil,
        true
      )
  end

  def call(conn, _body, _opts),
    do: json_error(conn, 400, nil, -32600, "Invalid Request", nil, @latest, nil)

  def delete(conn, store) do
    case delete_reference(conn) do
      {:error, :invalid_session_id} ->
        json_error(conn, 400, nil, -32600, "Invalid session ID", nil, @latest, nil)

      {:ok, nil} ->
        conn
        |> put_resp_content_type("application/json")
        |> send_resp(400, JSON.encode!(%{error: "Missing Mcp-Session-Id header"}))
        |> halt()

      {:ok, session} ->
        case delete_version(conn) do
          {:error, :duplicated} ->
            with {:ok, expected} <- version_once(store, session, conn.assigns.mcp_identity) do
              wrong_revision_delete(conn, expected, nil)
            else
              _ -> json_error(conn, 404, nil, -32600, "Session not found", nil, @latest, nil)
            end

          {:ok, header} ->
            close_once(conn, store, session, header)
        end
    end
  catch
    :exit, _ ->
      json_error(
        conn,
        503,
        nil,
        -32603,
        "Service unavailable",
        unavailable_data(),
        nil,
        nil,
        true
      )
  end

  defp init_new(conn, body, opts) do
    case init_negotiated(conn, body) do
      {:error, expected, header} ->
        wrong_revision_init(conn, expected, header, nil)

      {:ok, negotiated} ->
        conn
        |> register_before_send(&open(&1, opts, negotiated, body["id"]))
        |> dispatch(default_init_body(body, negotiated), negotiated, opts, nil)
    end
  end

  defp init_existing(conn, body, opts, session) do
    case init_negotiated(conn, body) do
      {:error, expected, header} ->
        wrong_revision_init(conn, expected, header, session)

      {:ok, _negotiated} ->
        case version_once(opts.session_store, session, conn.assigns.mcp_identity) do
          {:ok, _version} ->
            json_error(
              conn,
              400,
              body["id"],
              -32600,
              "Session is already initialized",
              %{"type" => "session_already_initialized"},
              @latest,
              session
            )

          {:error, _} ->
            json_error(conn, 404, nil, -32600, "Session not found", nil, @latest, nil)
        end
    end
  end

  defp admit_once(conn, body, opts, session, header) do
    case store_admit(opts.session_store, session, conn.assigns.mcp_identity, header, body["id"]) do
      {:ok, negotiated} ->
        conn
        |> put_resp_header("mcp-session-id", session)
        |> dispatch(body, negotiated, opts, session)

      {:error, :not_found} ->
        if header != nil and header not in @revisions do
          wrong_revision_post(conn, nil, @latest, header, session)
        else
          json_error(conn, 404, nil, -32600, "Session not found", nil, @latest, nil)
        end

      {:error, :wrong_revision, expected} ->
        wrong_revision_post(conn, nil, expected, header, session)

      {:error, :duplicate_request_id, _expected} ->
        json_error(
          conn,
          400,
          body["id"],
          -32600,
          "Request ID has already been used in this session",
          %{"type" => "duplicate_request_id"},
          @latest,
          session
        )

      {:error, :request_id_limit, _expected} ->
        json_error(
          conn,
          429,
          body["id"],
          -32600,
          "Request ID tracking capacity exceeded",
          %{"type" => "request_id_capacity_exceeded"},
          @latest,
          session,
          true
        )

      {:error, :unavailable} ->
        json_error(
          conn,
          503,
          nil,
          -32603,
          "Service unavailable",
          unavailable_data(),
          @latest,
          nil,
          true
        )
    end
  end

  defp close_once(conn, store, session, header) do
    case store_close(store, session, conn.assigns.mcp_identity, header) do
      {:ok, negotiated} ->
        conn
        |> put_resp_header("mcp-protocol-version", negotiated)
        |> send_resp(204, "")
        |> halt()

      {:error, :not_found} ->
        json_error(conn, 404, nil, -32600, "Session not found", nil, @latest, nil)

      {:error, :wrong_revision, expected} ->
        wrong_revision_delete(conn, expected, header)

      {:error, :unavailable} ->
        json_error(
          conn,
          503,
          nil,
          -32603,
          "Service unavailable",
          unavailable_data(),
          nil,
          nil,
          true
        )
    end
  end

  defp init_negotiated(conn, body) do
    offer = get_in(body, ["params", "protocolVersion"])
    negotiated = if offer in @revisions, do: offer, else: @latest

    case get_req_header(conn, "mcp-protocol-version") do
      [] ->
        {:ok, negotiated}

      [header] when is_binary(header) ->
        cond do
          header not in @revisions ->
            {:error, negotiated, header}

          is_binary(offer) and header != offer ->
            {:error, negotiated, header}

          true ->
            {:ok, negotiated}
        end

      _multiple ->
        {:error, negotiated, nil}
    end
  end

  defp delete_version(conn) do
    case get_req_header(conn, "mcp-protocol-version") do
      [] -> {:ok, nil}
      [_single] = header -> {:ok, List.first(header)}
      _multiple -> {:error, :duplicated}
    end
  end

  defp init_reference(conn) do
    with {:ok, mcp} <- fetch_session_id(conn, "mcp-session-id"),
         {:ok, legacy} <- fetch_session_id(conn, "x-session-id") do
      case {mcp, legacy} do
        {nil, nil} -> {:ok, nil}
        {id, nil} -> {:ok, id}
        {nil, id} -> {:ok, id}
        {id, id} -> {:ok, id}
        _conflict -> {:error, :invalid_session_id}
      end
    end
  end

  defp post_reference(conn) do
    with {:ok, mcp} <- fetch_session_id(conn, "mcp-session-id"),
         {:ok, legacy} <- fetch_session_id(conn, "x-session-id") do
      case {mcp, legacy} do
        {nil, nil} -> {:error, :session_required}
        {id, nil} -> {:ok, id}
        {nil, id} -> {:ok, id}
        {id, id} -> {:ok, id}
        _conflict -> {:error, :invalid_session_id}
      end
    end
  end

  defp delete_reference(conn) do
    case fetch_session_id(conn, "mcp-session-id") do
      {:ok, nil} -> {:ok, nil}
      {:ok, id} -> {:ok, id}
      {:error, _} = error -> error
    end
  end

  defp fetch_session_id(conn, header) do
    case get_req_header(conn, header) do
      [] ->
        {:ok, nil}

      [value] ->
        if valid_session_id?(value), do: {:ok, value}, else: {:error, :invalid_session_id}

      _multiple ->
        {:error, :invalid_session_id}
    end
  end

  defp valid_session_id?(id) when is_binary(id) do
    byte_size(id) in 1..@session_id_max_bytes and valid_session_id_chars?(id)
  end

  defp valid_session_id?(_), do: false

  defp valid_session_id_chars?(<<>>), do: true

  defp valid_session_id_chars?(<<c, rest::binary>>)
       when c in ?A..?Z or c in ?a..?z or c in ?0..?9 or c in [?., ?_, ?~, ?+, ?/, ?=, ?-] do
    valid_session_id_chars?(rest)
  end

  defp valid_session_id_chars?(_), do: false

  defp store_admit(store, session, principal, version, request_id) do
    try do
      SessionStore.admit(store, session, principal, version, request_id)
    catch
      :exit, _ -> {:error, :unavailable}
    end
  end

  defp store_close(store, session, principal, version) do
    try do
      SessionStore.close(store, session, principal, version)
    catch
      :exit, _ -> {:error, :unavailable}
    end
  end

  defp version_once(store, session, principal) do
    try do
      SessionStore.version(store, session, principal)
    catch
      :exit, _ -> {:error, :unavailable}
    end
  end

  defp wrong_revision_post(conn, id, expected, header, session) do
    json_error(
      conn,
      400,
      id,
      -32600,
      revision_message(header, expected),
      %{"expectedVersion" => expected},
      expected,
      session
    )
  end

  defp wrong_revision_delete(conn, expected, header) do
    json_error(
      conn,
      400,
      nil,
      -32600,
      revision_message(header, expected),
      %{"expectedVersion" => expected},
      expected,
      nil
    )
  end

  defp wrong_revision_init(conn, expected, header, session) do
    message =
      if is_binary(header) and header in @revisions do
        "MCP-Protocol-Version header does not match initialize params.protocolVersion."
      else
        revision_message(header, expected)
      end

    json_error(
      conn,
      400,
      nil,
      -32600,
      message,
      %{"expectedVersion" => expected},
      expected,
      session
    )
  end

  defp revision_message(header, _expected) when header in [nil, :duplicate],
    do: "MCP-Protocol-Version header must occur exactly once."

  defp revision_message(header, expected) when is_binary(header) do
    if header in @revisions do
      "MCP-Protocol-Version #{header} does not match the negotiated version #{expected}."
    else
      "Unsupported MCP-Protocol-Version: #{header}. Server supports #{expected}."
    end
  end

  defp revision_message(_header, _expected), do: "Invalid MCP protocol version"

  defp unavailable_data, do: %{"type" => "session_manager_unavailable"}

  defp json_error(conn, status, id, code, message, data, revision, session, retry \\ false) do
    error = %{code: code, message: message}
    error = if is_map(data), do: Map.put(error, :data, data), else: error
    conn = if retry, do: put_resp_header(conn, "retry-after", "1"), else: conn
    conn = put_protocol_header(conn, revision)

    conn =
      if is_binary(session) and valid_session_id?(session),
        do: put_resp_header(conn, "mcp-session-id", session),
        else: conn

    conn
    |> put_resp_content_type("application/json")
    |> send_resp(status, JSON.encode!(%{jsonrpc: "2.0", id: id, error: error}))
    |> halt()
  end

  defp put_protocol_header(conn, revision) when revision in @revisions,
    do: put_resp_header(conn, "mcp-protocol-version", revision)

  defp put_protocol_header(conn, _), do: put_resp_header(conn, "mcp-protocol-version", @latest)

  defp default_init_body(body, negotiated) do
    params = Map.get(body, "params")
    params = if is_map(params), do: params, else: %{}
    params = Map.put_new(params, "protocolVersion", negotiated)
    params = Map.put_new(params, "capabilities", %{})
    params = Map.put_new(params, "clientInfo", %{"name" => "unknown", "version" => "0"})
    Map.put(body, "params", params)
  end

  defp dispatch(
         conn,
         %{
           "jsonrpc" => "2.0",
           "method" => "tools/list",
           "id" => id,
           "params" => %{"cursor" => cursor}
         } = request,
         revision,
         _opts,
         _session
       )
       when not is_nil(cursor) and not is_map_key(request, "result") and
              not is_map_key(request, "error") do
    conn
    |> put_resp_header("mcp-protocol-version", revision)
    |> put_resp_content_type("application/json")
    |> send_resp(
      200,
      JSON.encode!(%{jsonrpc: "2.0", id: id, error: %{code: -32602, message: "Invalid cursor"}})
    )
    |> halt()
  end

  defp dispatch(conn, body, revision, opts, session) do
    internal = handler_revision(revision, body["method"])
    params = Map.get(body, "params", %{})

    params =
      if body["method"] == "initialize" and is_map(params),
        do: Map.put(params, "protocolVersion", internal),
        else: params

    body = if is_map(params), do: Map.put(body, "params", params), else: body

    conn =
      conn
      |> Map.put(:body_params, body)
      |> delete_req_header("mcp-session-id")
      |> delete_req_header("x-session-id")
      |> put_req_header("mcp-protocol-version", internal)
      |> put_req_header("accept", "application/json")
      |> put_req_header("content-type", "application/json")
      |> put_resp_header("mcp-protocol-version", revision)

    conn =
      if is_binary(session) and body["method"] != "initialize",
        do: put_resp_header(conn, "mcp-session-id", session),
        else: conn

    conn
    |> Handler.call(opts.protocol)
  end

  defp handler_revision(@oldest, "initialize"), do: "2025-03-26"

  defp handler_revision(revision, "tools/call") when revision in [@oldest, "2025-03-26"],
    do: "2025-06-18"

  defp handler_revision(@oldest, _method), do: "2025-03-26"
  defp handler_revision(revision, _method), do: revision

  defp open(%{status: 200} = conn, opts, revision, request_id) do
    internal = handler_revision(revision, "initialize")

    if initialize_success?(conn.resp_body, request_id, revision, internal) do
      case try_open(opts.session_store, conn.assigns.mcp_identity, revision, request_id) do
        {:ok, session} ->
          conn = put_resp_header(conn, "mcp-session-id", session)

          if revision == @oldest do
            rewrite_oldest(conn, revision)
          else
            conn
          end

        {:error, :session_limit} ->
          conn
          |> delete_resp_header("mcp-session-id")
          |> error_for_open(
            503,
            "Service unavailable",
            %{"type" => "session_capacity_exceeded"},
            revision,
            true
          )

        {:error, _} ->
          conn
          |> delete_resp_header("mcp-session-id")
          |> error_for_open(503, "Service unavailable", unavailable_data(), revision, true)
      end
    else
      delete_resp_header(conn, "mcp-session-id")
    end
  catch
    :exit, _ ->
      error_for_open(conn, 503, "Service unavailable", unavailable_data(), revision, true)
  end

  defp open(conn, _, _, _), do: conn

  defp try_open(store, principal, revision, request_id) do
    SessionStore.open(store, principal, revision, request_id)
  catch
    :exit, _ -> {:error, :unavailable}
  end

  defp error_for_open(conn, status, message, data, revision, retry) do
    error = %{code: -32603, message: message, data: data}
    conn = if retry, do: put_resp_header(conn, "retry-after", "1"), else: conn

    conn
    |> put_protocol_header(revision)
    |> put_resp_content_type("application/json")
    |> Map.merge(%{
      status: status,
      resp_body: JSON.encode!(%{jsonrpc: "2.0", id: nil, error: error})
    })
  end

  defp initialize_success?(resp_body, request_id, revision, internal) do
    with body when is_binary(body) <- to_binary(resp_body),
         {:ok, decoded} <- decode(body),
         %{"jsonrpc" => "2.0", "result" => %{"protocolVersion" => proto}} <- decoded,
         false <- Map.has_key?(decoded, "error"),
         true <- decoded["id"] == request_id,
         true <- proto in [revision, internal] do
      true
    else
      _ -> false
    end
  end

  defp to_binary(body) when is_binary(body), do: body

  defp to_binary(body) do
    IO.iodata_to_binary(body)
  rescue
    _ -> nil
  end

  defp decode(body) do
    {:ok, JSON.decode!(body)}
  rescue
    _ -> :error
  end

  defp rewrite_oldest(conn, revision) do
    body = conn.resp_body |> IO.iodata_to_binary() |> JSON.decode!()
    %{conn | resp_body: JSON.encode!(put_in(body, ["result", "protocolVersion"], revision))}
  end
end
