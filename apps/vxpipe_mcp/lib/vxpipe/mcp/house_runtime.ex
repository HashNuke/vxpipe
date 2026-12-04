defmodule Vxpipe.MCP.HouseRuntime do
  @moduledoc false

  @behaviour Vxpipe.MCP.ClientRuntime

  @impl true
  def child_spec(opts), do: {Vxpipe.MCP.HouseSession, opts}

  @impl true
  def status(client) do
    GenServer.call(client, :house_status, 5_000)
  catch
    :exit, _reason -> {:error, :connection_failed}
  end

  @impl true
  def close(client, permission, timeout) do
    deadline = close_deadline(timeout)

    with {:ok, base} <-
           GenServer.call(
             client,
             {:house_close_prepare, permission, deadline},
             max(deadline - now(), 0)
           ),
         remaining when remaining > 0 <- deadline - now() do
      McpHouse.Client.close(base, timeout: remaining, context: permission)
    end

    :ok
  catch
    :exit, _reason -> :ok
  end

  @doc false
  def get_session(client, timeout) do
    GenServer.call(client, :get_session, min(timeout, 5_000))
  catch
    :exit, _reason -> {:error, :connection_failed}
  end

  @doc false
  def reconnect(client, generation, kind, deadline) do
    Vxpipe.MCP.HouseSession.reconnect(client, generation, kind, deadline)
  catch
    :exit, _reason -> {:error, :timeout}
  end

  defp close_deadline(timeout) when is_integer(timeout) and timeout > 0,
    do: now() + timeout

  defp close_deadline(_timeout), do: now()

  defp now, do: System.monotonic_time(:millisecond)
end
