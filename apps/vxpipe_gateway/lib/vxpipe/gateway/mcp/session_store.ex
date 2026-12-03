defmodule Vxpipe.Gateway.MCP.SessionStore do
  @moduledoc """
  Principal-bound registry for MCP sessions with request-ID deduplication.

  Each session binds an opaque session ID to the `{principal, version}` pair
  that opened it. Validation of the binding and claiming of the JSON-RPC
  request ID happen atomically inside a single GenServer call so retries
  cannot interleave a check with an insert.

  `admit/5` and `close/4` return the negotiated revision on success so the
  transport needs no follow-up lookup. Replay and capacity failures also carry
  the negotiated revision.
  """

  use GenServer

  @default_limit 10_000
  @default_idle_timeout 3_600_000
  @call_timeout 5_000
  @sweep_cap 60_000
  @sweep_batch 1_000

  def start_link(options) do
    {name, options} = Keyword.pop(options, :name, __MODULE__)
    GenServer.start_link(__MODULE__, options, if(name, do: [name: name], else: []))
  end

  def open(store, principal, version, request_id) do
    GenServer.call(store, {:open, principal, version, request_id}, @call_timeout)
  end

  def admit(store, id, principal, version, request_id_or_nil) do
    GenServer.call(store, {:admit, id, principal, version, request_id_or_nil}, @call_timeout)
  end

  def close(store, id, principal, version) do
    GenServer.call(store, {:close, id, principal, version}, @call_timeout)
  end

  def version(store, id, principal) do
    GenServer.call(store, {:version, id, principal}, @call_timeout)
  end

  @impl true
  def format_status(status) do
    Map.new(status, fn
      {:state, _state} -> {:state, :redacted}
      {:message, _message} -> {:message, :redacted}
      key_value -> key_value
    end)
  end

  @impl true
  def init(options) do
    max_sessions = Keyword.get(options, :max_sessions, @default_limit)
    max_request_ids = Keyword.get(options, :max_request_ids, @default_limit)
    idle_timeout = Keyword.get(options, :idle_timeout, @default_idle_timeout)
    now_ms = Keyword.get(options, :now_ms, Keyword.get(options, :clock, nil))

    unless is_integer(max_sessions) and max_sessions > 0 do
      raise ArgumentError, "invalid MCP session limit"
    end

    unless is_integer(max_request_ids) and max_request_ids > 0 do
      raise ArgumentError, "invalid MCP request ID limit"
    end

    unless is_integer(idle_timeout) and idle_timeout > 0 do
      raise ArgumentError, "invalid MCP session idle timeout"
    end

    now_ms =
      cond do
        is_nil(now_ms) -> fn -> System.monotonic_time(:millisecond) end
        is_function(now_ms, 0) -> now_ms
        true -> raise ArgumentError, "invalid MCP session clock"
      end

    state = %{
      sessions: %{},
      expiries: :gb_sets.new(),
      max_sessions: max_sessions,
      max_request_ids: max_request_ids,
      idle_timeout: idle_timeout,
      now_ms: now_ms
    }

    schedule_sweep(idle_timeout)
    {:ok, state}
  end

  @impl true
  def handle_call({:open, principal, version, request_id}, _from, state) do
    now = state.now_ms.()

    {sessions, expiries} =
      if map_size(state.sessions) >= state.max_sessions do
        reclaim_for_open(
          state.sessions,
          state.expiries,
          now,
          state.idle_timeout,
          state.max_sessions
        )
      else
        {state.sessions, state.expiries}
      end

    if map_size(sessions) >= state.max_sessions do
      {:reply, {:error, :session_limit}, %{state | sessions: sessions, expiries: expiries}}
    else
      request_ids = claim_initial_id(request_id, state.max_request_ids)
      id = fresh_id(sessions)

      session = %{
        principal: principal,
        version: version,
        request_ids: request_ids,
        last_seen: now
      }

      expiries = :gb_sets.add_element({now + state.idle_timeout, id}, expiries)

      {:reply, {:ok, id}, %{state | sessions: Map.put(sessions, id, session), expiries: expiries}}
    end
  end

  def handle_call({:admit, id, principal, version, request_id_or_nil}, _from, state) do
    now = state.now_ms.()

    case Map.fetch(state.sessions, id) do
      :error ->
        {:reply, {:error, :not_found}, state}

      {:ok, session} ->
        if expired?(session, now, state.idle_timeout) do
          {:reply, {:error, :not_found}, delete_session(state, id, session)}
        else
          admit_bound(session, id, principal, version, request_id_or_nil, now, state)
        end
    end
  end

  def handle_call({:close, id, principal, version}, _from, state) do
    now = state.now_ms.()

    case Map.fetch(state.sessions, id) do
      :error ->
        {:reply, {:error, :not_found}, state}

      {:ok, session} ->
        if expired?(session, now, state.idle_timeout) do
          {:reply, {:error, :not_found}, delete_session(state, id, session)}
        else
          close_bound(state, id, session, principal, version)
        end
    end
  end

  def handle_call({:version, id, principal}, _from, state) do
    now = state.now_ms.()

    case Map.fetch(state.sessions, id) do
      :error ->
        {:reply, {:error, :not_found}, state}

      {:ok, session} ->
        cond do
          expired?(session, now, state.idle_timeout) ->
            {:reply, {:error, :not_found}, delete_session(state, id, session)}

          session.principal != principal ->
            {:reply, {:error, :not_found}, state}

          true ->
            {:reply, {:ok, session.version}, state}
        end
    end
  end

  @impl true
  def handle_info(:sweep, state) do
    now = state.now_ms.()

    {sessions, expiries} =
      sweep_expired(state.sessions, state.expiries, now, state.idle_timeout, @sweep_batch)

    schedule_sweep(state.idle_timeout)
    {:noreply, %{state | sessions: sessions, expiries: expiries}}
  end

  defp admit_bound(session, id, principal, version, request_id_or_nil, now, state) do
    negotiated = session.version

    cond do
      session.principal != principal ->
        {:reply, {:error, :not_found}, state}

      not is_nil(version) and session.version != version ->
        {:reply, {:error, :wrong_revision, negotiated}, state}

      true ->
        touched = %{session | last_seen: now}
        state = put_touch(state, id, session, touched, now)
        claim_request(state, id, touched, negotiated, request_id_or_nil)
    end
  end

  defp claim_request(state, id, touched, negotiated, nil) do
    {:reply, {:ok, negotiated}, %{state | sessions: Map.put(state.sessions, id, touched)}}
  end

  defp claim_request(state, id, touched, negotiated, request_id)
       when is_binary(request_id) or is_integer(request_id) do
    cond do
      MapSet.member?(touched.request_ids, request_id) ->
        {:reply, {:error, :duplicate_request_id, negotiated},
         %{state | sessions: Map.put(state.sessions, id, touched)}}

      MapSet.size(touched.request_ids) >= state.max_request_ids ->
        {:reply, {:error, :request_id_limit, negotiated},
         %{state | sessions: Map.put(state.sessions, id, touched)}}

      true ->
        claimed = %{touched | request_ids: MapSet.put(touched.request_ids, request_id)}
        {:reply, {:ok, negotiated}, %{state | sessions: Map.put(state.sessions, id, claimed)}}
    end
  end

  defp claim_request(state, id, touched, negotiated, _invalid_request_id) do
    {:reply, {:ok, negotiated}, %{state | sessions: Map.put(state.sessions, id, touched)}}
  end

  defp close_bound(state, id, session, principal, version) do
    cond do
      session.principal != principal ->
        {:reply, {:error, :not_found}, state}

      not is_nil(version) and session.version != version ->
        {:reply, {:error, :wrong_revision, session.version}, state}

      true ->
        {:reply, {:ok, session.version}, delete_session(state, id, session)}
    end
  end

  defp claim_initial_id(nil, _max), do: MapSet.new()
  defp claim_initial_id(request_id, _max), do: MapSet.new([request_id])

  defp expired?(session, now, idle_timeout), do: now - session.last_seen >= idle_timeout

  defp delete_session(state, id, session) do
    expiries = :gb_sets.delete_any({session.last_seen + state.idle_timeout, id}, state.expiries)
    %{state | sessions: Map.delete(state.sessions, id), expiries: expiries}
  end

  defp put_touch(state, id, session, touched, now) do
    expiries =
      :gb_sets.add_element(
        {now + state.idle_timeout, id},
        :gb_sets.delete_any(
          {session.last_seen + state.idle_timeout, id},
          state.expiries
        )
      )

    %{state | expiries: expiries, sessions: Map.put(state.sessions, id, touched)}
  end

  defp reclaim_for_open(sessions, expiries, now, timeout, max) do
    if map_size(sessions) < max or :gb_sets.is_empty(expiries) do
      {sessions, expiries}
    else
      {expires_at, sid} = :gb_sets.smallest(expiries)

      if expires_at > now do
        {sessions, expiries}
      else
        case Map.fetch(sessions, sid) do
          :error ->
            {_smallest, rest} = :gb_sets.take_smallest(expiries)
            reclaim_for_open(sessions, rest, now, timeout, max)

          {:ok, session} ->
            if session.last_seen + timeout != expires_at do
              {_smallest, rest} = :gb_sets.take_smallest(expiries)
              reclaim_for_open(sessions, rest, now, timeout, max)
            else
              {_smallest, rest} = :gb_sets.take_smallest(expiries)
              reclaim_for_open(Map.delete(sessions, sid), rest, now, timeout, max)
            end
        end
      end
    end
  end

  defp sweep_expired(sessions, expiries, _now, _timeout, remaining) when remaining <= 0 do
    {sessions, expiries}
  end

  defp sweep_expired(sessions, expiries, now, timeout, remaining) do
    if :gb_sets.is_empty(expiries) do
      {sessions, expiries}
    else
      {expires_at, sid} = :gb_sets.smallest(expiries)

      if expires_at > now do
        {sessions, expiries}
      else
        case Map.fetch(sessions, sid) do
          :error ->
            {_smallest, rest} = :gb_sets.take_smallest(expiries)
            sweep_expired(sessions, rest, now, timeout, remaining - 1)

          {:ok, session} ->
            if session.last_seen + timeout != expires_at do
              {_smallest, rest} = :gb_sets.take_smallest(expiries)
              sweep_expired(sessions, rest, now, timeout, remaining - 1)
            else
              {_smallest, rest} = :gb_sets.take_smallest(expiries)
              sweep_expired(Map.delete(sessions, sid), rest, now, timeout, remaining - 1)
            end
        end
      end
    end
  end

  defp schedule_sweep(idle_timeout) do
    Process.send_after(self(), :sweep, min(idle_timeout, @sweep_cap))
  end

  defp fresh_id(sessions) do
    id = :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)
    if Map.has_key?(sessions, id), do: fresh_id(sessions), else: id
  end
end
