defmodule Vxpipe.CallEngine.DataRequest.Decisions do
  @moduledoc "Keeps trusted decisions and their nullable room projections in sync."
  alias Vxpipe.CallEngine.CallVariables.{ArchivalPort, ExternalPatch, InspectionPort}
  alias Vxpipe.CallEngine.DataRequest.Lifecycle
  alias Vxpipe.CallEngine.Id

  def initialize(state) do
    Enum.reduce(state.requests.owners, state, fn {_, owner}, acc ->
      %{section: name, variable: key} = owner.binding.settings.success_field
      update_in(acc.sections[name].value, &Map.put(&1 || %{}, key, nil))
    end)
  end

  def evidence(state, sections, except_id \\ nil) do
    invalidate(state, fn owner ->
      owner.lifecycle.id != except_id and
        Enum.any?(owner.binding.settings.evidence_sections, &(&1 in sections))
    end)
  end

  def invalidate(state, predicate) do
    Enum.reduce(Map.keys(state.requests.owners), state, fn participant, acc ->
      owner = Map.fetch!(acc.requests.owners, participant)
      life = owner.lifecycle

      if (life.pending or is_boolean(life.success)) and predicate.(owner) do
        next =
          put_in(acc.requests.owners[participant], %{
            owner
            | lifecycle: Lifecycle.invalidate(life),
              subject: %{}
          })

        clear(next, owner, :invalidated)
      else
        acc
      end
    end)
  end

  def retry(state, %{lifecycle: %{success: false}} = owner), do: clear(state, owner, :retry)
  def retry(state, _), do: state

  defp clear(state, %{lifecycle: %{success: nil}} = owner, reason) do
    event = %{
      source: :data_request,
      request_id: owner.lifecycle.id,
      success: nil,
      status: reason,
      event_id: Id.generate(:event),
      global_revision: state.global_revision,
      changes: %{},
      section_revisions: %{},
      changed_paths_by_section: %{}
    }

    put_in(state.requests.pending[event.event_id], {nil, event})
  end

  defp clear(state, owner, reason) do
    %{section: name, variable: key} = owner.binding.settings.success_field
    section = Map.fetch!(state.sections, name)
    revision = section.revision + 1
    updated = %{section | revision: revision, value: Map.put(section.value, key, nil)}

    event = %{
      source: :data_request,
      request_id: owner.lifecycle.id,
      success: nil,
      status: reason,
      event_id: Id.generate(:event),
      global_revision: state.global_revision + 1,
      changes: %{name => %{key => nil}},
      section_revisions: %{name => revision},
      changed_paths_by_section: %{
        name => [[key]]
      }
    }

    next = %{
      state
      | global_revision: event.global_revision,
        sections: Map.put(state.sections, name, updated)
    }

    next = put_in(next.requests.pending[event.event_id], {nil, event})
    snapshot = ExternalPatch.snapshot(next, event)
    :ok = ArchivalPort.handoff(next.archival_port, snapshot)
    :ok = InspectionPort.offer(next.inspection_port, snapshot)
    evidence(next, [name], owner.lifecycle.id)
  end
end
