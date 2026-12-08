defmodule Vxpipe.Calls.FlowKeySequence do
  @moduledoc "Guards numbered participant identities across immutable flow revisions."

  alias Vxpipe.CallEngine.{Error, Flow}
  alias Vxpipe.CallEngine.Flow.ParticipantKeySequence

  @counter "participant_key_sequence"

  def watermark(source), do: source[@counter]

  def occupied(source),
    do: MapSet.new(ParticipantKeySequence.occupied_numbers(source["participants"]))

  def floor(source),
    do: max(watermark(source) || 0, ParticipantKeySequence.max_occupied(source["participants"]))

  def prepare(source, options, %{
        predecessor_source: prior,
        predecessor_revision: revision,
        history_high: floor
      }) do
    previous = prior || %{}
    base = Keyword.fetch(options, :base_revision)
    source = retain_counter(source, previous)

    with :ok <- validate_base(base, revision),
         {:ok, counter} <-
           ParticipantKeySequence.from_optional(
             Map.fetch(source, @counter),
             source["participants"],
             editable?(source)
           ),
         :ok <- monotonic(counter, floor),
         :ok <- check_new_refs(source, previous, floor),
         :ok <- protect_numbered_edits(source, previous, revision, base) do
      {:ok, source}
    end
  end

  defp editable?(source), do: Flow.inherits_entry_settings?(source["schema_version"])

  defp retain_counter(source, previous) do
    case Map.fetch(previous, @counter) do
      {:ok, counter} -> Map.put_new(source, @counter, counter)
      :error -> source
    end
  end

  defp validate_base(:error, _revision), do: :ok

  defp validate_base({:ok, revision}, revision) when is_integer(revision) and revision > 0,
    do: :ok

  defp validate_base(_base, _revision), do: {:error, :revision_conflict}

  defp monotonic(counter, floor) when is_integer(counter) and counter < floor,
    do: invalid([@counter], "must not decrease below #{floor}")

  defp monotonic(_counter, _floor), do: :ok

  defp check_new_refs(source, previous, floor) do
    new_refs = MapSet.difference(occupied(source), occupied(previous))

    case Enum.min(new_refs, fn -> nil end) do
      number when is_integer(number) and number <= floor ->
        invalid(["participants", "p#{number}"], "was previously allocated and cannot be reused")

      _ ->
        :ok
    end
  end

  defp protect_numbered_edits(source, previous, revision, :error) when is_integer(revision) do
    if watermark(source) != watermark(previous) or
         numbered_participants(source) !== numbered_participants(previous),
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
