defmodule Vxpipe.Calls.ProbePolicy do
  @moduledoc """
  Checks an operator-approved diagnostic against the actual pinned plan.
  Every participant is checked, including destinations outside the initial room.
  """
  alias Vxpipe.CallEngine.Telephony.AsteriskAccount
  alias Vxpipe.CallEngine.Tool
  alias Vxpipe.Calls.{CallReadAccess, Principal, Repositories}

  @denied {:error, :probe_denied}

  def probe?(%{plan: %{diagnostic: true}}), do: true
  def probe?(_), do: false

  def allow_new_token(call), do: if(probe?(call), do: @denied, else: :ok)

  def validate(principal, key, call, options) do
    case Keyword.fetch(options, :diagnostic_profile) do
      {:ok, profile} -> check(principal, key, call.plan, profile)
      :error -> :ok
    end
  end

  def pin(plan, options) do
    case Keyword.fetch(options, :diagnostic_profile) do
      {:ok, profile} ->
        cap = min(Map.get(profile, "max_duration_ms", 180_000), 180_000)
        %{plan | diagnostic: true, max_duration_ms: min(plan.max_duration_ms, cap)}

      :error ->
        plan
    end
  end

  def entitled?(%Principal{tenant_key: tenant, api_key_id: key} = actor, participant, %{
        "tenant" => tenant,
        "api_key_id" => key,
        "participant" => participant,
        "transcription" => true
      }) do
    CallReadAccess.tenant_key(actor) == {:ok, tenant}
  end

  def entitled?(_, _, _), do: false

  def current?(%Principal{api_key_id: id}, {:platform, digest}, options) do
    with {:ok, repository} <- Repositories.fetch(options, :access_key_repository),
         {:ok, ^id} <- Repositories.call(repository, :authenticate_platform, [digest]) do
      true
    else
      _ -> false
    end
  end

  def current?(%Principal{tenant_key: tenant, api_key_id: id}, {:tenant, digest}, options) do
    with {:ok, repository} <- Repositories.fetch(options, :credential_repository),
         {:ok, %{id: ^id, tenant_key: ^tenant, revoked_at: nil, scopes: scopes}} <-
           Repositories.call(repository, :fetch_api_key, [tenant, digest]) do
      MapSet.member?(scopes, :calls)
    else
      _ -> false
    end
  end

  def check(actor, participant, plan, profile) do
    with true <- entitled?(actor, participant, profile),
         true <- pinned?(plan, profile),
         true <- safe_participants?(plan, profile) do
      :ok
    else
      _ -> @denied
    end
  end

  defp pinned?(
         %{
           direction: :incoming,
           tenant_id: tenant,
           flow_id: flow,
           flow_revision: rev,
           data_requests: requests
         },
         %{"tenant" => tenant, "flow_id" => flow, "revision" => rev} = profile
       ) do
    Enum.all?(requests, fn
      {_, %{destination: %{tenant: ^tenant, id: id, revision: revision, url: url}}} ->
        %{"id" => id, "revision" => revision, "url" => url} in Map.get(
          profile,
          "sandbox_requests",
          []
        )

      _ ->
        false
    end)
  end

  defp pinned?(_, _), do: false

  def recording?(%{media_policy: %{record_audio: true}} = plan, %{"recording" => true}) do
    Enum.all?(plan.participants, fn
      {_, %{while_present: %{record_audio: mode}}} -> mode in [true, :inherit]
      _ -> false
    end)
  end

  def recording?(_, _), do: false

  def approved_route?(entry, transfers, expected), do: entry == expected and transfers == expected

  defp safe_participants?(
         %{phone_handler: %Vxpipe.CallEngine.Flow.PhoneHandler{} = handler} = plan,
         profile
       ) do
    keys = [plan.entry_receiver | List.wrap(handler.fallback)]
    caller = plan.participants[plan.entry_caller]

    with %{
           "transport" => "sip",
           "sip_phone_entry" => entry,
           "sip_transfers" => targets,
           "participant" => account,
           "sip_extension" => inbound
         }
         when is_binary(inbound) <- profile,
         true <- AsteriskAccount.extension?(inbound),
         {:ok, _} <- Vxpipe.CallEngine.Diagnostics.ProbePolicy.peer_scope(plan),
         true <- approved_entry?(plan.transport, caller.connection, profile) do
      expected =
        for key <- keys,
            do: %{
              "account" => account,
              "extension" => Map.fetch!(plan.participants, key).connection.number
            }

      approved_route?(entry, targets, expected) and Enum.uniq(targets) == targets and
        Enum.all?(keys, fn key ->
          phone = Map.fetch!(plan.participants, key)
          phone.connection.number != inbound and approved_participant?(key, phone, plan, profile)
        end)
    else
      _ -> false
    end
  end

  defp safe_participants?(_, %{"sip_phone_entry" => _}), do: false

  defp safe_participants?(plan, profile) do
    caller = plan.entry_caller
    receiver = plan.entry_receiver

    case plan.participants do
      %{
        ^caller => %{kind: :human, transfers: []} = source,
        ^receiver => %{kind: :agent},
        "__entry__" => %{kind: :entry, transfers: [^receiver]}
      } = participants ->
        approved_entry?(plan.transport, source.connection, profile) and
          Enum.all?(participants, fn {ref, participant} ->
            approved_participant?(ref, participant, plan, profile) and
              Enum.all?(participant.tools, fn {_, tool} -> allowed?(tool, profile) end)
          end)

      _ ->
        false
    end
  end

  defp approved_participant?("__entry__", _, _, _), do: true
  defp approved_participant?(caller, _, %{entry_caller: caller}, _), do: true

  defp approved_participant?(
         ref,
         %{kind: :agent, flow_key: ref, connection: nil} = agent,
         plan,
         _
       ) do
    approved_transfers?(agent, plan)
  end

  defp approved_participant?(
         _,
         %{
           kind: :human,
           transfers: [],
           connection: %{
             service: service,
             mode: :dial,
             admission: :transfer,
             connection_type: "sip",
             sip_credential_id: id,
             number: extension
           }
         },
         %{transport: :telephony},
         %{"sip_transfers" => targets}
       )
       when is_list(targets) do
    AsteriskAccount.matches?(service, id) and AsteriskAccount.extension?(extension) and
      %{"account" => id, "extension" => extension} in targets
  end

  defp approved_participant?(_, _, _, _), do: false

  defp approved_transfers?(%{transfers: [], tools: tools}, _),
    do: not Map.has_key?(tools, "transfer")

  defp approved_transfers?(
         %{
           participant_id: source,
           flow_key: key,
           transfers: routes,
           tools: %{
             "transfer" => %{
               type: :participant_transfer,
               transfer: %{
                 source_flow_key: key,
                 source_participant_id: source,
                 targets: targets
               }
             }
           }
         },
         plan
       ) do
    MapSet.new(routes) == MapSet.new(Map.keys(targets)) and
      Enum.all?(targets, fn {ref, target} ->
        target.flow_key == ref and ref not in [plan.entry_caller, "__entry__"] and
          match?(
            %{participant_id: id} when id == target.participant_id,
            Map.get(plan.participants, ref)
          )
      end)
  end

  defp approved_transfers?(_, _), do: false

  defp approved_entry?(:web, %{service: :web, mode: :receive, admission: :start_call}, profile),
    do: Map.get(profile, "transport", "web") == "web"

  defp approved_entry?(
         :telephony,
         %{
           service: service,
           mode: :receive,
           admission: :start_call,
           connection_type: "sip",
           sip_credential_id: id
         },
         %{"participant" => id, "transport" => "sip"}
       ),
       do: AsteriskAccount.matches?(service, id)

  defp approved_entry?(_, _, _), do: false

  defp allowed?(%{name: "transfer", type: :participant_transfer}, _), do: true

  defp allowed?(%{type: :platform, action: Tool.DataRequest}, %{"sandbox_requests" => [_ | _]}),
    do: true

  defp allowed?(%{type: :platform, action: action}, _),
    do: action in [Tool.CurrentTime, Tool.GetDatetime, Tool.Hangup, Tool.Idle]

  defp allowed?(
         %{
           type: :mcp,
           remote: %{
             scope: {:tenant, tenant},
             integration_id: integration,
             configuration_generation: config,
             catalog_generation: catalog,
             credential_generation: credential,
             remote_name: name
           }
         },
         %{"tenant" => tenant, "sandbox_mcp" => tools}
       )
       when is_list(tools) do
    %{
      "integration_id" => integration,
      "configuration_generation" => config,
      "catalog_generation" => catalog,
      "credential_generation" => credential,
      "remote_name" => name
    } in tools
  end

  defp allowed?(_, _), do: false
end
