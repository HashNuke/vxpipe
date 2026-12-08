defmodule Vxpipe.Console.AdminServicesController do
  @moduledoc false

  use Phoenix.Controller, formats: [:json]

  alias Vxpipe.Calls.ProviderVisibility
  alias Vxpipe.Providers.Registry
  alias Vxpipe.Providers.Telnyx.PublicEndpoint

  def platform_index(conn, _params), do: bindings(conn, :platform)
  def tenant_bindings(conn, %{"tenant_key" => key}), do: bindings(conn, key)

  def platform_binding(conn, %{"provider" => provider, "name" => name}),
    do: binding(conn, :platform, provider, name)

  def tenant_binding(conn, %{"tenant_key" => key, "provider" => provider, "name" => name}),
    do: binding(conn, key, provider, name)

  # A connection modal needs one binding and its provider, not the whole directory.
  defp binding(conn, scope, provider, name) do
    case visible_providers() do
      %{^provider => capabilities} ->
        principal = conn.assigns.user_principal

        directory_response(
          conn,
          scope,
          Vxpipe.Calls.get_operator_service_binding(principal, scope, provider, name),
          %{provider => capabilities}
        )

      _unknown ->
        conn |> put_status(404) |> json(%{error: %{code: "provider_not_found"}})
    end
  end

  def delete(conn, %{"tenant_key" => key, "credential_id" => id}),
    do: delete_credential(conn, key, id)

  def delete_platform(conn, %{"credential_id" => id}), do: delete_credential(conn, :platform, id)

  defp delete_credential(conn, owner, id) do
    case Vxpipe.Calls.delete_operator_credential(conn.assigns.user_principal, owner, id) do
      :ok ->
        send_resp(conn, 204, "")

      {:error, reason} when reason in [:tenant_not_found, :provider_credential_not_found] ->
        conn |> put_status(404) |> json(%{error: %{code: Atom.to_string(reason)}})

      {:error, :provider_credential_in_use} ->
        conn |> put_status(409) |> json(%{error: %{code: "provider_credential_in_use"}})

      {:error, reason} when reason in [:invalid_tenant_key, :invalid_provider_credential_id] ->
        conn |> put_status(422) |> json(%{error: %{code: "invalid_credential"}})

      {:error, :forbidden} ->
        conn |> put_status(403) |> json(%{error: %{code: "forbidden"}})

      {:error, _reason} ->
        conn |> put_status(503) |> json(%{error: %{code: "credential_store_unavailable"}})
    end
  end

  defp bindings(conn, scope) do
    directory_response(
      conn,
      scope,
      Vxpipe.Calls.list_operator_service_bindings(conn.assigns.user_principal, scope),
      visible_providers()
    )
  end

  defp visible_providers, do: Map.drop(Registry.catalog(), ProviderVisibility.hidden_ids())

  defp directory_response(conn, scope, result, provider_capabilities) do
    with {:ok, directory} <- result,
         {:ok, origin} <-
           Vxpipe.Gateway.HTTP.PublicOrigin.current(
             Application.fetch_env!(:vxpipe_console, :service_public_origin),
             Application.get_env(:vxpipe_console, :service_public_url_provider)
           ) do
      urls = %{
        platform: PublicEndpoint.scoped_event_url(origin, :platform),
        tenant:
          if(is_binary(scope), do: PublicEndpoint.scoped_event_url(origin, {:tenant, scope}))
      }

      json(
        conn,
        directory
        |> Map.put(:webhook_urls, urls)
        |> Map.put(:provider_capabilities, provider_capabilities)
      )
    else
      {:error, :tenant_not_found} ->
        conn |> put_status(404) |> json(%{error: %{code: "tenant_not_found"}})

      {:error, :forbidden} ->
        conn |> put_status(403) |> json(%{error: %{code: "forbidden"}})

      {:error, _reason} ->
        conn |> put_status(503) |> json(%{error: %{code: "service_directory_unavailable"}})
    end
  end

  def index(conn, %{"tenant_key" => tenant_key}) do
    case Vxpipe.Calls.list_operator_services(conn.assigns.user_principal, tenant_key) do
      {:ok, directory} ->
        json(conn, %{
          tenant: Map.take(directory.tenant, [:key, :name, :timezone]),
          credentials: Enum.map(directory.credentials, &credential_json/1),
          morse_provider_enabled: Vxpipe.Identity.DiagnosticsSettings.morse_provider_enabled?(),
          telephony_services: Enum.map(directory.telephony_services, &telephony_json/1),
          truncated: directory.truncated
        })

      {:error, :tenant_not_found} ->
        conn |> put_status(404) |> json(%{error: %{code: "tenant_not_found"}})

      {:error, :forbidden} ->
        conn |> put_status(403) |> json(%{error: %{code: "forbidden"}})

      {:error, _reason} ->
        conn
        |> put_status(503)
        |> json(%{error: %{code: "service_directory_unavailable"}})
    end
  end

  def index_credentials(conn, %{"tenant_key" => tenant_key}) do
    case Vxpipe.Calls.list_operator_services(conn.assigns.user_principal, tenant_key) do
      {:ok, directory} ->
        json(conn, %{
          tenant: %{key: directory.tenant.key, name: directory.tenant.name},
          credentials: Enum.map(directory.credentials, &credential_json/1),
          truncated: directory.truncated
        })

      {:error, :tenant_not_found} ->
        conn |> put_status(404) |> json(%{error: %{code: "tenant_not_found"}})

      {:error, :forbidden} ->
        conn |> put_status(403) |> json(%{error: %{code: "forbidden"}})

      {:error, _reason} ->
        conn |> put_status(503) |> json(%{error: %{code: "service_directory_unavailable"}})
    end
  end

  def create(conn, %{"tenant_key" => tenant_key} = params) do
    create_credential(
      conn,
      tenant_key,
      params,
      Map.get(params, "name", Map.get(params, "provider"))
    )
  end

  def create_platform(conn, params) do
    name = Map.get(params, "name", Map.get(params, "provider"))
    create_credential(conn, :platform, params, name)
  end

  def validate(conn, %{"tenant_key" => tenant_key} = params) do
    validate_credential(
      conn,
      tenant_key,
      params,
      Map.get(params, "name", Map.get(params, "provider"))
    )
  end

  def validate_platform(conn, params) do
    validate_credential(
      conn,
      :platform,
      params,
      Map.get(params, "name", Map.get(params, "provider"))
    )
  end

  def validate_saved(conn, %{"tenant_key" => tenant_key, "credential_id" => id} = params),
    do: validate_saved_credential(conn, tenant_key, id, params)

  def validate_saved_platform(conn, %{"credential_id" => id} = params),
    do: validate_saved_credential(conn, :platform, id, params)

  defp validate_saved_credential(conn, owner, id, %{"values" => changes}) when is_map(changes) do
    result =
      Vxpipe.Calls.validate_saved_operator_credential(
        conn.assigns.user_principal,
        owner,
        id,
        changes
      )

    case result do
      {:error, reason} when reason in [:tenant_not_found, :provider_credential_not_found] ->
        conn |> put_status(404) |> json(%{error: %{code: "credential_not_found"}})

      result ->
        validation_response(conn, result)
    end
  end

  defp validate_saved_credential(conn, _owner, _id, _params),
    do: validation_response(conn, {:error, :invalid_provider_auth})

  defp validate_credential(conn, owner, params, name) do
    result =
      with {:ok, provider, auth_kind, payload} <- credential_input(params) do
        Vxpipe.Calls.validate_operator_credential(
          conn.assigns.user_principal,
          owner,
          provider,
          name,
          auth_kind,
          payload
        )
      end

    validation_response(conn, result)
  end

  defp validation_response(conn, :ok), do: json(conn, %{status: "valid"})

  defp validation_response(conn, {:error, reason}) do
    {status, code} =
      case reason do
        reason
        when reason in [
               :invalid_provider_auth,
               :invalid_credential_name,
               :invalid_tenant_key,
               :invalid_provider_credential_id
             ] ->
          {422, "invalid_credential"}

        :provider_credential_rejected ->
          {422, "credential_rejected"}

        :provider_validation_unsupported ->
          {501, "credential_validation_unsupported"}

        :forbidden ->
          {403, "forbidden"}

        _reason ->
          {503, "credential_validation_unavailable"}
      end

    conn |> put_status(status) |> json(%{error: %{code: code}})
  end

  defp create_credential(conn, owner, params, name) do
    with {:ok, provider, auth_kind, payload} <- credential_input(params),
         {:ok, credential} <-
           Vxpipe.Calls.create_operator_credential(
             conn.assigns.user_principal,
             owner,
             provider,
             name,
             auth_kind,
             payload
           ) do
      conn |> put_status(201) |> json(%{credential: credential_json(credential)})
    else
      {:error, :tenant_not_found} ->
        conn |> put_status(404) |> json(%{error: %{code: "tenant_not_found"}})

      {:error, :provider_credential_conflict} ->
        conn |> put_status(409) |> json(%{error: %{code: "credential_already_exists"}})

      {:error, reason}
      when reason in [:invalid_provider_auth, :invalid_credential_name, :invalid_tenant_key] ->
        conn |> put_status(422) |> json(%{error: %{code: "invalid_credential"}})

      {:error, :forbidden} ->
        conn |> put_status(403) |> json(%{error: %{code: "forbidden"}})

      {:error, _reason} ->
        conn |> put_status(503) |> json(%{error: %{code: "credential_store_unavailable"}})
    end
  end

  def update(
        conn,
        %{"tenant_key" => tenant_key, "credential_id" => credential_id} = params
      ) do
    update_credential(conn, tenant_key, credential_id, params)
  end

  def update_platform(conn, %{"credential_id" => id} = params) do
    update_credential(conn, :platform, id, params)
  end

  defp update_credential(conn, owner, credential_id, params) do
    with {:ok, provider, auth_kind, payload} <- update_input(params),
         {:ok, credential} <-
           Vxpipe.Calls.update_operator_credential(
             conn.assigns.user_principal,
             owner,
             credential_id,
             provider,
             auth_kind,
             payload
           ) do
      json(conn, %{credential: credential_json(credential)})
    else
      {:error, reason}
      when reason in [:tenant_not_found, :provider_credential_not_found] ->
        conn |> put_status(404) |> json(%{error: %{code: "credential_not_found"}})

      {:error, reason}
      when reason in [
             :invalid_provider_auth,
             :invalid_credential_name,
             :invalid_tenant_key,
             :invalid_provider_credential_id
           ] ->
        conn |> put_status(422) |> json(%{error: %{code: "invalid_credential"}})

      {:error, :forbidden} ->
        conn |> put_status(403) |> json(%{error: %{code: "forbidden"}})

      {:error, _reason} ->
        conn |> put_status(503) |> json(%{error: %{code: "credential_store_unavailable"}})
    end
  end

  defp update_input(%{"values" => values} = params) when is_map(values) and map_size(values) > 0,
    do: credential_input(params, false)

  defp update_input(_params), do: {:error, :invalid_provider_auth}

  defp credential_input(params, validate? \\ true)

  defp credential_input(%{"provider" => provider, "values" => values}, validate?)
       when is_map(values) do
    with {:ok, schema} <- Registry.resolve_capability(provider, :credential),
         auth_kind <- schema.auth_kind(),
         :ok <- if(validate?, do: schema.validate(auth_kind, values), else: :ok) do
      {:ok, provider, auth_kind, values}
    else
      _invalid -> {:error, :invalid_provider_auth}
    end
  end

  defp credential_input(_params, _validate?), do: {:error, :invalid_provider_auth}

  defp credential_json(credential) do
    %{
      id: credential.id,
      provider: credential.provider,
      name: credential.name,
      auth_kind: credential.auth_kind,
      status: Atom.to_string(credential.status),
      credential_preview: credential_preview(credential),
      last_validated_at: datetime_json(credential.last_validated_at),
      created_at: datetime_json(credential.inserted_at),
      updated_at: datetime_json(credential.updated_at)
    }
  end

  defp credential_preview(%{provider: provider, secret_hints: hints}) do
    case Registry.resolve_capability(provider, :credential) do
      {:ok, schema} ->
        Enum.map(schema.preview_fields(), fn
          %{field: field, label: label, display: :last_four} ->
            preview(label, Map.get(hints, field))

          %{label: label, display: :masked} ->
            masked(label)
        end)

      {:error, _reason} ->
        []
    end
  end

  defp preview(label, last_four) when is_binary(last_four) and byte_size(last_four) == 4,
    do: %{label: label, format: "last_four", last_four: last_four}

  defp preview(label, _missing), do: masked(label)
  defp masked(label), do: %{label: label, format: "masked"}

  defp telephony_json(service) do
    %{
      id: service.id,
      name: service.name,
      provider: service.provider,
      provider_connection_id: service.provider_connection_id,
      credential_id: service.credential_id,
      outbound_number: service.outbound_number
    }
  end

  defp datetime_json(nil), do: nil
  defp datetime_json(datetime), do: DateTime.to_iso8601(datetime)
end
