defmodule Vxpipe.Persistence.DataDestinationCleanup do
  @moduledoc "Retires unused webhook registrations without revoking a live call's destination."
  use Oban.Worker,
    queue: :maintenance,
    max_attempts: 3,
    unique: [period: :infinity, states: :incomplete]

  import Ecto.Query
  alias Vxpipe.Persistence.Repo
  alias Vxpipe.Persistence.Schema.{Call, DataDestination, Flow, FlowRevision, Tenant}

  @private [log: false, telemetry_event: nil]

  @impl Oban.Worker
  def perform(_job), do: sweep(Repo, DateTime.utc_now())

  def sweep(repo, now) do
    # Tool registration precedes saving the flow in the browser.
    cutoff = DateTime.add(now, -1, :hour)

    eligible =
      from(d in DataDestination, where: is_nil(d.disabled_at) and d.inserted_at < ^cutoff)

    tenants = repo.all(from(d in eligible, distinct: true, select: d.tenant_id), @private)

    Enum.each(tenants, fn tenant ->
      {:ok, _} =
        repo.transaction(fn ->
          repo.one!(
            from(t in Tenant, where: t.id == ^tenant, lock: "FOR NO KEY UPDATE"),
            @private
          )

          retire(repo, tenant, from(d in eligible, where: d.tenant_id == ^tenant), now)
        end)
    end)
  end

  defp retire(repo, tenant, eligible, now) do
    revisions =
      from(r in FlowRevision,
        join: f in Flow,
        on: f.id == r.flow_id,
        where: f.tenant_id == ^tenant
      )

    latest =
      from(r in revisions,
        distinct: r.flow_id,
        order_by: [asc: r.flow_id, desc: r.revision],
        select: r.id
      )

    calls =
      from(c in Call,
        where: c.tenant_id == ^tenant and c.state in [:prepared, :admitting, :running],
        select: c.flow_revision_id
      )

    saved =
      urls(
        repo,
        from([r, f] in revisions,
          where: r.id == f.published_revision_id or r.id in subquery(latest)
        )
      )

    live = urls(repo, from(r in revisions, where: r.id in subquery(calls)))

    ids =
      for {id, url} <- repo.all(from(d in eligible, select: {d.id, d.url}), @private),
          unused?(MapSet.member?(saved, url), MapSet.member?(live, url)),
          do: id

    repo.update_all(
      from(d in eligible, where: d.id in ^ids),
      [set: [disabled_at: now, ciphertext: nil, key_id: nil]],
      @private
    )
  end

  def unused?(false, false), do: true
  def unused?(_, _), do: false

  defp urls(repo, query) do
    sources =
      repo.all(from(r in query, select: fragment("?->'participants'", r.source)), @private)

    for participants <- sources,
        is_map(participants),
        {_, %{"tools" => tools}} <- participants,
        is_map(tools),
        {"data_request", %{"settings" => %{"url" => url}}} <- tools,
        is_binary(url),
        into: MapSet.new(),
        do: url
  end
end
