defmodule Vxpipe.CallEngine.Guardrails.TranscriptAccess do
  @moduledoc "Checks guardrail inputs and fixed speech against the live transcript policy."

  alias Vxpipe.CallEngine.TranscriptRouter
  alias Vxpipe.CallEngine.TranscriptRouter.Projection

  def permitted_for_check?(state, :before_turn, correlation),
    do: input_route?(state, correlation.source_participant_id, correlation.source_policy_revision)

  def permitted_for_check?(_state, _event, _correlation), do: true

  def literal_route(%{enforce_input_route?: false}, _, _), do: :readable

  def literal_route(%{participant_id: agent, incarnation_id: incarnation}, agent, revision)
      when is_binary(incarnation) and is_binary(agent) and is_integer(revision) do
    with router when is_pid(router) <- TranscriptRouter.whereis(incarnation),
         {:ok, %{source_policy: %{"media_policy_revision" => ^revision}} = decision} <-
           TranscriptRouter.project_current(router, agent, MapSet.new([agent])) do
      if MapSet.member?(decision.recipient_participant_ids, agent), do: :readable, else: :private
    else
      _ -> :expired
    end
  end

  def literal_route(_, _, _), do: :expired

  def input_route?(%{enforce_input_route?: false}, _source, _revision), do: true

  def input_route?(state, source, revision) when is_binary(source) and is_integer(revision) do
    projection = %Projection{
      tenant_id: state.tenant_id,
      room_id: state.room_id,
      incarnation_id: state.incarnation_id,
      source_participant_id: source,
      policy_revision: revision,
      recipient_participant_ids: MapSet.new([state.participant_id])
    }

    TranscriptRouter.permitted?(projection, state.participant_id)
  end

  def input_route?(_state, _source, _revision), do: false

  def literal_access(open?, routed?) do
    cond do
      not open? -> :deny
      routed? -> :remember
      true -> :speak_only
    end
  end
end
