defmodule Vxpipe.Persistence.DataDestinationRetirement do
  @moduledoc "Tracks webhook use by the latest saved and published revisions of each tenant."
  import Ecto.Query
  alias Vxpipe.Persistence.Schema.{DataDestination, Flow, FlowRevision}

  @private [log: false, telemetry_event: nil]

  def cutoff(now), do: DateTime.add(now, -10, :minute)

  def available do
    threshold = cutoff(DateTime.utc_now())

    dynamic(
      [destination: d],
      is_nil(d.disabled_at) and (is_nil(d.retired_at) or d.retired_at > ^threshold)
    )
  end

  # FlowStore holds the tenant lock across the revision change and this check.
  # Lock registrations before reading references so cleanup cannot win during reuse.
  def reconcile(repo, tenant) do
    active = from(d in DataDestination, where: d.tenant_id == ^tenant and is_nil(d.disabled_at))

    rows =
      repo.all(
        from(d in active, select: {d.id, d.url, d.retired_at}, lock: "FOR UPDATE"),
        @private
      )

    if rows != [] do
      referenced = referenced_urls(repo, tenant)

      by_action =
        Enum.group_by(
          rows,
          fn {_, url, previous} ->
            action(MapSet.member?(referenced, url), not is_nil(previous))
          end,
          &elem(&1, 0)
        )

      set_marker(repo, active, Map.get(by_action, :retire, []), DateTime.utc_now(:microsecond))
      set_marker(repo, active, Map.get(by_action, :restore, []), nil)
    end

    {:ok, :reconciled}
  end

  def action(true, true), do: :restore
  def action(false, false), do: :retire
  def action(_, _), do: :keep

  defp set_marker(_, _, [], _), do: :ok

  defp set_marker(repo, active, ids, marker) do
    repo.update_all(from(d in active, where: d.id in ^ids), [set: [retired_at: marker]], @private)
  end

  defp referenced_urls(repo, tenant) do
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

    urls(
      repo,
      from([r, f] in revisions,
        where: r.id == f.published_revision_id or r.id in subquery(latest)
      )
    )
  end

  defp urls(repo, query) do
    sources =
      repo.all(from(r in query, select: fragment("?->'participants'", r.flow_definition)), @private)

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
