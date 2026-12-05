defmodule Vxpipe.MCP.HouseClient do
  @moduledoc false

  @behaviour Vxpipe.MCP.ProtocolClient

  alias Vxpipe.MCP.{SessionOperation, ToolOperation}

  @impl true
  def list_tools(client, cursor, timeout) do
    deadline = now() + timeout

    case checkout_session(client, deadline) do
      {:ok, session} ->
        run_with_expiry(client, session, deadline, fn %{base: base, integration: integration} ->
          run_list(integration, deadline, fn -> list_page(base, cursor, deadline) end)
        end)
        |> map_list_result()

      {:error, _reason} ->
        {:error, :discovery_failed}
    end
  end

  @impl true
  def call_tool(client, name, arguments, timeout) do
    deadline = now() + timeout

    case checkout_session(client, deadline) do
      {:ok, session} ->
        run_with_expiry(client, session, deadline, fn %{base: base, integration: integration} ->
          run_call(base, integration, client, name, arguments, deadline)
        end)
        |> normalize_call_result()

      {:error, _reason} ->
        {:error, :not_submitted}
    end
  end

  defp run_list(nil, _deadline, callback), do: callback.()

  defp run_list(integration, deadline, callback) when is_pid(integration) do
    case SessionOperation.run(integration, deadline, callback, publish_ready?: false) do
      {:ok, _result} = ok -> ok
      {:error, _reason} = error -> error
      other -> {:ok, other}
    end
  catch
    :exit, _reason -> {:error, :connection_failed}
  end

  defp cursor_opts(nil), do: []
  defp cursor_opts(cursor) when is_binary(cursor), do: [cursor: cursor]
  defp cursor_opts(_invalid), do: []

  defp list_page(base, cursor, deadline) do
    McpHouse.Client.list_tools(
      base,
      [timeout: max(remaining(deadline), 1)] ++ cursor_opts(cursor)
    )
    |> Vxpipe.MCP.RetryDiagnostics.report(base.endpoint, :tools_list)
  end

  defp run_call(base, integration, client, name, arguments, deadline) do
    token = System.unique_integer([:positive, :monotonic])

    if is_pid(integration) do
      ToolOperation.call(base, integration, client, name, arguments, deadline, token)
    else
      McpHouse.Client.call_tool(base, name, arguments,
        timeout: max(remaining(deadline), 1),
        submission_errors: true,
        progress_token: token
      )
    end
  end

  defp remaining(deadline), do: max(deadline - now(), 0)

  # One usable checkout: a stale generation gets a single independent recovery
  # that uses only the fresh session, never the expired ID and never a replay.
  defp checkout_session(client, deadline) do
    case Vxpipe.MCP.HouseRuntime.get_session(client, remaining(deadline)) do
      {:ok, _session} = ok ->
        ok

      {:error, {:session_expired, generation}} ->
        case Vxpipe.MCP.HouseRuntime.reconnect(client, generation, :post, deadline) do
          {:ok, _session_id, _new_generation} ->
            fresh_session(client, generation, deadline)

          {:error, :stale} ->
            fresh_session(client, generation, deadline)

          {:error, _reason} ->
            {:error, :expired}
        end

      {:error, _reason} ->
        {:error, :unavailable}
    end
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  defp fresh_session(client, previous, deadline) do
    case Vxpipe.MCP.HouseRuntime.get_session(client, remaining(deadline)) do
      {:ok, %{generation: generation} = session} when generation > previous -> {:ok, session}
      _ -> {:error, :expired}
    end
  end

  # Executes on either a normally obtained or a recovered checkout and reports
  # expiry only when an MCP session ID was established. Stateless 404s never
  # initiate recovery. A fresh 404 on a recovered checkout marks that new
  # generation expired too, so future calls never send the stale ID.
  defp run_with_expiry(client, %{generation: generation, base: base} = session, deadline, fun) do
    result = fun.(session)

    if expired_result?(result) and session_id(base) != nil do
      _ = Vxpipe.MCP.HouseRuntime.reconnect(client, generation, :post, deadline)
      result
    else
      result
    end
  catch
    :exit, _reason -> {:error, :connection_failed}
  end

  defp session_id(%{session_id: session_id}), do: session_id
  defp session_id(_base), do: nil

  defp expired_result?({:error, :session_expired}), do: true
  defp expired_result?({:error, {:http, 404}}), do: true
  defp expired_result?({:error, {_, :session_expired}}), do: true
  defp expired_result?({:error, {_, {:http, 404}}}), do: true
  defp expired_result?(_other), do: false

  defp map_list_result({:ok, _result} = ok), do: ok
  defp map_list_result(_other), do: {:error, :discovery_failed}

  defp normalize_call_result({:ok, result}) when is_map(result), do: {:ok, result}
  defp normalize_call_result({:error, :not_submitted} = result), do: result

  defp normalize_call_result({:error, {category, _reason}})
       when category in [:not_submitted, :outcome_unknown, :remote_error] do
    {:error, category}
  end

  defp normalize_call_result({:error, {:rpc, _error}}), do: {:error, :remote_error}

  defp normalize_call_result({:error, {:correlated_rpc, _error}}),
    do: {:error, :remote_error}

  defp normalize_call_result({:error, :session_expired}), do: {:error, :outcome_unknown}
  defp normalize_call_result({:error, _reason}), do: {:error, :outcome_unknown}
  defp normalize_call_result(_other), do: {:error, :outcome_unknown}

  defp now, do: System.monotonic_time(:millisecond)
end
