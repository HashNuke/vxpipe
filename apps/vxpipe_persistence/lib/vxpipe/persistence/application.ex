defmodule Vxpipe.Persistence.Application do
  @moduledoc false

  use Application

  alias Vxpipe.Persistence.{InstallationKey, InstallationKeyRuntime, Repo}

  @impl true
  def start(_type, _args) do
    children = children()

    Supervisor.start_link(children,
      strategy: :one_for_one,
      name: Vxpipe.Persistence.Supervisor
    )
  end

  defp children do
    if Application.get_env(:vxpipe_persistence, :enabled, false) do
      recovery_settings =
        Application.get_env(:vxpipe_persistence, :call_details_publication_recovery, [])

      case Vxpipe.Persistence.PublicationRecoveryConfiguration.children(recovery_settings) do
        {:ok, recovery_children} ->
          [Repo] ++
            key_children(Application.get_all_env(:vxpipe_persistence)) ++
            [
              Vxpipe.Persistence.CallChanges,
              Vxpipe.Persistence.ModelsDevWorker.validator_child_spec(),
              {Oban, Application.fetch_env!(:vxpipe_persistence, Oban)},
              {Task, &Vxpipe.Persistence.ModelsDevWorker.enqueue_missing/0}
            ] ++ installation_cache_children() ++ recovery_children

        {:error, reason} ->
          raise ArgumentError, "invalid publication recovery: #{reason}"
      end
    else
      []
    end
  end

  @doc false
  def key_children(config) do
    if Keyword.get(config, :require_installation_key, true) do
      case Keyword.get(config, :installation_key) do
        %InstallationKey{} = key ->
          [
            Supervisor.child_spec(
              {Task.Supervisor, name: InstallationKeyRuntime.Tasks, max_children: 1},
              id: InstallationKeyRuntime.Tasks
            ),
            {InstallationKeyRuntime, repo: Repo, root: key}
          ]

        _ ->
          raise ArgumentError, "VXPIPE_ENCRYPTION_KEY is required for database-backed VxPipe"
      end
    else
      []
    end
  end

  defp installation_cache_children do
    [
      {Task.Supervisor, name: Vxpipe.Identity.InstallationURLCache.Tasks},
      {Vxpipe.Identity.InstallationURLCache,
       name: Vxpipe.Identity.InstallationURLCache,
       task_supervisor: Vxpipe.Identity.InstallationURLCache.Tasks,
       loader: &Vxpipe.Persistence.IdentityInstallationStore.fetch/0}
    ]
  end
end
