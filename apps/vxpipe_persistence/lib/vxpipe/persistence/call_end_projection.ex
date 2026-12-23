defmodule Vxpipe.Persistence.CallEndProjection do
  @moduledoc false

  import Ecto.Query
  alias Vxpipe.Calls.CallFact
  alias Vxpipe.Persistence.Schema.CallFact, as: StoredFact
  alias Vxpipe.Persistence.Schema.Call

  @spec apply(module(), Call.t(), CallFact.t()) :: {:ok, Call.t()} | {:error, atom()}
  def apply(_repo, %Call{} = call, %CallFact{kind: kind})
      when kind != :archive_stream_closed,
      do: {:ok, call}

  # Cleanup acknowledges the transport. An explicit room decision is
  # stronger evidence of who ended a started call than a cleanup request.
  def apply(
        repo,
        %Call{
          gateway_cleanup_required: true,
          gateway_cleanup_completed_at: %DateTime{},
          hangup_requested_at: %DateTime{}
        } = call,
        %CallFact{kind: :archive_stream_closed, occurred_at: occurred} = fact
      ) do
    reason = if call.started_at, do: end_reason(fact)

    cond do
      DateTime.compare(occurred, call.started_at || call.created_at) == :lt or
          not consistent_close?(repo, call, occurred) ->
        {:error, :call_end_conflict}

      call.state == :ended and call.terminal_reason == reason ->
        {:ok, call}

      call.state == :ended and (call.terminal_reason != :api_hangup or is_nil(reason)) ->
        {:ok, call}

      true ->
        call
        |> Call.cleanup_cancellation_changeset(reason || :api_hangup)
        |> repo.update()
        |> normalize_update()
    end
  end

  def apply(
        repo,
        %Call{
          gateway_cleanup_required: true,
          gateway_cleanup_completed_at: %DateTime{},
          state: :admitting,
          started_at: nil
        } = call,
        %CallFact{kind: :archive_stream_closed, occurred_at: occurred} = fact
      ) do
    if DateTime.compare(occurred, call.created_at) != :lt and
         consistent_close?(repo, call, occurred) do
      call
      |> Call.end_changeset(microsecond_precision(occurred), end_reason(fact))
      |> repo.update()
      |> normalize_update()
    else
      {:error, :call_end_conflict}
    end
  end

  def apply(
        repo,
        %Call{
          gateway_cleanup_required: true,
          gateway_cleanup_completed_at: nil,
          state: state,
          started_at: nil,
          hangup_requested_at: requested
        } = call,
        %CallFact{kind: :archive_stream_closed, occurred_at: occurred}
      )
      when state == :admitting or (state == :failed and not is_nil(requested)) do
    if DateTime.compare(occurred, call.created_at) in [:eq, :gt] and
         consistent_close?(repo, call, occurred),
       do: {:ok, call},
       else: {:error, :call_end_conflict}
  end

  def apply(
        repo,
        %Call{state: :running, started_at: %DateTime{}} = call,
        %CallFact{kind: :archive_stream_closed, occurred_at: %DateTime{} = ended_at} = fact
      ) do
    if DateTime.compare(ended_at, call.started_at) in [:eq, :gt] and
         consistent_close?(repo, call, ended_at) do
      if call.gateway_cleanup_required and is_nil(call.gateway_cleanup_completed_at) do
        {:ok, call}
      else
        call
        |> Call.end_changeset(microsecond_precision(ended_at), end_reason(fact))
        |> repo.update()
        |> normalize_update()
      end
    else
      {:error, :call_end_conflict}
    end
  end

  def apply(
        _repo,
        %Call{state: :ended, ended_at: %DateTime{} = ended_at} = call,
        %CallFact{kind: :archive_stream_closed, occurred_at: %DateTime{} = occurred_at}
      ) do
    if DateTime.compare(ended_at, occurred_at) == :eq,
      do: {:ok, call},
      else: {:error, :call_end_conflict}
  end

  def apply(_repo, %Call{state: :failed} = call, %CallFact{kind: :archive_stream_closed}) do
    case Vxpipe.Persistence.ResolvedPlanCodec.decode(call.resolved_plan) do
      {:ok, %{direction: :outgoing}} -> {:ok, call}
      _other -> {:error, :call_not_running}
    end
  end

  def apply(_repo, %Call{}, %CallFact{kind: :archive_stream_closed}),
    do: {:error, :call_not_running}

  defp consistent_close?(repo, call, occurred) do
    occurred = microsecond_precision(occurred)

    not repo.exists?(
      from(fact in StoredFact,
        where:
          fact.call_id == ^call.id and fact.incarnation_id == ^call.incarnation_id and
            fact.kind == "archive_stream_closed" and fact.occurred_at != ^occurred
      )
    )
  end

  defp end_reason(%CallFact{payload: %{"source_reason" => ["shutdown", name]}}),
    do: terminal_reason(name)

  defp end_reason(_fact), do: nil

  @doc false
  def terminal_reason("no_key_pressed"), do: :no_key_pressed
  def terminal_reason("api_hangup"), do: :api_hangup
  def terminal_reason("agent_hangup"), do: :agent_hangup
  def terminal_reason("remote_hangup"), do: :remote_hangup
  def terminal_reason("maximum_duration_reached"), do: :maximum_duration_reached
  def terminal_reason(_), do: nil

  defp microsecond_precision(%DateTime{microsecond: {value, _precision}} = datetime) do
    %{datetime | microsecond: {value, 6}}
  end

  defp normalize_update({:ok, %Call{} = call}), do: {:ok, call}
  defp normalize_update({:error, _changeset}), do: {:error, :call_end_projection_failed}
end
