defmodule Vxpipe.CallEngine.CallVariables do
  @moduledoc """
  Owns the private, sectioned variables for one room incarnation.
  """

  use GenServer

  @behaviour Vxpipe.CallEngine.Readiness.Adapter

  alias Vxpipe.CallEngine.CallVariables.{
    ArchivalPort,
    BaselineSnapshot,
    InspectionPort,
    State,
    UpdateSnapshot
  }

  alias Vxpipe.CallEngine.Command.{PatchVariables, ReadCallVariables, UpdateCallVariables}
  alias Vxpipe.CallEngine.{Error, Id, ResolvedCallPlan}
  alias Vxpipe.CallEngine.DataRequest.{Decisions, Notifications, Revocation}
  alias Vxpipe.CallEngine.Readiness.Resource

  @call_timeout 5_000
  @max_update_bytes 16_384
  @max_snapshot_bytes 65_536

  def start_link(options) do
    name = if Keyword.get(options, :register, true), do: via(options), else: nil
    GenServer.start_link(__MODULE__, options, name: name)
  end

  def child_spec(options) do
    %{
      id: {__MODULE__, Keyword.fetch!(options, :incarnation_id)},
      start: {__MODULE__, :start_link, [options]},
      restart: :temporary,
      significant: true
    }
  end

  @spec whereis(String.t()) :: pid() | nil
  def whereis(incarnation_id) when is_binary(incarnation_id) do
    case Vxpipe.CallEngine.ProcessNames.entries(registry_key(incarnation_id)) do
      [{server, _value}] -> server
      [] -> nil
    end
  end

  def patch(server, principal, id, variables),
    do: patch(server, PatchVariables.new(principal, id, variables))

  def patch(server, %PatchVariables{} = command),
    do: GenServer.call(server, command, @call_timeout)

  def caller_connection(server, participant, event, id, attachment),
    do:
      GenServer.call(
        server,
        {:caller_connection, participant, event, id, attachment},
        @call_timeout
      )

  def data_event(server, notice, action)
      when action in [:prepare, :withdraw, :cancel_retry, :stop_retry] or
             (is_tuple(action) and elem(action, 0) in [:accept, :consumed]),
      do: GenServer.call(server, {:data_event, notice, action}, 180)

  @doc "Reconcile a room deadline or final delivery failure against the same writer as callbacks."
  def data_outcome(server, id, reason, activation) when reason in [:timeout, :delivery_failed],
    do: GenServer.call(server, {:data_outcome, id, reason, activation}, 180)

  def resolve_data(server, id, reason, activation) when reason in [:timeout, :delivery_failed],
    do: :gen_server.send_request(server, {:data_outcome, id, reason, activation})

  def request_data(server, context),
    do: GenServer.call(server, {:request_data, context}, @call_timeout)

  def reserve_data(server, context),
    do: :gen_server.send_request(server, {:request_data, context})

  # Keep the room's sender identity and ordering with reserve_data/2. A
  # caller interruption must never block on a busy variable writer.
  def finish_retry(server, notice, action) when action in [:cancel_retry, :stop_retry] do
    ref = :gen_server.send_request(server, {:data_event, notice, action})
    :gen_server.receive_response(ref, 0)
    :ok
  end

  @spec read(GenServer.server(), ReadCallVariables.t(), timeout()) ::
          {:ok, map()} | {:error, Error.t()}
  def read(server, %ReadCallVariables{} = command, timeout \\ @call_timeout) do
    GenServer.call(server, {:read, command}, timeout)
  end

  @spec update(GenServer.server(), UpdateCallVariables.t(), timeout()) ::
          {:ok, map()} | {:error, Error.t()}
  def update(server, %UpdateCallVariables{} = command, timeout \\ @call_timeout) do
    GenServer.call(server, {:update, command}, timeout)
  end

  @doc false
  def briefing_values(server), do: GenServer.call(server, :briefing_values, @call_timeout)

  @impl Vxpipe.CallEngine.Readiness.Adapter
  def readiness(server) do
    GenServer.call(server, :readiness, @call_timeout)
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  @impl true
  def init(options) do
    plan = Keyword.fetch!(options, :plan)
    incarnation_id = Keyword.fetch!(options, :incarnation_id)

    grants =
      Map.new(ResolvedCallPlan.room_participants(plan), fn {_flow_key, participant} ->
        {participant.participant_id, participant.variable_permissions.grants}
      end)

    state =
      %State{
        tenant_id: plan.tenant_id,
        readiness_resource: Resource.new(:call_variables, :room, __MODULE__, options),
        call_id: plan.call_id,
        room_id: plan.room_id,
        incarnation_id: incarnation_id,
        sections: plan.call_variables.sections,
        requests: Vxpipe.CallEngine.DataRequest.Ledger.new(plan, options),
        grants: grants,
        archival_port: ArchivalPort.new(Keyword.get(options, :archive_handoff)),
        inspection_port: InspectionPort.new(plan),
        source_policy: Keyword.get(options, :archive_source_policy, %{"revision" => 0}),
        global_revision: 0
      }

    Revocation.subscribe(state.requests)
    {:ok, Decisions.initialize(state), {:continue, :archive_baseline}}
  end

  @impl true
  def handle_continue(:archive_baseline, state) do
    snapshot = baseline_snapshot(state)
    :ok = ArchivalPort.handoff(state.archival_port, snapshot)
    :ok = InspectionPort.offer(state.inspection_port, snapshot)
    {:noreply, state}
  end

  @impl true
  def handle_call(:briefing_values, _from, state) do
    {:reply, Map.new(state.sections, fn {name, section} -> {name, section.value} end), state}
  end

  def handle_call(:readiness, _from, state) do
    {:reply, {:ok, state.readiness_resource, :ready}, state}
  end

  def handle_call({:read, command}, _from, state) do
    result =
      with :ok <- authorize_identity(command, state),
           {:ok, names} <- authorized_sections(command, state),
           :ok <- ensure_current(command.deadline) do
        sections =
          Map.new(names, fn name ->
            section = Map.fetch!(state.sections, name)
            {name, %{"revision" => section.revision, "value" => section.value}}
          end)

        collection_schemas =
          for name <- names,
              state.grants[command.participant_id][name] == :read_write,
              into: %{},
              do: {name, Map.fetch!(state.sections, name).schema}

        {:ok,
         %{
           "global_revision" => state.global_revision,
           "sections" => sections,
           "collection_schemas" => collection_schemas
         }}
      end

    {:reply, result, state}
  end

  def handle_call({:disable_destination, id}, _from, state),
    do: {:reply, :ok, Revocation.disable_destination(state, id)}

  def handle_call({:caller_connection, participant, event, id, attachment}, {room, _}, state) do
    state =
      if participant == state.requests.caller_id and event == :attach,
        do: put_in(state.requests.room, room),
        else: state

    {:reply, :ok, Revocation.connection(state, participant, event, id, attachment)}
  end

  def handle_call({:data_event, notice, action}, {room, _}, state) do
    {reply, next} = Notifications.deliver(state, notice, action, room)
    {:reply, reply, next}
  end

  def handle_call({:data_delivery, attempt}, _from, state),
    do: {:reply, Vxpipe.CallEngine.DataRequest.Delivery.authorize(state.requests, attempt), state}

  def handle_call({:data_request_target, destination, id}, _from, state),
    do: {:reply, Vxpipe.CallEngine.DataRequest.Index.target(state, destination, id), state}

  def handle_call({:data_access, caller, connection, action}, _from, state) do
    {:reply,
     Vxpipe.CallEngine.DataRequest.Access.authorization(
       state.requests,
       caller,
       connection,
       action
     ), state}
  end

  def handle_call(%PatchVariables{} = command, _from, state) do
    case Vxpipe.CallEngine.CallVariables.ExternalPatch.apply_patch(state, command) do
      {:ok, key, next, snapshot} ->
        next =
          if snapshot do
            :ok = ArchivalPort.handoff(next.archival_port, snapshot)
            :ok = InspectionPort.offer(next.inspection_port, snapshot)

            Decisions.evidence(
              next,
              for({name, [_ | _]} <- snapshot.changed_paths_by_section, do: name),
              snapshot.request_id,
              snapshot.source == :data_request
            )
          else
            next
          end

        {digest, receipt} = Map.fetch!(next.requests.receipts, key)

        if snapshot && snapshot.source == :data_request do
          Notifications.track(next.requests, digest, receipt)
        end

        {:reply, {:ok, receipt}, next}

      {:error, reason} ->
        {:reply, {:error, reason}, state}
    end
  end

  def handle_call({:data_outcome, id, reason, activation}, {room, _}, state) do
    {reply, requests} =
      Vxpipe.CallEngine.DataRequest.Window.finish(state.requests, id, room, activation, reason)

    {:reply, reply, %{state | requests: requests}}
  end

  def handle_call({:request_data, %{retry_event: _}}, {pid, _}, state)
      when pid != state.requests.room,
      do: {:reply, {:error, :forbidden}, state}

  def handle_call({:request_data, context}, _from, state) do
    {reply, next} = Vxpipe.CallEngine.DataRequest.Ledger.admit(state, context)
    {:reply, reply, next}
  end

  def handle_call({:update, command}, _from, state) do
    case apply_update(command, state) do
      {:ok, result, state} -> {:reply, {:ok, result}, state}
      {:error, error} -> {:reply, {:error, error}, state}
    end
  end

  defp apply_update(command, %State{} = state) do
    with :ok <- authorize_identity(command, state),
         :ok <- authorize_write(command, state),
         :ok <- ensure_current(command.deadline),
         :ok <- ensure_operation_size(command.operation),
         {:ok, section} <- fetch_section(command.section, state),
         :ok <- ensure_revision(command.expected_revision, section),
         {:ok, candidate} <- update_candidate(command.operation, section),
         :ok <- validate_candidate(candidate, section),
         :ok <- ensure_snapshot_size(candidate) do
      persist_update(command, state, section, candidate)
    end
  end

  @doc false
  def merge_external(section, patch) do
    with {:ok, candidate} <- update_candidate({:merge, patch}, section),
         :ok <- validate_candidate(candidate, section),
         :ok <- ensure_snapshot_size(candidate) do
      {:ok, %{section | value: candidate, revision: section.revision + 1},
       changed_paths(section.value || %{}, candidate, [])}
    end
  end

  defp persist_update(%{source: :dtmf}, state, %{value: value} = section, value) do
    {:ok, update_result(state, section), state}
  end

  defp persist_update(command, state, section, candidate) do
    paths = changed_paths(section.value || %{}, candidate, [])
    revision = section.revision + 1
    global_revision = state.global_revision + 1
    section = %{section | value: candidate, revision: revision}

    state = %{
      state
      | sections: Map.put(state.sections, section.name, section),
        global_revision: global_revision
    }

    snapshot = update_snapshot(command, state, section, paths)
    :ok = ArchivalPort.handoff(state.archival_port, snapshot)
    :ok = InspectionPort.offer(state.inspection_port, snapshot)

    {:ok, update_result(state, section),
     Decisions.evidence(state, if(paths == [], do: [], else: [section.name]))}
  end

  defp update_result(state, section) do
    %{
      "section" => section.name,
      "revision" => section.revision,
      "global_revision" => state.global_revision,
      "value" => section.value
    }
  end

  defp authorize_identity(command, state) do
    if command.tenant_id == state.tenant_id and command.room_id == state.room_id and
         command.incarnation_id == state.incarnation_id and
         Map.has_key?(state.grants, command.participant_id) do
      :ok
    else
      {:error, Error.new(:call_variables_forbidden, "Call Variables access is forbidden.")}
    end
  end

  defp authorized_sections(%ReadCallVariables{sections: :all_permitted} = command, state) do
    grants = Map.fetch!(state.grants, command.participant_id)
    {:ok, for({name, mode} <- grants, mode in [:read, :read_write], do: name)}
  end

  defp authorized_sections(command, state) do
    grants = Map.fetch!(state.grants, command.participant_id)

    case Enum.find(command.sections, fn section ->
           Map.get(grants, section) not in [:read, :read_write] or
             not Map.has_key?(state.sections, section)
         end) do
      nil -> {:ok, command.sections}
      section -> forbidden_section(section)
    end
  end

  defp authorize_write(command, state) do
    grants = Map.fetch!(state.grants, command.participant_id)

    if Map.get(grants, command.section) == :read_write and
         Map.has_key?(state.sections, command.section) do
      :ok
    else
      forbidden_section(command.section)
    end
  end

  defp forbidden_section(section) do
    {:error,
     Error.new(:call_variables_forbidden, "Call Variables access is forbidden.",
       details: %{"section" => section}
     )}
  end

  defp ensure_current(deadline) do
    if DateTime.compare(deadline, DateTime.utc_now()) == :gt do
      :ok
    else
      {:error, Error.new(:deadline_exceeded, "The Call Variables command deadline elapsed.")}
    end
  end

  defp ensure_operation_size(operation) do
    case encoded_size(operation_value(operation)) do
      {:ok, size} when size <= @max_update_bytes -> :ok
      _other -> invalid_update("operation exceeds the encoded-byte limit")
    end
  end

  defp operation_value({:merge, data}), do: data
  defp operation_value({:put, variable, value}), do: %{"variable" => variable, "value" => value}

  defp fetch_section(name, state) do
    case Map.fetch(state.sections, name) do
      {:ok, section} -> {:ok, section}
      :error -> forbidden_section(name)
    end
  end

  defp ensure_revision(:current, _section), do: :ok

  defp ensure_revision(expected, section) do
    if expected == section.revision do
      :ok
    else
      {:error,
       Error.new(:call_variables_revision_conflict, "The Call Variables revision is stale.",
         details: %{"section" => section.name, "current_revision" => section.revision}
       )}
    end
  end

  defp update_candidate({:merge, data}, section) do
    {:ok, deep_merge(section.value || %{}, data)}
  end

  defp update_candidate({:put, variable, value}, section) do
    properties = Map.get(section.schema, "properties", %{})

    if Map.has_key?(properties, variable) do
      {:ok, Map.put(section.value || %{}, variable, value)}
    else
      invalid_update("variable is not declared in the section schema")
    end
  end

  defp deep_merge(left, right) do
    Map.merge(left, right, fn _key, old, new ->
      if is_map(old) and is_map(new), do: deep_merge(old, new), else: new
    end)
  end

  defp validate_candidate(candidate, section) do
    case JSV.validate(candidate, section.validator, cast: false) do
      {:ok, ^candidate} -> :ok
      {:error, _reason} -> invalid_update("candidate does not match the section schema")
    end
  end

  defp ensure_snapshot_size(candidate) do
    case encoded_size(candidate) do
      {:ok, size} when size <= @max_snapshot_bytes -> :ok
      _other -> invalid_update("result exceeds the encoded-byte limit")
    end
  end

  defp encoded_size(value) do
    {:ok, value |> JSON.encode!() |> byte_size()}
  rescue
    Protocol.UndefinedError -> :error
    ArgumentError -> :error
  end

  defp invalid_update(reason) do
    {:error,
     Error.new(:invalid_call_variables_update, "The Call Variables update is invalid.",
       details: %{"reason" => reason}
     )}
  end

  # JSON null is a value. A missing property must compare differently.
  defp changed_paths(value, value, _path), do: []

  defp changed_paths(old, new, path) when is_map(old) or is_map(new) do
    before = if is_map(old), do: old, else: %{}
    after_write = if is_map(new), do: new, else: %{}
    keys = Enum.sort(Enum.uniq(Map.keys(before) ++ Map.keys(after_write)))

    case keys do
      [] ->
        [path]

      keys ->
        Enum.flat_map(keys, fn key ->
          changed_paths(
            Map.get(before, key, :missing),
            Map.get(after_write, key, :missing),
            path ++ [key]
          )
        end)
    end
  end

  defp changed_paths(_old, _new, path), do: [path]

  defp update_snapshot(command, state, section, paths) do
    %UpdateSnapshot{
      id: Id.generate(:variable_snapshot),
      command_id: command.id,
      tenant_id: state.tenant_id,
      call_id: state.call_id,
      room_id: state.room_id,
      incarnation_id: state.incarnation_id,
      participant_id: command.participant_id,
      activation_id: command.activation_id,
      source_participant_id: command.source_participant_id,
      correlation_id: command.correlation_id,
      source: command.source,
      event_id: command.event_id,
      changed_paths: paths,
      section: section.name,
      section_revision: section.revision,
      global_revision: state.global_revision,
      sections: snapshot_sections(state.sections),
      source_policy: state.source_policy,
      occurred_at: DateTime.utc_now()
    }
  end

  defp baseline_snapshot(state) do
    %BaselineSnapshot{
      id: Id.generate(:variable_snapshot),
      tenant_id: state.tenant_id,
      call_id: state.call_id,
      room_id: state.room_id,
      incarnation_id: state.incarnation_id,
      global_revision: 0,
      sections: snapshot_sections(state.sections),
      source_policy: state.source_policy,
      occurred_at: DateTime.utc_now()
    }
  end

  @doc false
  def snapshot_sections(sections) do
    Map.new(sections, fn {name, current} ->
      {name, %{revision: current.revision, value: current.value}}
    end)
  end

  defp via(options) do
    incarnation_id = Keyword.fetch!(options, :incarnation_id)
    Vxpipe.CallEngine.ProcessNames.name(registry_key(incarnation_id))
  end

  defp registry_key(incarnation_id), do: {:call_variables, incarnation_id}
end
