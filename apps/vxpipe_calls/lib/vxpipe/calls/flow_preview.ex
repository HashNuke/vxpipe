defmodule Vxpipe.Calls.FlowPreview do
  @moduledoc """
  Compile a private WebRTC preview without inserting a call, reserving routes
  or issuing bearer credentials. The returned plan is internal to the owner.
  """
  alias Vxpipe.Calls.{OperatorFlows, PreparedCallFactory, UserAuthorization}
  alias Vxpipe.CallEngine.Tool
  alias Vxpipe.Identity.Principal

  @denied {:error, :probe_denied}
  @blocked {:error, :unapproved_effect}

  def prepare(actor, tenant, id, revision, options) do
    with :ok <- authorize(actor, tenant),
         {:ok, result} <-
           OperatorFlows.fetch(actor, tenant, id, Keyword.put(options, :revision, revision)),
         :ok <- current(result, revision),
         {:ok, draft, substitutions} <- isolate(result.flow),
         {:ok, call} <-
           PreparedCallFactory.build(
             draft,
             %{},
             :web,
             Keyword.put(options, :diagnostic_profile, %{})
           ),
         true <- confined?(call.plan) do
      {:ok,
       %{plan: call.plan, source_digest: result.flow.source_digest, substitutions: substitutions}}
    else
      {:error, reason}
      when reason in [
             :recovery_unsupported,
             :stale_revision,
             :unapproved_effect,
             :outgoing_unsupported,
             :invalid_draft
           ] ->
        {:error, reason}

      false ->
        @blocked

      _ ->
        @denied
    end
  end

  def authorize(
        %Principal{
          credential_kind: :oauth,
          delegation: %{assigned_tenants: assigned, all_tenant_actions: %MapSet{}}
        } = actor,
        tenant
      )
      when is_map(assigned) do
    with :ok <- Vxpipe.Identity.Authorization.require_actor_identity(actor),
         :ok <- UserAuthorization.authorize_installation(actor, "diagnostics.read"),
         :ok <- UserAuthorization.authorize_tenant(actor, "flows.read", tenant),
         :ok <- UserAuthorization.authorize_tenant(actor, "calls.write", tenant),
         do: UserAuthorization.authorize_tenant(actor, "calls.read", tenant)
  end

  def authorize(_, _), do: @denied

  @doc false
  def pinned?(requested, stored, latest), do: requested == stored and stored == latest

  defp current(%{flow: flow, latest_revision: latest}, rev) do
    cond do
      not pinned?(rev, flow.revision, latest) -> {:error, :stale_revision}
      flow.validation_errors != [] -> {:error, :invalid_draft}
      true -> :ok
    end
  end

  defp isolate(%{flow_definition: %{"transfer_policy" => %{"recovery_destination" => destination}}})
       when not is_nil(destination),
       do: {:error, :recovery_unsupported}

  defp isolate(%{flow_definition: %{"outgoing_call" => _}}), do: {:error, :outgoing_unsupported}

  defp isolate(
         %{flow_definition: %{"incoming_call" => %{"caller" => caller}, "participants" => people} = flow_definition} =
           revision
       ) do
    if local_media?(flow_definition) and Enum.all?(people, &local_tools?/1) do
      changes =
        for {key, %{"type" => "human", "connection" => %{"service" => service}}} <- people,
            service != "web",
            do: key

      isolated =
        Enum.reduce(changes, flow_definition, fn key, acc ->
          admission = if key == caller, do: "start_call", else: "transfer"

          put_in(acc, ["participants", key, "connection"], %{
            "service" => "web",
            "mode" => "receive",
            "admission" => admission
          })
        end)

      {:ok, %{revision | flow_definition: isolated, routes: [], telephony_routes: []}, Enum.sort(changes)}
    else
      @blocked
    end
  end

  defp isolate(_), do: @blocked

  defp local_media?(flow_definition) do
    waits = flow_definition["wait_sounds"] || %{}

    Enum.all?(waits, fn {_, value} -> is_nil(value) end) and
      get_in(flow_definition, ["participants", "__entry__", "opening", "type"]) in [nil, "none", "text"]
  end

  defp local_tools?({_, person}) do
    Enum.all?(person["tools"] || %{}, fn
      {_, %{"type" => "platform", "tool" => tool}} ->
        tool in ~w(hangup get_current_time get_datetime idle)

      _ ->
        false
    end)
  end

  @doc false
  def isolated?(diagnostic, incoming, web, local), do: diagnostic and incoming and web and local

  defp confined?(plan) do
    isolated?(
      plan.diagnostic,
      plan.direction == :incoming,
      plan.transport == :web,
      plan.data_requests == %{}
    ) and
      Enum.all?(plan.participants, fn {_, person} ->
        web_only?(person) and Enum.all?(person.tools, &permitted?/1)
      end)
  end

  defp web_only?(%{kind: :human, connection: %{service: :web, mode: :receive}}), do: true
  defp web_only?(%{kind: kind, connection: nil}), do: kind in [:agent, :entry]
  defp web_only?(_), do: false

  defp permitted?({_, %{type: :participant_transfer}}), do: true

  defp permitted?({_, %{type: :platform, action: action}}),
    do: action in [Tool.Hangup, Tool.CurrentTime, Tool.GetDatetime, Tool.Idle]

  defp permitted?(_), do: false
end
