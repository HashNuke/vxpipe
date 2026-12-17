defmodule Vxpipe.CallEngine.CallVariables.ExternalPatch do
  @moduledoc """
  Validates a complete, authenticated section patch in the room writer.
  Receipts and pending events share the variable commit's linearization point.
  """
  alias Vxpipe.CallEngine.{CallVariables, Id}
  alias Vxpipe.CallEngine.CallVariables.UpdateSnapshot
  alias Vxpipe.CallEngine.DataRequest.{Lifecycle, Notifications}
  alias Vxpipe.CallEngine.Command.PatchVariables

  def apply_patch(
        state,
        %PatchVariables{
          principal: %{tenant_id: tenant, call_id: call, incarnation_id: incarnation} = auth,
          id: id,
          values: values
        } = command
      )
      when tenant == state.tenant_id and call == state.call_id and
             incarnation == state.incarnation_id and is_binary(id) and byte_size(id) in 1..256 do
    with :ok <- PatchVariables.current(command),
         {:ok, principal} <- authorize(state, auth, id),
         {:ok, digest} <- digest(values),
         :ok <- validate_machine_scope(state, principal, values) do
      case Map.fetch(state.requests.receipts, principal.key) do
        {:ok, {^digest, _}} ->
          {:ok, principal.key, state, nil}

        {:ok, _} ->
          {:error, :conflict}

        :error ->
          with :ok <- capacity(principal.source, state.requests.api_receipts < 512),
               :ok <- validate_response_scope(state, principal, values) do
            commit(state, principal, command, digest)
          end
      end
    end
  end

  def apply_patch(_, _), do: {:error, :forbidden}

  # Callback capacity is reserved at admission, bounded by the room's
  # attempt limit. Silent API edits have their own replay budget.
  @doc false
  def capacity(:data_request, _), do: :ok
  def capacity(:api, true), do: :ok
  def capacity(:api, false), do: {:error, :overloaded}

  @doc false
  def notify?(:data_request), do: true
  def notify?(_), do: false

  # Ordinary machine grants can change between calls. A data request is pinned
  # and an authenticated replay must compare the complete digest first.
  defp validate_machine_scope(_, %{source: :data_request}, _), do: :ok

  defp validate_machine_scope(state, principal, values),
    do: validate_scope(state, principal, values)

  defp validate_response_scope(_, %{source: :api}, _), do: :ok

  defp validate_response_scope(state, principal, values),
    do: validate_scope(state, principal, values)

  defp authorize(state, %{source: :data_request, destination: destination}, id) do
    case Map.fetch(state.requests.attempts, id) do
      {:ok, %{binding: %{destination: ^destination}} = request} ->
        with :ok <- Vxpipe.CallEngine.DataRequest.Revocation.callback(state.requests, request) do
          {:ok,
           %{
             key: {:data_request, destination.id, id},
             source: :data_request,
             request: request
           }}
        end

      _ ->
        {:error, :not_found}
    end
  end

  defp authorize(_, %{source: :api, principal_id: principal, outputs: fields}, id)
       when is_binary(principal) and is_map(fields),
       do: {:ok, %{key: {:api, principal, id}, source: :api, request: nil, fields: fields}}

  defp authorize(_, _, _), do: {:error, :forbidden}

  def digest(values) when is_map(values) and map_size(values) > 0 do
    if byte_size(JSON.encode!(values)) <= 16_384 and storable?(values) do
      {:ok, :crypto.hash(:sha256, :erlang.term_to_binary(values, [:deterministic]))}
    else
      {:error, :invalid_patch}
    end
  rescue
    _ -> {:error, :invalid_patch}
  end

  def digest(_), do: {:error, :invalid_patch}

  defp storable?(value) when is_binary(value),
    do: String.valid?(value) and not String.contains?(value, <<0>>)

  defp storable?(value) when is_list(value), do: Enum.all?(value, &storable?/1)

  defp storable?(value) when is_map(value),
    do:
      Enum.all?(value, fn {key, item} -> is_binary(key) and storable?(key) and storable?(item) end)

  defp storable?(value), do: is_number(value) or is_boolean(value) or is_nil(value)

  defp commit(state, principal, %PatchVariables{id: id, values: values} = command, digest) do
    with {:ok, success} <- outcome(principal.request, values),
         {:ok, sections, paths} <- candidate(state, values),
         :ok <- PatchVariables.current(command),
         :ok <-
           current(state, principal.request, values, Map.get(command.principal, :recipients, %{})),
         {:ok, requests} <-
           settle(
             state.requests,
             principal.request,
             success,
             values,
             Map.get(command.principal, :recipient_activation_id)
           ) do
      event_id = Id.generate(:event)
      revision = state.global_revision + 1
      revisions = Map.new(values, fn {name, _} -> {name, Map.fetch!(sections, name).revision} end)

      receipt = %{
        event_id: event_id,
        request_id: if(principal.source == :data_request, do: id),
        success: success,
        global_revision: revision,
        section_revisions: revisions,
        committed_at: DateTime.utc_now(:microsecond)
      }

      notify = notify?(principal.source)

      receipt =
        if notify, do: Map.merge(receipt, %{queued_at: nil, superseded_at: nil}), else: receipt

      event =
        Map.merge(receipt, %{
          source: principal.source,
          recipient_activation_id: Map.get(command.principal, :recipient_activation_id),
          changes: values,
          changed_paths_by_section: paths
        })

      requests = put_in(requests.receipts[principal.key], {digest, receipt})

      requests =
        if notify,
          do: Notifications.enqueue(requests, principal.key, event),
          else: %{requests | api_receipts: requests.api_receipts + 1}

      next = %{state | requests: requests, sections: sections, global_revision: revision}
      {:ok, principal.key, next, snapshot(next, event)}
    else
      :participant_unavailable -> fail_request(state, principal, digest)
      error -> error
    end
  end

  defp fail_request(state, %{key: key, request: request}, digest) do
    receipt = %{
      request_id: request.id,
      failed_at: DateTime.utc_now(:microsecond),
      failure_reason: :participant_unavailable
    }

    state =
      update_in(state.requests.owners[request.participant_id].lifecycle, &Lifecycle.invalidate/1)

    {:ok, key, put_in(state.requests.receipts[key], {digest, receipt}), nil}
  end

  defp outcome(nil, _), do: {:ok, nil}

  defp outcome(request, values) do
    %{section: section, variable: variable} = request.binding.settings.success_field

    with %{^section => patch} <- values, %{^variable => value} when is_boolean(value) <- patch do
      {:ok, value}
    else
      _ -> {:error, :invalid_patch}
    end
  end

  defp current(_, nil, _, _), do: :ok

  defp current(state, request, values, recipients) do
    recipient = {request.participant_key, Map.get(recipients, request.participant_key)}
    keys = Map.keys(values) ++ request.binding.settings.evidence_sections
    life = Map.fetch!(state.requests.owners, request.participant_id).lifecycle

    cond do
      not life.pending or life.id != request.id or request.caller_id != state.requests.caller_id or
          System.monotonic_time(:millisecond) >= life.deadline ->
        {:error, :expired}

      not requester?(request.participant_key, request.participant_id, recipient) ->
        :participant_unavailable

      Enum.all?(keys, fn name ->
        match?(
          %{revision: rev} when rev == :erlang.map_get(name, request.revisions),
          Map.get(state.sections, name)
        )
      end) ->
        :ok

      true ->
        {:error, :conflict}
    end
  end

  @doc false
  def requester?(key, id, recipient), do: {key, id} === recipient

  defp candidate(state, values) do
    Enum.reduce_while(values, {:ok, state.sections, %{}}, fn {name, patch},
                                                             {:ok, sections, paths} ->
      case CallVariables.merge_external(Map.fetch!(sections, name), patch) do
        {:ok, updated, changed} ->
          {:cont, {:ok, Map.put(sections, name, updated), Map.put(paths, name, changed)}}

        _ ->
          {:halt, {:error, :invalid_patch}}
      end
    end)
  end

  defp validate_scope(state, principal, values) do
    Enum.reduce_while(values, :ok, fn {name, patch}, :ok ->
      case Map.fetch(state.sections, name) do
        {:ok, section} when is_map(patch) and map_size(patch) > 0 ->
          if permitted?(state.requests, principal, name, patch, section.schema),
            do: {:cont, :ok},
            else: {:halt, {:error, :forbidden}}

        _ ->
          {:halt, {:error, :invalid_patch}}
      end
    end)
  end

  defp permitted?(ledger, principal, section, patch, schema) do
    properties = Map.get(schema, "properties", %{})

    Enum.all?(Map.keys(patch), fn key ->
      declared? = Map.has_key?(properties, key)

      protected? =
        Enum.any?(ledger.owners, fn {participant, owner} ->
          owner.binding.settings.success_field == %{section: section, variable: key} and
            not match?(%{participant_id: ^participant}, principal.request)
        end)

      case principal do
        %{source: :data_request, request: request} ->
          callback_field?(Map.has_key?(request.revisions, section), declared?, protected?)

        %{source: :api, fields: grants} ->
          declared? and not protected? and key in Map.get(grants, section, [])
      end
    end)
  end

  @doc false
  def callback_field?(true, true, false), do: true
  def callback_field?(_, _, _), do: false

  defp settle(ledger, nil, _, _, _), do: {:ok, ledger}

  defp settle(ledger, request, success, values, activation) do
    owner = ledger.owners[request.participant_id]

    with {:ok, next} <-
           Lifecycle.settle(
             owner.lifecycle,
             request.id,
             success,
             System.monotonic_time(:millisecond)
           ) do
      subject =
        if success,
          do:
            Vxpipe.CallEngine.DataRequest.Access.subject(
              values,
              owner.binding.settings.success_field
            ),
          else: %{}

      {:ok,
       put_in(ledger.owners[request.participant_id], %{
         owner
         | lifecycle: next,
           subject: subject,
           activation_id: activation || request.activation_id
       })}
    end
  end

  def snapshot(state, event) do
    %UpdateSnapshot{
      id: Id.generate(:variable_snapshot),
      command_id: Id.generate(:command),
      tenant_id: state.tenant_id,
      call_id: state.call_id,
      room_id: state.room_id,
      incarnation_id: state.incarnation_id,
      participant_id: nil,
      activation_id: nil,
      source_participant_id: nil,
      correlation_id: event.event_id,
      source: event.source,
      event_id: event.event_id,
      request_id: if(event.source == :data_request, do: event.request_id),
      success: event.success,
      changed_paths_by_section: event.changed_paths_by_section,
      section: nil,
      section_revision: nil,
      global_revision: state.global_revision,
      sections: CallVariables.snapshot_sections(state.sections),
      source_policy: state.source_policy,
      occurred_at: event.committed_at
    }
  end
end
