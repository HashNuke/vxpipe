defmodule Vxpipe.Calls.TelnyxSIPLogins do
  @moduledoc "Tenant-owned SIP choices and guarded writes for the primary Telnyx connection."

  alias Vxpipe.Calls.{ProviderCredential, ProviderCredentials, Repositories, SIPCredentials}

  @invalid {:error, :invalid_sip_credentials}
  @conflict {:error, :sip_credential_conflict}

  def list(tenant, bindings, purpose, options) do
    binding = Enum.find(bindings, &(&1.provider == "telnyx" and &1.name == "telnyx"))

    case binding do
      %{source: :tenant, credential_id: id} when is_binary(tenant) and is_binary(id) ->
        choices(tenant, id, purpose, options)

      _ ->
        {:ok, []}
    end
  end

  defp choices(tenant, parent, purpose, options) do
    with {:ok, {module, _} = repo} <- Repositories.fetch(options, :telephony_service_repository),
         true <- Code.ensure_loaded?(module) and function_exported?(module, :sip_directory, 4),
         {:ok, entries} <-
           Repositories.call(repo, :sip_directory, [tenant, parent, purpose == :settings]) do
      fields =
        if purpose == :settings, do: [:username, :id, :flows], else: [:username, :id, :service]

      {:ok,
       entries
       |> Enum.reject(&(is_nil(&1.id) or (purpose == :editor and is_nil(&1.username))))
       |> Enum.sort_by(& &1.username)
       |> Enum.map(&Map.take(&1, fields))}
    else
      reason when reason in [false, {:error, :repository_unavailable}] ->
        if Keyword.get(options, :require_sip_directory, false),
          do: {:error, :repository_unavailable},
          else: {:ok, []}

      error ->
        error
    end
  end

  def update(tenant, attrs, options, reload) when is_binary(tenant) do
    with {:ok, repo} <- Repositories.fetch(options, :telephony_service_repository),
         {:ok, parent} <- resolve(tenant, options),
         {:ok, change} <- verify(attrs, parent.payload, options) do
      Repositories.call(repo, :with_configuration, [
        tenant,
        fn ->
          with {:ok, current} <- resolve(tenant, options),
               true <-
                 current.credential.id == parent.credential.id and
                   current.credential.version == parent.credential.version,
               {:ok, entries} <-
                 Repositories.call(repo, :sip_directory, [tenant, current.credential.id, true]),
               :ok <- apply_change(tenant, entries, change, options) do
            reload.()
          else
            false -> @conflict
            error -> error
          end
        end
      ])
    end
  end

  def update(_, _, _, _), do: @invalid

  defp resolve(tenant, options) do
    with {:ok, account} <- ProviderCredentials.resolve(tenant, "telnyx", "telnyx", options),
         {:tenant, ^tenant} <- ProviderCredential.owner(account.credential) do
      {:ok, account}
    else
      _ -> @invalid
    end
  end

  defp verify(%{"id" => id, "remove" => true} = attrs, _, _)
       when map_size(attrs) == 2 and is_binary(id),
       do: {:ok, {:remove, id}}

  defp verify(%{"username" => username, "password" => password} = attrs, payload, options) do
    with true <- Map.keys(attrs) -- ~w(id username password) == [],
         true <- not Map.has_key?(attrs, "id") or is_binary(attrs["id"]),
         {:ok, login} <- SIPCredentials.new(username, password),
         {:ok, verifier} <- Keyword.fetch(options, :sip_verifier),
         {:ok, trunk} <- verifier.(payload, login) do
      {:ok, {:put, trunk, attrs["id"], login}}
    else
      {:error, _} = error -> error
      _ -> @invalid
    end
  end

  defp verify(_, _, _), do: @invalid

  defp apply_change(tenant, entries, {:remove, id}, options) do
    with %{id: current, flows: flows, service: service} <- Enum.find(entries, &(&1.id == id)),
         true <- removable?(current, id, flows) do
      SIPCredentials.revoke(tenant, service, id, options)
    else
      nil -> @conflict
      false -> {:error, :provider_credential_in_use}
    end
  end

  defp apply_change(tenant, entries, {:put, trunk, id, login}, options) do
    matches = Enum.filter(entries, &(&1.trunk == trunk))
    taken? = Enum.any?(entries, &(&1.username == login.username and &1.id != id))

    with [entry | _] <- matches,
         true <-
           writable?(length(matches), entry.id, id, entry.username == login.username, taken?),
         {:ok, _} <-
           SIPCredentials.put(tenant, entry.service, login.username, login.password, options) do
      :ok
    else
      [] -> {:error, :sip_trunk_not_configured}
      {:error, _} = error -> error
      _ -> @conflict
    end
  end

  @doc false
  def writable?(1, nil, nil, _, false), do: true
  def writable?(1, id, id, true, false) when is_binary(id), do: true
  def writable?(_, _, _, _, _), do: false

  @doc false
  def removable?(id, id, 0) when is_binary(id), do: true
  def removable?(_, _, _), do: false
end
