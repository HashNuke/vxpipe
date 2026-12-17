defmodule Vxpipe.Persistence.DataDestinationStore do
  @moduledoc """
  Tenant-owned webhook credentials. Replacing the URL requires a new
  destination. Key rotation preserves a pin, while disable permanently revokes it.
  """
  import Ecto.Query
  alias Vxpipe.Calls.PublicId
  alias Vxpipe.Persistence.{DataDestinationKeys, TenantWebhookKeys}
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
      credentials = DataDestinationKeys.issue(PublicId.uuid(), public)

      %DataDestination{id: credentials.id, tenant_id: tenant_id, url: url, fields: %{}}
      |> Ecto.Changeset.change(callback_digest: digest(credentials.callback_token))
      |> Ecto.Changeset.unique_constraint([:tenant_id, :url])
      |> repo.insert(@private)
      |> case do
        {:ok, _} -> {:ok, credentials}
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

  def authenticate(ctx, "vxd_" <> <<_::binary-size(43)>> = token) do
    repo = ctx[:repo]
    token_digest = digest(token)

    query =
      from(d in DataDestination,
        join: t in Tenant,
        on: t.id == d.tenant_id,
        where: is_nil(d.disabled_at) and d.callback_digest == ^token_digest,
        select: %{tenant: t.key, id: d.id, revision: d.revision, url: d.url}
      )

    callback(repo.one(query, @private))
  end

  def authenticate(_, _), do: {:error, :unauthorized}

  @doc false
  def callback(nil), do: {:error, :unauthorized}
  def callback(destination), do: {:ok, destination}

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
      select: {struct(d, [:id, :url, :revision]), k}
    )
  end

  def matches_pin?(expected, actual), do: expected === actual

  def rotate(ctx, tenant, id) do
    change(ctx, tenant, id, &active/1, fn row ->
      with {:ok, public} <- verification(ctx, tenant) do
        keys = DataDestinationKeys.issue(row.id, public)
        {:ok, [callback_digest: digest(keys.callback_token)], {:ok, keys}}
      end
    end)
  end

  def disable(ctx, tenant, id) do
    change(ctx, tenant, id, &owned/1, fn row ->
      {:ok,
       [
         disabled_at: row.disabled_at || DateTime.utc_now(:microsecond),
         callback_digest: nil,
         ciphertext: nil,
         key_id: nil
       ], :ok}
    end)
  end

  defp change(ctx, tenant, id, scope, operation) do
    repo = ctx[:repo]

    result =
      repo.transaction(
        fn ->
          with true <- is_binary(tenant) and Regex.match?(~r/\A[A-Za-z0-9_-]{16}\z/, tenant),
               {:ok, uuid} <- Ecto.UUID.cast(id),
               %DataDestination{} = row <-
                 repo.get(lock(scope.(tenant), "FOR UPDATE"), uuid, @private),
               {:ok, changes, reply} <- operation.(row) do
            repo.update!(Ecto.Changeset.change(row, changes), @private)
            reply
          else
            {:error, reason} -> repo.rollback(reason)
            _ -> repo.rollback(:not_found)
          end
        end,
        @private
      )

    case result do
      {:ok, value} -> value
      error -> error
    end
  end

  defp active(tenant), do: from(d in owned(tenant), where: is_nil(d.disabled_at))

  defp owned(tenant),
    do:
      from(d in DataDestination,
        join: t in Tenant,
        on: t.id == d.tenant_id,
        where: t.key == ^tenant
      )

  defp pin(tenant, row),
    do: %{tenant: tenant, id: row.id, url: row.url, revision: row.revision}

  defp digest(token), do: :crypto.hash(:sha256, token)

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
