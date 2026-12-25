defmodule Vxpipe.Persistence.KeyCommands do
  @moduledoc "Release-only operations. Inputs and results contain no key material."
  alias Vxpipe.Persistence.{
    CredentialVerification,
    InstallationKey,
    InstallationKeyStore,
    KeyInventory,
    ProviderCredentialStore,
    Repo,
    SIPReencryption,
    TenantWebhookKeys
  }

  alias Vxpipe.Persistence.MCP.{ConnectionStore, OAuthAttemptStore}

  @usage "bin/keys status | verify | rotate CURRENT_ID | reencrypt SIZE | reencrypt --dry-run | prune SIZE | retire ID"

  def run(args) do
    case release(args) do
      {:ok, result} ->
        IO.puts(JSON.encode!(Map.put(result, :event, "keys." <> hd(args))))

      {:error, reason} ->
        if reason == :usage, do: IO.puts(:stderr, @usage)
        IO.puts(:stderr, JSON.encode!(%{event: "keys.failure", error: safe_reason(reason)}))
        System.halt(1)
    end
  end

  defp release(args) do
    with {:ok, _} <- Application.ensure_all_started(:ssl),
         :ok <- Application.ensure_loaded(:vxpipe_persistence),
         %InstallationKey{} = root <- Application.get_env(:vxpipe_persistence, :installation_key),
         {:ok, result, _} <- Ecto.Migrator.with_repo(Repo, &execute(&1, root, args)) do
      result
    else
      _ -> {:error, :configuration}
    end
  rescue
    _ -> {:error, :operation_failed}
  catch
    :exit, _ -> {:error, :operation_failed}
  end

  defp safe_reason(reason) when is_atom(reason), do: Atom.to_string(reason)
  defp safe_reason(_), do: "operation_failed"

  def execute(repo, root, ["rotate", expected]) do
    with {:ok, ring} <- InstallationKeyStore.rotate(repo, root, expected),
         do: {:ok, summary(ring)}
  end

  def execute(repo, root, ["retire", id]) do
    with {:ok, ring} <- InstallationKeyStore.retire(repo, root, id),
         do: {:ok, Map.put(summary(ring), :retired, id)}
  end

  def execute(repo, root, args)
      when args in [["status"], ["verify"], ["reencrypt", "--dry-run"]] do
    InstallationKeyStore.with_snapshot(repo, root, fn ring ->
      if args == ["verify"] do
        case CredentialVerification.verify(repo, ring) do
          :ok -> %{verified: true}
          {:error, reason} -> repo.rollback(reason)
        end
      else
        Map.put(summary(ring), :counts, KeyInventory.counts(repo))
      end
    end)
  end

  def execute(repo, root, [op, raw]) when op in ["reencrypt", "prune"] do
    case Integer.parse(raw) do
      {size, ""} when size in 1..500 ->
        InstallationKeyStore.with_snapshot(repo, root, fn ring ->
          ctx = [repo: repo, keyring: ring]

          case batch(op, ctx, size) do
            {:ok, result} -> Map.put(result, :counts, KeyInventory.counts(repo))
            {:error, reason} -> repo.rollback(reason)
          end
        end)

      _ ->
        {:error, :usage}
    end
  end

  def execute(_, _, _), do: {:error, :usage}

  defp summary(ring), do: %{active: ring.current_key_id, keys: Enum.sort(Map.keys(ring.keys))}

  defp batch("prune", ctx, size), do: OAuthAttemptStore.prune(ctx, size)

  defp batch("reencrypt", ctx, size) do
    with {:ok, providers} <- ProviderCredentialStore.reencrypt(ctx, size),
         {:ok, connections} <- ConnectionStore.reencrypt(ctx, size),
         {:ok, webhooks} <- TenantWebhookKeys.reencrypt(ctx, size),
         {:ok, sip} <- SIPReencryption.run(ctx, size) do
      {:ok, %{processed: providers.processed + connections.processed + webhooks.processed + sip}}
    end
  end
end
