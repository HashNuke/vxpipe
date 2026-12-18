defmodule Vxpipe.Persistence.DataDestinationStore do
  @moduledoc """
  Tenant-owned webhook credentials. Replacing the URL requires a new
  destination. Key rotation preserves a pin, while disable permanently revokes it.
  """
  import Ecto.Query
  alias Vxpipe.Persistence.DataDestinationRetirement
  alias Vxpipe.Calls.PublicId
  alias Vxpipe.Persistence.TenantWebhookKeys
  alias Vxpipe.Persistence.Schema.{DataDestination, Tenant, TenantWebhookKey}
  @private [log: false, telemetry_event: nil]

  defdelegate verification(ctx, tenant), to: TenantWebhookKeys
  defdelegate rotate_signing(ctx, tenant, version), to: TenantWebhookKeys, as: :rotate
  defdelegate retire_signing(ctx, tenant, version), to: TenantWebhookKeys, as: :retire_previous

  def create(ctx, tenant, url) do
    repo = ctx[:repo]

    with :ok <- validate(url),
         %Tenant{id: tenant_id} <- repo.get_by(Tenant, [key: tenant], @private),
         {:ok, public} <- verification(ctx, tenant) do
      id = PublicId.uuid()

      %DataDestination{id: id, tenant_id: tenant_id, url: url, fields: %{}}
      |> Ecto.Changeset.change()
      |> Ecto.Changeset.unique_constraint([:tenant_id, :url])
      |> repo.insert(@private)
      |> case do
        {:ok, _} -> {:ok, Map.put(public, :id, id)}
        {:error, _} -> {:error, :destination_conflict}
      end
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  def resolve(ctx, tenant, url) do
    repo = ctx[:repo]

    case repo.get_by(active(tenant), [url: url], @private) do
      nil -> {:error, :not_found}
      row -> {:ok, pin(tenant, row)}
    end
  end

  def list(ctx, tenant) do
    repo = ctx[:repo]
    repo.all(from(d in active(tenant), order_by: d.url), @private) |> Enum.map(&pin(tenant, &1))
  end

  def sign_delivery(ctx, %{tenant: tenant, id: id} = expected, request_id, body, time)
      when is_binary(tenant) do
    repo = ctx[:repo]

    with true <- Regex.match?(~r/\A[A-Za-z0-9_-]{16}\z/, tenant),
         {:ok, uuid} <- Ecto.UUID.cast(id),
         {row, key} <- repo.one(signing_query(tenant, uuid), @private),
         true <- matches_pin?(expected, pin(tenant, row)) do
      TenantWebhookKeys.sign(ctx, tenant, key, uuid, request_id, body, time)
    else
      _ -> {:error, :not_found}
    end
  end

  def sign_delivery(_, _, _, _, _), do: {:error, :not_found}

  defp signing_query(tenant, id) do
    from(d in active(tenant),
      join: k in TenantWebhookKey,
      on: k.tenant_id == d.tenant_id,
      where: d.id == ^id,
      where: ^DataDestinationRetirement.available(),
      select: {struct(d, [:id, :url, :revision]), k}
    )
  end

  def matches_pin?(expected, actual), do: expected === actual

  def disable(ctx, tenant, id) do
    repo = ctx[:repo]

    with true <- is_binary(tenant) and Regex.match?(~r/\A[A-Za-z0-9_-]{16}\z/, tenant),
         {:ok, uuid} <- Ecto.UUID.cast(id) do
      query =
        from(d in owned(tenant),
          where: d.id == ^uuid,
          update: [
            set: [
              disabled_at: coalesce(d.disabled_at, ^DateTime.utc_now(:microsecond)),
              ciphertext: nil,
              key_id: nil
            ]
          ]
        )

      case repo.update_all(query, [], @private) do
        {1, _} -> :ok
        _ -> {:error, :not_found}
      end
    else
      _ -> {:error, :not_found}
    end
  end

  defp active(tenant), do: from(d in owned(tenant), where: is_nil(d.disabled_at))

  defp owned(tenant),
    do:
      from(d in DataDestination,
        as: :destination,
        join: t in Tenant,
        on: t.id == d.tenant_id,
        where: t.key == ^tenant
      )

  defp pin(tenant, row),
    do: %{tenant: tenant, id: row.id, url: row.url, revision: row.revision}

  defp validate(url) do
    with true <- is_binary(url) and byte_size(url) <= 2048 and String.valid?(url),
         {:ok, %URI{scheme: "https", host: host, userinfo: nil, fragment: nil, port: port}}
         when host not in [nil, ""] and port in 1..65535 <- URI.new(url) do
      :ok
    else
      _ -> {:error, :invalid_destination}
    end
  end
end
