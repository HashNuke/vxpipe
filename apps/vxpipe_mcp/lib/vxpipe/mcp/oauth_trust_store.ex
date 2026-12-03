defmodule Vxpipe.MCP.OAuthTrustStore do
  @moduledoc """
  Bounded OS trust-store preparation for pinned OAuth TLS.

  Loads the OS CA bundle under a deadline and fails closed when unavailable,
  so neither metadata GET nor protocol POST can hang on the OS store.

  Bounding follows ExMCP's CACerts timeout (MIT, Copyright (c) 2025 ExMCP
  Contributors); see NOTICE. Only the deadline is owned here; no background
  refresh or fallback bundle is provided.
  """

  @default_timeout_ms 5_000

  def get(opts) when is_list(opts) do
    case Keyword.fetch(opts, :cacerts) do
      {:ok, certs} when is_list(certs) and certs != [] -> {:ok, certs}
      _ -> load_bounded(opts)
    end
  end

  defp load_bounded(opts) do
    loader = Keyword.get(opts, :cacerts_loader, &:public_key.cacerts_get/0)
    timeout = bounded_timeout(Keyword.get(opts, :trust_store_timeout_ms, @default_timeout_ms))
    parent = self()
    ref = make_ref()

    pid =
      spawn_link(fn ->
        result =
          try do
            {:ok, loader.()}
          rescue
            exception -> {:error, exception}
          catch
            kind, reason -> {:error, {kind, reason}}
          end

        send(parent, {ref, result})
      end)

    monitor = Process.monitor(pid)

    receive do
      {^ref, {:ok, certs}} when is_list(certs) and certs != [] ->
        Process.demonitor(monitor, [:flush])
        {:ok, normalize(certs)}

      {^ref, {:ok, _empty}} ->
        Process.demonitor(monitor, [:flush])
        {:error, {:trust_store_unavailable, :no_certificates}}

      {^ref, {:error, reason}} ->
        Process.demonitor(monitor, [:flush])
        {:error, {:trust_store_unavailable, reason}}

      {:DOWN, ^monitor, :process, ^pid, reason} ->
        {:error, {:trust_store_unavailable, reason}}
    after
      timeout ->
        Process.unlink(pid)
        Process.exit(pid, :kill)
        await_down(monitor, pid)
        {:error, {:trust_store_unavailable, {:timeout, timeout}}}
    end
  end

  defp bounded_timeout(timeout) when is_integer(timeout) and timeout > 0, do: timeout
  defp bounded_timeout(_), do: @default_timeout_ms

  defp await_down(monitor, pid) do
    receive do
      {:DOWN, ^monitor, :process, ^pid, _} -> :ok
    after
      5_000 -> Process.demonitor(monitor, [:flush])
    end
  end

  defp normalize(certs) do
    Enum.map(certs, fn
      {:Certificate, der, _} when is_binary(der) -> der
      {:cert, der, _} when is_binary(der) -> der
      der when is_binary(der) -> der
    end)
  end
end
