defmodule Vxpipe.Persistence.InstallationKeyStore do
  @moduledoc "Serializes changes to the installation's authenticated keyring."

  alias Vxpipe.Persistence.{CredentialKeyring, InstallationKey, KeyInventory}

  @private [log: false, telemetry_event: nil]

  def initialize(repo, root) do
    locked(repo, root, fn
      nil, true ->
        if KeyInventory.fresh?(repo), do: generate(%{}), else: {:error, :key_import_required}

      nil, false ->
        {:error, :key_import_required}

      ring, _ ->
        {:ok, ring}
    end)
  end

  def adopt(repo, root) do
    locked(repo, root, fn
      nil, _ ->
        if MapSet.size(KeyInventory.referenced(repo)) == 0,
          do: generate(%{}),
          else: {:error, :key_import_required}

      ring, _ ->
        {:ok, ring}
    end)
  end

  def import_legacy(repo, root, %CredentialKeyring{} = legacy) do
    locked(repo, root, fn
      current, _ when is_nil(current) or current == legacy ->
        with :ok <- validate_references(repo, legacy),
             :ok <- Vxpipe.Persistence.LegacyKeyImport.verify(repo, legacy) do
          {:ok, legacy}
        end

      _, _ ->
        {:error, :key_import_conflict}
    end)
  end

  def load(repo, root) do
    with {:ok, _state, ring} <- read(repo, root, "") do
      if ring, do: {:ok, ring}, else: {:error, :key_import_required}
    end
  end

  def rotate(repo, root, expected) do
    locked(repo, root, fn
      nil, _ -> {:error, :key_import_required}
      %{current_key_id: id}, _ when id != expected -> {:error, :stale_key_id}
      %{keys: keys}, _ when map_size(keys) >= 33 -> {:error, :keyring_full}
      ring, _ -> generate(ring.keys)
    end)
  end

  def retire(repo, root, id) do
    locked(repo, root, fn
      nil, _ ->
        {:error, :key_import_required}

      ring, _ ->
        with :ok <-
               retirement(
                 id == ring.current_key_id,
                 Map.has_key?(ring.keys, id),
                 MapSet.member?(KeyInventory.referenced(repo), id)
               ) do
          CredentialKeyring.managed(ring.current_key_id, Map.delete(ring.keys, id))
        end
    end)
  end

  @doc false
  def retirement(true, _, _), do: {:error, :active_key}
  def retirement(false, false, _), do: {:error, :unknown_key}
  def retirement(false, true, true), do: {:error, :key_in_use}
  def retirement(false, true, false), do: :ok

  defp generate(keys) do
    id = "dek-" <> Ecto.UUID.generate()

    if Map.has_key?(keys, id),
      do: {:error, :duplicate_key_id},
      else: CredentialKeyring.managed(id, Map.put(keys, id, :crypto.strong_rand_bytes(32)))
  end

  defp locked(repo, root, operation) do
    repo.transaction(fn ->
      with {:ok, {_, _, fresh} = state, previous} <- read(repo, root, " FOR UPDATE"),
           :ok <- validate_references(repo, previous),
           {:ok, ring} <- operation.(previous, fresh),
           :ok <- persist(repo, root, state, previous, ring) do
        ring
      else
        {:error, reason} -> repo.rollback(reason)
      end
    end)
  end

  defp validate_references(_, nil), do: :ok

  defp validate_references(repo, ring) do
    if MapSet.subset?(KeyInventory.referenced(repo), MapSet.new(Map.keys(ring.keys))),
      do: :ok,
      else: {:error, :missing_referenced_key}
  end

  defp read(repo, root, lock) do
    sql =
      "SELECT installation::text, revision, fresh, active_id, envelope FROM installation_keys WHERE singleton" <>
        lock

    case repo.query!(sql, [], @private).rows do
      [[installation, 0, fresh, nil, nil]] ->
        {:ok, {installation, 0, fresh}, nil}

      [[installation, revision, fresh, id, blob]] ->
        with {:ok, ring} <- InstallationKey.unwrap(root, {installation, revision, id}, blob) do
          {:ok, {installation, revision, fresh}, ring}
        end

      _ ->
        {:error, :missing_installation_key_state}
    end
  end

  defp persist(_, _, _, ring, ring), do: :ok

  defp persist(repo, root, {installation, revision, _}, _, ring) do
    id = ring.current_key_id

    with {:ok, blob} <- InstallationKey.wrap(root, {installation, revision + 1, id}, ring) do
      %{num_rows: 1} =
        repo.query!(
          """
            UPDATE installation_keys SET revision = revision + 1, active_id = $1, envelope = $2
            WHERE singleton
          """,
          [id, blob],
          @private
        )

      :ok
    end
  end
end
