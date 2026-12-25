defmodule Vxpipe.Persistence.InstallationKeyRuntime do
  @moduledoc """
  Loads installation keys after Repo starts. A cache miss or expired snapshot
  uses the caller's checkout so the cache process never waits for a connection.
  PostgreSQL fences stale writes even within the cache interval.
  """
  use GenServer
  alias Vxpipe.Persistence.{CredentialKeyring, InstallationKeyStore}

  @refresh_ms 5_000
  @unavailable {:error, :credential_key_unavailable}

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  def current, do: request(:current)
  def fetch(id), do: request({:fetch, id})
  def refresh, do: request(:refresh)

  defp request(message) do
    case GenServer.call(__MODULE__, message, 3_000) do
      {:reload, repo, root, generation} ->
        reload(repo, root, generation, message)

      result ->
        result
    end
  catch
    :exit, _ -> @unavailable
  end

  defp reload(repo, root, generation, message) do
    with {:ok, ring} <- InstallationKeyStore.load(repo, root) do
      # Never publish an uncommitted snapshot to other transactions.
      if repo.in_transaction?() do
        if message == :refresh, do: {:error, :uncommitted_keyring}, else: resolve(ring, message)
      else
        case GenServer.call(__MODULE__, {:replace, generation, ring}, 3_000) do
          :ok -> resolve(ring, message)
          {:stale, _} when message == :refresh -> @unavailable
          {:stale, winner} -> resolve(winner, message)
        end
      end
    else
      {:error, _} -> @unavailable
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error, RuntimeError] -> @unavailable
  end

  @impl true
  def init(opts) do
    repo = Keyword.fetch!(opts, :repo)

    root =
      Keyword.get_lazy(opts, :root, fn ->
        Application.fetch_env!(:vxpipe_persistence, :installation_key)
      end)

    case InstallationKeyStore.initialize(repo, root) do
      {:ok, ring} ->
        Process.send_after(self(), :refresh_due, @refresh_ms)
        {:ok, snapshot(repo, root, ring)}

      {:error, reason} ->
        {:stop, reason}
    end
  end

  @impl true
  def format_status(status), do: %{status | state: :redacted} |> Map.put(:message, :redacted)

  @impl true
  def handle_call(:refresh_due, _from, state) do
    {:reply, refresh_worker(), state}
  end

  def handle_call({:replace, generation, ring}, _from, state) do
    if publish?(generation, state.generation) do
      {:reply, :ok, snapshot(state.repo, state.root, ring)}
    else
      {:reply, {:stale, state.ring}, state}
    end
  end

  def handle_call(message, _from, state)
      when message in [:current, :refresh] or is_tuple(message) do
    result = resolve(state.ring, message)

    if message == :refresh or result == @unavailable or
         System.monotonic_time(:millisecond) >= state.expires do
      {:reply, {:reload, state.repo, state.root, state.generation}, state}
    else
      {:reply, result, state}
    end
  end

  @impl true
  def handle_info(:refresh_due, state) do
    refresh_worker()
    Process.send_after(self(), :refresh_due, @refresh_ms)
    {:noreply, state}
  end

  defp refresh_worker do
    case Task.Supervisor.start_child(__MODULE__.Tasks, &refresh/0) do
      {:ok, pid} -> pid
      {:error, :max_children} -> nil
    end
  end

  defp resolve(ring, :current), do: CredentialKeyring.current(ring)
  defp resolve(ring, {:fetch, id}), do: CredentialKeyring.fetch(ring, id)
  defp resolve(_, :refresh), do: :ok

  @doc false
  def publish?(observed, current), do: observed === current

  defp snapshot(repo, root, ring) do
    %{
      repo: repo,
      root: root,
      ring: ring,
      generation: make_ref(),
      expires: System.monotonic_time(:millisecond) + @refresh_ms
    }
  end
end
