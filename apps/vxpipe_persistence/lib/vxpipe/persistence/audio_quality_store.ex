defmodule Vxpipe.Persistence.AudioQualityStore do
  @moduledoc "One cumulative row per stream. Writes never take the call's history lock."
  import Ecto.Query
  alias Vxpipe.Persistence.Schema.{AudioQuality, Call, Tenant}

  @snapshot_fields Vxpipe.CallEngine.AudioQuality.fields() -- [:sequence, :partial, :final]

  def store(repo, record) do
    with {:ok, call} <- call(repo, record.tenant_key, record.call_id),
         :ok <- matches_call(call, record) do
      upsert(repo, call.id, record.snapshot, record.observed_at)
    end
  end

  def fetch(repo, tenant_key, call_id, limit) when limit in 1..129 do
    with {:ok, call} <- call(repo, tenant_key, call_id) do
      streams =
        from(stream in AudioQuality,
          where: stream.call_id == ^call.id,
          order_by: [desc: stream.observed_at, desc: stream.id],
          limit: ^limit
        )
        |> repo.all()
        |> Enum.sort_by(& &1.id)
        |> Enum.map(&decode/1)

      {:ok, %{ended: call.state in [:ended, :failed], streams: streams}}
    end
  rescue
    _error in [DBConnection.ConnectionError, Postgrex.Error] -> {:error, :repository_unavailable}
  end

  defp call(repo, tenant_key, call_id) do
    with {:ok, id} <- Ecto.UUID.cast(call_id),
         %{} = call <-
           repo.one(
             from(c in Call,
               join: t in Tenant,
               on: t.id == c.tenant_id,
               where: c.public_id == ^id and t.key == ^tenant_key,
               select:
                 map(c, [:id, :state, :room_id, :incarnation_id, :incarnation_binding_verified])
             )
           ) do
      {:ok, call}
    else
      _ -> {:error, :call_not_found}
    end
  end

  defp matches_call(call, record) do
    cond do
      call.room_id != record.room_id ->
        {:error, :call_room_mismatch}

      not call.incarnation_binding_verified or call.incarnation_id != record.incarnation_id ->
        {:error, :call_incarnation_mismatch}

      not accepts_state?(call.state) ->
        {:error, :call_not_started}

      true ->
        :ok
    end
  end

  @doc false
  def accepts_state?(state), do: state in [:admitting, :running, :ended, :failed]

  defp upsert(repo, call_id, snapshot, observed_at) do
    row = %{
      call_id: call_id,
      stream_key: JSON.encode!(identity(snapshot)),
      sequence: snapshot.sequence,
      final: snapshot.final,
      partial: snapshot.partial or snapshot.sequence > 1,
      snapshot: Map.take(snapshot, @snapshot_fields),
      observed_at: observed_at
    }

    # Evaluate the sequence guard and sticky coverage flag under the same row
    # lock. Retrying an older delivery cannot refresh the observation time.
    advance =
      from(prior in AudioQuality,
        where: not prior.final and prior.sequence < ^snapshot.sequence,
        update: [
          set: [
            sequence: ^snapshot.sequence,
            final: ^snapshot.final,
            partial:
              prior.partial or ^snapshot.partial or prior.sequence + 1 < ^snapshot.sequence,
            snapshot: ^row.snapshot,
            observed_at: ^observed_at
          ]
        ]
      )

    repo.insert_all(AudioQuality, [row],
      conflict_target: [:call_id, :stream_key],
      on_conflict: advance
    )

    :ok
  end

  @doc false
  def identity(%{
        participant_id: participant,
        leg_id: leg,
        stream_epoch: epoch,
        direction: direction,
        observation: observation
      }) do
    [participant, leg, epoch, direction, observation]
  end

  defp decode(row) do
    fields = Map.new(@snapshot_fields, &{&1, Map.get(row.snapshot, Atom.to_string(&1))})

    snapshot =
      Map.merge(fields, %{sequence: row.sequence, partial: row.partial, final: row.final})

    %{observed_at: row.observed_at, snapshot: snapshot}
  end
end
