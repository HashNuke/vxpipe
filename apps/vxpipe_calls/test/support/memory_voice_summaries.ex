defmodule Vxpipe.Calls.TestMemoryVoiceSummaries do
  @moduledoc false

  def fetch(agent, tenant_key, call_spec_id) do
    Agent.get(agent, fn state ->
      {:ok, state.voice_summaries |> Map.get({tenant_key, call_spec_id}, %{}) |> Map.values()}
    end)
  end

  # Guarded against outdated revisions: only the latest revision may write rows.
  # Historical reads resolve without mutating current rows. The single Agent
  # update serializes writers with saves, matching the SQL row lock.
  def upsert(agent, tenant_key, call_spec_id, revision, entry) do
    Agent.get_and_update(agent, fn state ->
      case Map.fetch(state.call_specs, {tenant_key, call_spec_id}) do
        {:ok, revisions} ->
          latest = revisions |> Map.keys() |> Enum.max(fn -> 0 end)

          if revision == latest do
            summaries =
              state.voice_summaries
              |> Map.get({tenant_key, call_spec_id}, %{})
              |> Map.put(entry.field_key, entry)

            {:ok,
             %{
               state
               | voice_summaries:
                   Map.put(state.voice_summaries, {tenant_key, call_spec_id}, summaries)
             }}
          else
            {:ok, state}
          end

        :error ->
          {{:error, :not_found}, state}
      end
    end)
  end

  def moved(summaries, spec_key, renames, keep_keys) do
    keep = MapSet.new(keep_keys)
    current = Map.get(summaries, spec_key, %{})

    updated =
      for {old, entry} <- current,
          key = Vxpipe.Calls.CallSpecVoiceSummaries.moved_field_key(old, renames),
          key in keep,
          into: %{},
          do: {key, %{entry | field_key: key}}

    Map.put(summaries, spec_key, updated)
  end
end
