defmodule Vxpipe.Persistence.DataRequestStore do
  @moduledoc """
  Stores request routing and monotonic receipts. Caller messages, variable values
  and credentials remain outside this table. Only the room can decide an outcome.
  """
  import Ecto.Query
  alias Vxpipe.Persistence.DataDestinationRetirement
  alias Vxpipe.Persistence.Schema.{Call, DataDestination, DataRequest, Tenant}
  @private [log: false, telemetry_event: nil]
  @owner [:incarnation_id, :participant_key, :participant_id, :activation_id]
  @times [:requested_at, :expires_at]
  @failure [:failed_at, :failure_reason]
  @delivery [:queued_at, :superseded_at]
  @commit [:event_id, :success, :global_revision, :section_revisions, :committed_at] ++ @delivery

  def register(repo, pin, %{token_digest: <<_::256>>} = request) do
    repo.transaction(fn -> insert(repo, pin, request) end, @private)
  end

  defp insert(repo, pin, request) do
    with true <- request.tenant_id == pin.tenant,
         {call, facts} <- current_call(repo, pin, request) do
      attributes =
        Map.merge(Map.take(request, @owner ++ @times ++ [:token_digest]), %{
          id: request.id,
          call_id: call,
          destination_id: pin.id,
          destination_revision: pin.revision
        })

      options = [on_conflict: :nothing, conflict_target: [:id]] ++ @private

      {count, _} = repo.insert_all(DataRequest, [attributes], options)

      if count == 0 and
           not repo.exists?(from(r in DataRequest, where: ^Map.to_list(attributes)), @private),
         do: repo.rollback(:conflict)

      # Read from the same locked call. No routing addresses, caller SIP
      # URI, or synthetic fallback to the dialed number.
      for {field, value} <- facts,
          reported?(field),
          is_binary(value),
          into: %{},
          do: {field, value}
    else
      _ -> repo.rollback(:not_found)
    end
  end

  @doc false
  def reported?(:caller_id_number), do: true
  def reported?(:caller_id_name), do: true
  def reported?(_), do: false

  defp current_call(repo, pin, request) do
    query =
      from([c, _, d] in calls(pin),
        where: ^DataDestinationRetirement.available(),
        lock: "FOR SHARE",
        where:
          c.public_id == ^request.call_id and c.room_id == ^request.room_id and
            c.incarnation_id == ^request.incarnation_id and c.incarnation_binding_verified and
            c.state == :running and is_nil(c.ended_at) and is_nil(c.hangup_requested_at),
        select: {c.id, map(c, [:caller_id_number, :caller_id_name])}
      )

    repo.one(query, @private)
  end

  def fetch(repo, <<_::256>> = digest, id) do
    query =
      from([c, t, d, r] in registered(id),
        where: r.token_digest == ^digest,
        where: ^DataDestinationRetirement.available(),
        select: {r, c.public_id, c.room_id, d.url, t.key}
      )

    case repo.one(query, @private) do
      {row, call, room, url, tenant} ->
        pin = %{
          tenant: tenant,
          id: row.destination_id,
          revision: row.destination_revision,
          url: url
        }

        target =
          Map.merge(Map.take(row, @owner), %{tenant_id: pin.tenant, call_id: call, room_id: room})

        {:ok,
         %{
           destination: pin,
           target: target,
           expires_at: row.expires_at,
           receipt: receipt(row),
           digest: row.response_digest
         }}

      nil ->
        {:error, :not_found}
    end
  end

  def record(repo, pin, <<_::256>> = digest, %{request_id: id} = result) do
    ids = from([_, _, _, r] in scoped(pin, id), select: r.id)
    query = from(r in DataRequest, where: r.id in subquery(ids), lock: "FOR UPDATE")

    repo.transaction(
      fn ->
        case repo.one(query, @private) do
          nil -> repo.rollback(:not_found)
          row -> reconcile(repo, row, digest, result)
        end
      end,
      @private
    )
  end

  defp reconcile(repo, row, digest, result) do
    stored = receipt(row)

    cond do
      row.response_digest == nil -> save(repo, row, digest, result)
      row.response_digest != digest -> repo.rollback(:conflict)
      stored == result -> stored
      true -> advance(repo, row, digest, stored, result)
    end
  end

  defp advance(repo, row, digest, stored, result) do
    same = Map.drop(stored, @delivery) === Map.drop(result, @delivery)

    case reconcile_delivery(same, delivered?(stored), delivered?(result)) do
      :save -> save(repo, row, digest, result)
      :keep -> stored
      :conflict -> repo.rollback(:conflict)
    end
  end

  @doc false
  def reconcile_delivery(true, false, true), do: :save
  def reconcile_delivery(true, true, false), do: :keep
  def reconcile_delivery(_, _, _), do: :conflict

  defp delivered?(receipt), do: Enum.any?(@delivery, &Map.get(receipt, &1))

  defp save(repo, row, digest, result) do
    values = result |> Map.take(@failure ++ @commit) |> Map.put(:response_digest, digest)
    row |> Ecto.Changeset.change(values) |> repo.update!(@private) |> receipt()
  end

  defp receipt(%{response_digest: nil}), do: nil

  defp receipt(row) do
    fields = if row.failed_at, do: @failure, else: @commit
    row |> Map.take(fields) |> Map.put(:request_id, row.id)
  end

  defp tenant_calls() do
    from(c in Call,
      join: t in Tenant,
      on: t.id == c.tenant_id,
      join: d in DataDestination,
      as: :destination,
      on: d.tenant_id == t.id
    )
  end

  defp calls(pin),
    do:
      from([_, t, d] in tenant_calls(),
        where:
          t.key == ^pin.tenant and d.id == ^pin.id and d.revision == ^pin.revision and
            d.url == ^pin.url
      )

  defp scoped(pin, id),
    do:
      from([_, t, d, _] in registered(id),
        where:
          t.key == ^pin.tenant and d.id == ^pin.id and d.revision == ^pin.revision and
            d.url == ^pin.url
      )

  defp registered(id) do
    from([c, _, d] in tenant_calls(),
      join: r in DataRequest,
      on: r.call_id == c.id and r.destination_id == d.id,
      where: r.id == ^id and r.destination_revision == d.revision
    )
  end
end
