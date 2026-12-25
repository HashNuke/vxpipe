defmodule Vxpipe.Calls.PreparedCallFactory do
  @moduledoc false

  alias Vxpipe.CallEngine.{FlowDefinition, CallInvocation, ResolvedCallPlan}

  alias Vxpipe.Calls.{
    CallPlanCompiler,
    FlowCallerIds,
    FlowCredentials,
    FlowRevision,
    PreparedCall,
    PublicId
  }

  @spec build(FlowRevision.t(), map(), :web | :telephony, keyword()) ::
          {:ok, PreparedCall.t()} | {:error, term()}
  def build(%FlowRevision{} = revision, initial_variables, transport, options)
      when is_map(initial_variables) and transport in [:web, :telephony] and is_list(options) do
    with {:ok, flow_definition} <-
           FlowDefinition.new(revision.flow_definition,
             resource_id: revision.flow_id,
             revision: revision.revision
           ),
         {:ok, flow_definition} <- outgoing_destination(flow_definition, Keyword.get(options, :outgoing_to)),
         :ok <- FlowCredentials.check(flow_definition, revision.tenant_key, options),
         {:ok, references} <- FlowCallerIds.prepare(flow_definition, revision.tenant_key, options),
         {:ok, invocation} <- invocation(revision, initial_variables, transport, options),
         {:ok, plan} <-
           CallPlanCompiler.compile(
             flow_definition,
             invocation,
             Keyword.put(
               options,
               :agent_protocol,
               Map.get(revision.compiled_metadata, "agent_protocol")
             )
           ),
         {:ok, plan} <- Vxpipe.Calls.DataRequestPolicy.pin(flow_definition, revision, plan, options),
         :ok <- FlowCallerIds.verify_plan(plan, references),
         {:ok, plan} <- FlowCredentials.pin(flow_definition, plan, options),
         {:ok, plan} <- Vxpipe.CallEngine.prepare_call_audio(plan, options) do
      plan = Vxpipe.Calls.ProbePolicy.pin(plan, options)
      {:ok, prepared_call(plan, revision.routes, initial_variables, options)}
    end
  end

  @phone_number ~r/\A\+[1-9][0-9]{1,14}\z/

  # An outgoing callee either has a fixed number in its flow or takes the request's
  # `to`. The resolved number is pinned into the plan, so the dial and the plan digest
  # agree on whom this call reaches.
  defp outgoing_destination(%FlowDefinition{direction: :outgoing} = flow_definition, to) do
    callee = Map.fetch!(flow_definition.participants, flow_definition.entry_caller)

    case {callee.connection.number, to} do
      {nil, nil} ->
        {:error, :to_required}

      {nil, to} when is_binary(to) ->
        if Regex.match?(@phone_number, to) do
          callee = %{callee | connection: %{callee.connection | number: to}}

          {:ok,
           %{
             flow_definition
             | participants: Map.put(flow_definition.participants, callee.flow_key, callee)
           }}
        else
          {:error, :invalid_to}
        end

      {_fixed, nil} ->
        {:ok, flow_definition}

      {_fixed, _to} ->
        {:error, :to_not_allowed}
    end
  end

  defp outgoing_destination(flow_definition, nil), do: {:ok, flow_definition}
  defp outgoing_destination(_flow, _to), do: {:error, :to_not_allowed}

  defp invocation(revision, initial_variables, transport, options) do
    CallInvocation.new(
      %{
        flow: %{id: revision.flow_id, revision: revision.revision},
        initial_variables: initial_variables,
        transport: %{type: Atom.to_string(transport)}
      },
      tenant_id: revision.tenant_key,
      actor_id: generated_id(options, :actor_id_generator),
      call_id: generated_id(options, :call_id_generator),
      room_id: generated_id(options, :room_id_generator),
      tenant_timezone: revision.tenant_timezone
    )
  end

  defp prepared_call(%ResolvedCallPlan{} = plan, routes, initial_variables, options) do
    %PreparedCall{
      id: plan.call_id,
      tenant_key: plan.tenant_id,
      flow_id: plan.flow_id,
      flow_revision: plan.flow_revision,
      schema_version: plan.schema_version,
      participant_routes: Map.new(routes, &{&1.key, &1.participant_ref}),
      entry_caller: plan.entry_caller,
      entry_receiver: plan.entry_receiver,
      initial_variables: initial_variables,
      plan: plan,
      plan_digest: plan_digest(plan),
      state: :prepared,
      room_id: plan.room_id,
      created_at: now(options),
      started_at: nil,
      ended_at: nil,
      incarnation_id: nil,
      terminal_reason: nil
    }
  end

  defp plan_digest(plan) do
    plan
    |> Vxpipe.Calls.TelephonyPlanEncoding.encode()
    |> then(&:crypto.hash(:sha256, &1))
  end

  defp now(options), do: Keyword.get_lazy(options, :now, &DateTime.utc_now/0)

  defp generated_id(options, key) do
    options
    |> Keyword.get(key, &PublicId.uuid/0)
    |> then(& &1.())
  end
end
