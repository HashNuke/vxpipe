defmodule Vxpipe.Calls.FlowKeySequence do
  @moduledoc "Guards numbered participant identities across immutable flow revisions."

  alias Vxpipe.CallEngine.Error
  alias Vxpipe.CallEngine.Flow.ParticipantKeySequence

  @counter "participant_key_sequence"

  def watermark(flow_definition), do: flow_definition[@counter]

  def occupied(flow_definition),
    do: MapSet.new(ParticipantKeySequence.occupied_numbers(flow_definition["participants"]))

  def floor(flow_definition),
    do: max(watermark(flow_definition) || 0, ParticipantKeySequence.max_occupied(flow_definition["participants"]))

  def prepare(flow_definition, options, %{
        predecessor_source: prior,
        predecessor_revision: revision,
        history_high: floor
      }) do
    previous = prior || %{}
    base = Keyword.fetch(options, :base_revision)
    flow_definition = retain_counter(flow_definition, previous)

    with :ok <- validate_base(base, revision),
         {:ok, counter} <-
           ParticipantKeySequence.from_optional(
             Map.fetch(flow_definition, @counter),
             flow_definition["participants"]
           ),
         :ok <- monotonic(counter, floor),
         :ok <- check_new_refs(flow_definition, previous, floor),
         :ok <- protect_numbered_edits(flow_definition, previous, revision, base) do
      {:ok, flow_definition}
    end
  end

  defp retain_counter(flow_definition, previous) do
    case Map.fetch(previous, @counter) do
      {:ok, counter} -> Map.put_new(flow_definition, @counter, counter)
      :error -> flow_definition
    end
  end

  defp validate_base(:error, _revision), do: :ok

  defp validate_base({:ok, revision}, revision) when is_integer(revision) and revision > 0,
    do: :ok

  defp validate_base(_base, _revision), do: {:error, :revision_conflict}

  defp monotonic(counter, floor) when is_integer(counter) and counter < floor,
    do: invalid([@counter], "must not decrease below #{floor}")

  defp monotonic(_counter, _floor), do: :ok

  defp check_new_refs(flow_definition, previous, floor) do
    new_refs = MapSet.difference(occupied(flow_definition), occupied(previous))

    case Enum.min(new_refs, fn -> nil end) do
      number when is_integer(number) and number <= floor ->
        invalid(["participants", "p#{number}"], "was previously allocated and cannot be reused")

      _ ->
        :ok
    end
  end

  defp protect_numbered_edits(flow_definition, previous, revision, :error) when is_integer(revision) do
    if watermark(flow_definition) != watermark(previous) or
         numbered_participants(flow_definition) !== numbered_participants(previous),
       do: {:error, :revision_conflict},
       else: :ok
  end

  defp protect_numbered_edits(_source, _previous, _revision, _base), do: :ok

  defp numbered_participants(%{"participants" => participants}) when is_map(participants) do
    Map.filter(participants, fn {ref, _} ->
      ParticipantKeySequence.generated_number(ref) != :error
    end)
  end

  defp numbered_participants(_source), do: %{}

  defp invalid(path, reason),
    do:
      {:error,
       Error.new(:invalid_flow, "The flow is invalid.",
         details: %{"path" => path, "reason" => reason}
       )}
end
