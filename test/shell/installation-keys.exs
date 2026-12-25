# Run inside the disposable release smoke database before any app container starts.
alias Vxpipe.Persistence.{InstallationKeyStore, Repo}

root = Application.fetch_env!(:vxpipe_persistence, :installation_key)
parent = self()

{:ok, :ok, _} =
  Ecto.Migrator.with_repo(
    Repo,
    fn repo ->
      [[0]] = repo.query!("SELECT revision FROM installation_keys").rows

      # Kill the connection owner before commit. No key material leaves the VM.
      {pid, ref} =
        spawn_monitor(fn ->
          repo.transaction(fn ->
            {:ok, _} = InstallationKeyStore.initialize(repo, root)
            Process.exit(self(), :kill)
          end)
        end)

      receive do
        {:DOWN, ^ref, :process, ^pid, :killed} -> :ok
      after
        10_000 -> raise "initialization was not interrupted"
      end

      [[0, nil, nil]] =
        repo.query!("SELECT revision, active_id, envelope FROM installation_keys FOR UPDATE").rows

      # Enforce independent PostgreSQL sessions using a checkout barrier.
      tasks =
        for _ <- 1..2 do
          Task.async(fn ->
            repo.checkout(fn ->
              send(parent, {:ready, self()})

              receive do
                :initialize -> :ok
              after
                10_000 -> raise "checkout barrier timed out"
              end

              {:ok, ring} = InstallationKeyStore.initialize(repo, root)
              ring.current_key_id
            end)
          end)
        end

      for task <- tasks do
        worker = task.pid

        receive do
          {:ready, ^worker} -> :ok
        after
          10_000 -> raise "no independent checkout"
        end
      end

      Enum.each(tasks, &send(&1.pid, :initialize))
      [active] = Task.await_many(tasks, 15_000) |> Enum.uniq()
      [[1, ^active]] = repo.query!("SELECT revision, active_id FROM installation_keys").rows

      {:error, :interrupt} =
        repo.transaction(fn ->
          {:ok, _} = InstallationKeyStore.rotate(repo, root, active)
          repo.rollback(:interrupt)
        end)

      [[1, ^active]] = repo.query!("SELECT revision, active_id FROM installation_keys").rows
      :ok
    end,
    pool_size: 3
  )
