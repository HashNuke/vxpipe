defmodule Vxpipe.Console.CallInspectionPresenter do
  @moduledoc "Converts database call-inspection records into the versioned JSON response."

  alias Vxpipe.CallEngine.Flow.CapabilitySelection
  alias Vxpipe.CallEngine.Archive.MessagePayload
  alias Vxpipe.CallEngine.ResolvedCallPlan
  alias Vxpipe.CallEngine.ResolvedCallPlan.Participant

  alias Vxpipe.CallEngine.Usage.EffectiveAmount

  alias Vxpipe.Calls.{
    ArchiveStatus,
    CallFact,
    CallHistory,
    CallSummary,
    CallTimeline,
    CallTimelineEntry,
    HistoryCursor,
    PreparedCall,
    UsageReport,
    VariableActivity,
    VariableSnapshot
  }

  alias Vxpipe.Console.{CallInspectionGuardrails, CallInspectionResult}

  @tool_kinds [
    :tool_call_started,
    :tool_call_completed,
    :tool_call_failed,
    :tool_call_cancelled
  ]
  @scalar_units [:tokens, :characters, :milliseconds, :requests]

  @spec present(CallInspectionResult.t()) :: map()
  def present(%CallInspectionResult{} = result) do
    plan = result.prepared_call.plan
    status = recording(result)
    finals = Vxpipe.Console.CompletedSpeech.index(result.history.facts)
    offsets = Vxpipe.Console.RecordingOffsets.for_call(result, status, finals)
    variables = VariableActivity.project(result.history.variable_snapshots, plan.call_variables)
    targets = CallTimeline.targets(result.history.facts, variables.updates)
    participants = participants(result.prepared_call, result.history)
    sequences = usage_observation_sequences(result.history)
    {metrics, metrics_availability} = metrics(result.usage, sequences)

    %{
      "schema_version" => 1,
      "call" => call(result.call, result.prepared_call, recording_details(result, status)),
      "incarnation" => incarnation(result.prepared_call),
      "participants" => participants,
      "timeline" =>
        timeline(
          result.history,
          participants,
          plan,
          targets,
          variables.updates,
          {offsets, finals}
        ),
      "variables" => variables(variables.history, plan.call_variables, targets),
      "guardrails" => CallInspectionGuardrails.entities(result.history, result.usage, sequences),
      "metrics" => metrics ++ rewrite_metrics(result.history),
      "metrics_availability" => metrics_availability,
      "completeness" => completeness(result.history.archive_status)
    }
    |> put_quality(result.audio_quality)
    |> Vxpipe.Console.InspectionActivity.project(result)
  end

  @quality_fields ~w(participant_id leg_id stream_epoch direction observation transport codec
    partial stale final expected missing jitter_ms peak_jitter_ms underruns missing_audio_ms buffer)a

  defp put_quality(response, :unavailable),
    do: Map.put(response, "audio_quality_unavailable", true)

  defp put_quality(response, []), do: response

  defp put_quality(response, streams) do
    rows =
      Enum.map(streams, fn stream ->
        stream
        |> Map.take(@quality_fields)
        |> Map.new(fn {key, value} -> {Atom.to_string(key), value} end)
        |> Map.put("duration_ms", stream.end_ms - stream.start_ms)
      end)

    Map.put(response, "audio_quality", rows)
  end

  defp recording_details(result, "recorded") do
    case Vxpipe.Calls.CallRecordingStatus.coverage(result.history.facts, result.artifacts || []) do
      nil -> "recorded"
      coverage -> %{"status" => "recorded", "coverage" => coverage}
    end
  end

  defp recording_details(_, status), do: status

  defp recording(%CallInspectionResult{} = result) do
    artifacts = Map.get(result, :artifacts, []) || []
    facts = result.history.facts

    Vxpipe.Calls.CallRecordingStatus.status(facts, artifacts,
      fallback_requested:
        Vxpipe.Calls.CallRecordingStatus.plan_recording(result.prepared_call.plan),
      fallback_configured: Vxpipe.Calls.CallRecordingStatus.configured_available?()
    )
  end

  defp call(%CallSummary{} = call, prepared_call, recording) do
    direction = recording_direction(prepared_call)

    value = %{
      "id" => call.id,
      "revision" => lifecycle_revision(call.state),
      "state" => Atom.to_string(call.state),
      "created_at" => instant(call.created_at),
      "started_at" => optional_instant(call.started_at),
      "ended_at" => optional_instant(call.ended_at),
      "terminal_reason" => optional_atom(call.terminal_reason),
      "duration_ms" => duration_ms(call),
      "recording" => recording
    }

    if direction == :outgoing do
      Map.merge(value, %{
        "outgoing_outcome" => optional_atom(call.outgoing_outcome),
        "dial_submitted_at" => optional_instant(call.dial_submitted_at),
        "answered_at" => optional_instant(call.answered_at),
        "dial_ended_at" => optional_instant(call.dial_ended_at)
      })
    else
      value
    end
  end

  defp recording_direction(%PreparedCall{plan: %{direction: :outgoing}}), do: :outgoing
  defp recording_direction(_prepared), do: :incoming

  defp lifecycle_revision(:prepared), do: 1
  defp lifecycle_revision(:admitting), do: 2
  defp lifecycle_revision(:running), do: 3
  defp lifecycle_revision(state) when state in [:ended, :failed], do: 4

  defp duration_ms(%CallSummary{started_at: %DateTime{} = started, ended_at: %DateTime{} = ended}) do
    max(DateTime.diff(ended, started, :millisecond), 0)
  end

  defp duration_ms(_call), do: nil

  defp incarnation(%PreparedCall{room_id: room_id, incarnation_id: incarnation_id})
       when is_binary(room_id) and is_binary(incarnation_id) do
    %{"room_id" => room_id, "incarnation_id" => incarnation_id}
  end

  defp incarnation(%PreparedCall{}), do: nil

  defp participants(%PreparedCall{plan: %ResolvedCallPlan{} = plan} = call, history) do
    ResolvedCallPlan.room_participants(plan)
    |> Enum.sort_by(fn {flow_key, _participant} ->
      participant_order(flow_key, plan)
    end)
    |> Enum.map(fn {flow_key, participant} ->
      participant_entity(
        flow_key,
        participant,
        call,
        history
      )
    end)
  end

  defp participant_order(id, plan) do
    cond do
      id == plan.entry_caller -> {0, id}
      id == plan.entry_receiver -> {1, id}
      true -> {2, id}
    end
  end

  defp participant_entity(
         flow_key,
         %Participant{} = participant,
         call,
         history
       ) do
    id = participant.participant_id
    plan = call.plan

    %{
      "id" => id,
      "revision" => participant_revision(id, history),
      "value" => %{
        "id" => id,
        "name" => participant_name(flow_key, plan),
        "role" => participant_role(flow_key, participant, plan),
        "state" => participant_state(id, history),
        "description" => participant.description,
        "connection" => connection(participant, call),
        "capabilities" => capabilities(participant),
        "system_prompt" => participant.prompt,
        "transfer_policies" =>
          Enum.map(participant.transfers, &%{"name" => &1, "description" => ""}),
        "tools" => tools(participant)
      }
    }
  end

  defp participant_name(flow_key, %{entry_caller: flow_key}), do: "Caller"

  defp participant_name(flow_key, plan) do
    Map.get(Map.fetch!(plan.participants, flow_key), :name) || humanize(flow_key)
  end

  defp participant_role(flow_key, _participant, plan)
       when flow_key == plan.entry_caller,
       do: "caller"

  defp participant_role(_id, %Participant{kind: :agent}, _flow), do: "agent"
  defp participant_role(_id, %Participant{kind: :human}, _flow), do: "human"

  defp participant_state(id, %CallHistory{facts: facts}) do
    facts
    |> Enum.filter(
      &(&1.participant_id == id and &1.kind in [:participant_joined, :participant_left])
    )
    |> Enum.max_by(& &1.sequence, fn -> nil end)
    |> case do
      %CallFact{kind: :participant_joined} -> "listening"
      %CallFact{kind: :participant_left} -> "left"
      nil -> "inactive"
    end
  end

  defp participant_revision(id, %CallHistory{facts: facts}) do
    facts
    |> Enum.filter(
      &(&1.participant_id == id and &1.kind in [:participant_joined, :participant_left])
    )
    |> Enum.map(& &1.sequence)
    |> Enum.max(fn -> 0 end)
  end

  defp connection(%Participant{connection: %{service: :web}}, _call),
    do: %{"kind" => "webrtc"}

  defp connection(%Participant{flow_key: key, connection: %{mode: :receive}}, call)
       when key == call.entry_caller,
       do: incoming_connection(call)

  defp connection(%Participant{connection: %{mode: :receive}}, _call), do: nil

  defp connection(%Participant{connection: %{number: number}}, _call),
    do: phone_connection(number)

  defp connection(_participant, _call), do: nil

  defp phone_connection(number) when is_binary(number),
    do: %{"kind" => "phone", "phone_number" => number}

  defp phone_connection(_number), do: nil

  defp incoming_connection(call) do
    identity =
      %{"sip_uri" => call.caller_sip_uri, "caller_id_name" => call.caller_id_name}
      |> Map.reject(fn {_key, value} -> is_nil(value) end)

    cond do
      is_binary(call.caller_id_number) ->
        Map.merge(identity, %{"kind" => "phone", "phone_number" => call.caller_id_number})

      is_binary(call.caller_sip_uri) ->
        Map.put(identity, "kind", "sip")

      true ->
        nil
    end
  end

  defp capabilities(participant) do
    [
      participant.capabilities.speech_to_text,
      participant.capabilities.model_inference,
      participant.capabilities.text_to_speech,
      participant.capabilities.speech_to_speech
    ]
    |> Enum.map(&capability/1)
    |> Enum.reject(&is_nil/1)
  end

  defp capability(nil), do: nil

  defp capability(%CapabilitySelection{} = selection) do
    options = Map.get(selection, :options, %{})

    %{
      "name" => capability_name(selection.kind),
      "provider" => selection.provider,
      "model" =>
        Map.get(selection, :model) || Map.get(options, :model) || Map.get(options, "model")
    }
  end

  defp tools(%Participant{tools: tools}) do
    tools
    |> Map.keys()
    |> Enum.sort()
    |> Enum.map(&%{"name" => &1, "description" => ""})
  end

  defp timeline(%CallHistory{} = history, participants, plan, targets, updates, {offsets, finals}) do
    participant_names =
      Map.new(participants, fn entity -> {entity["id"], entity["value"]["name"]} end)

    participant_names =
      case Map.fetch(plan.participants, "__entry__") do
        {:ok, entry} -> Map.put(participant_names, entry.participant_id, "Entry")
        :error -> participant_names
      end

    ordinary =
      history.timeline
      |> Enum.reject(
        &(&1.kind in @tool_kinds or &1.kind == :variable_snapshot or
            CallHistory.decisions_fact?(&1.kind))
      )
      |> Enum.map(
        &timeline_entity(&1, %{
          names: participant_names,
          plan: plan,
          targets: targets,
          finals: finals,
          offsets: offsets
        })
      )

    (ordinary ++ tool_entities(history.timeline) ++ Enum.map(updates, &update_entity/1))
    |> Enum.sort_by(fn entity ->
      HistoryCursor.timeline_key(
        entity["occurred_at"],
        entity["source_sequence"],
        entity["revision"],
        entity["id"]
      )
    end)
    |> Enum.map(&encode_timeline_time/1)
  end

  defp update_entity(snapshot) do
    %{
      "id" => snapshot.id,
      "kind" => "activity",
      "revision" => snapshot.global_revision,
      "occurred_at" => snapshot.occurred_at,
      "value" => %{
        "id" => snapshot.id,
        "occurred_at" => instant(snapshot.occurred_at),
        "kind" => "call",
        "event_kind" => "call_variables_updated",
        "text" => update_label(snapshot.action),
        "variable_update" => snapshot.payload
      }
    }
  end

  @doc false
  def update_label(:cleared), do: "Data request decision cleared"
  def update_label(:response), do: "Data request response"
  def update_label(:api), do: "API update"

  defp timeline_entity(
         %CallTimelineEntry{kind: :participant_transcription_final, id: id} = entry,
         %{finals: finals} = context
       )
       when is_map_key(finals, id), do: project_message(entry, context)

  defp timeline_entity(%CallTimelineEntry{kind: kind} = entry, context)
       when kind in [:accepted_input, :agent_output_generated],
       do: project_message(entry, context)

  defp timeline_entity(%CallTimelineEntry{} = entry, names), do: activity_entity(entry, names)

  defp project_message(entry, context) do
    case MessagePayload.project(entry.kind, entry.payload, entry.participant_id) do
      %{text: text} = content -> message_entity(entry, text, content, context.offsets)
      nil -> activity_entity(entry, context)
    end
  end

  defp message_entity(entry, text, content, offsets) do
    content =
      case Map.fetch(offsets, entry.id) do
        {:ok, offset} -> Map.put(content, :recording_offset_ms, offset)
        :error -> content
      end

    metadata =
      content |> Map.drop([:text]) |> Map.new(fn {key, value} -> {Atom.to_string(key), value} end)

    metadata =
      if is_binary(entry.correlation_id),
        do: Map.put(metadata, "turn_id", entry.correlation_id),
        else: metadata

    %{
      "id" => entry.id,
      "revision" => revision(entry),
      "source_sequence" => entry.source_sequence,
      "kind" => "message",
      "occurred_at" => entry.occurred_at,
      "value" =>
        Map.merge(metadata, %{
          "id" => entry.id,
          "participant_id" => entry.participant_id,
          "text" => text,
          "occurred_at" => instant(entry.occurred_at),
          "state" => "final"
        })
    }
  end

  defp activity_entity(entry, context) do
    %{
      "id" => entry.id,
      "revision" => revision(entry),
      "source_sequence" => entry.source_sequence,
      "kind" => "activity",
      "occurred_at" => entry.occurred_at,
      "value" =>
        Map.merge(
          %{
            "id" => entry.id,
            "occurred_at" => instant(entry.occurred_at),
            "text" => activity_text(entry, context.names),
            "event_kind" => Atom.to_string(entry.kind),
            "kind" => activity_kind(entry.kind)
          },
          Vxpipe.Console.CallInspectionKeypad.fields(entry, context)
        )
    }
  end

  defp tool_entities(entries) do
    entries
    |> Enum.filter(&(&1.kind in @tool_kinds and is_binary(&1.tool_call_id)))
    |> Enum.sort_by(& &1.source_sequence)
    |> Enum.reduce(%{}, fn entry, tools ->
      Map.update(tools, CallTimeline.tool_key(entry), new_tool(entry), &update_tool(&1, entry))
    end)
    |> Map.values()
    |> Enum.map(&tool_entity/1)
  end

  defp new_tool(entry) do
    %{
      id: CallTimeline.tool_entity_id(CallTimeline.tool_key(entry)),
      tool_call_id: entry.tool_call_id,
      participant_id: entry.participant_id,
      activation_id: entry.activation_id,
      command_id: entry.command_id,
      revision: revision(entry),
      source_sequence: entry.source_sequence,
      occurred_at: entry.occurred_at,
      name: Map.get(entry.payload, "name", "Tool call"),
      status: tool_status(entry.kind),
      request: optional_payload(entry.payload, "arguments"),
      response: tool_response(entry),
      response_status: response_status(entry.payload)
    }
  end

  defp update_tool(tool, entry) do
    tool
    |> Map.put(:revision, max(tool.revision, revision(entry)))
    |> Map.put(:source_sequence, max(tool.source_sequence, entry.source_sequence))
    |> Map.put(:status, tool_status(entry.kind))
    |> put_present(:request, optional_payload(entry.payload, "arguments"))
    |> put_present(:response, tool_response(entry))
    |> put_present(:response_status, response_status(entry.payload))
  end

  defp tool_entity(tool) do
    value = %{
      "id" => tool.id,
      "tool_call_id" => tool.tool_call_id,
      "participant_id" => tool.participant_id,
      "activation_id" => tool.activation_id,
      "command_id" => tool.command_id,
      "occurred_at" => instant(tool.occurred_at),
      "name" => tool.name,
      "status" => tool.status
    }

    value =
      value
      |> put_present("request", tool.request)
      |> put_present("response", tool.response)
      |> put_present("response_status", tool.response_status)

    %{
      "id" => tool.id,
      "revision" => tool.revision,
      "source_sequence" => tool.source_sequence,
      "kind" => "tool-call",
      "occurred_at" => tool.occurred_at,
      "value" => value
    }
  end

  defp encode_timeline_time(entity), do: Map.delete(entity, "occurred_at")

  defp tool_status(:tool_call_started), do: "pending"
  defp tool_status(:tool_call_completed), do: "completed"
  defp tool_status(kind) when kind in [:tool_call_failed, :tool_call_cancelled], do: "failed"

  defp tool_response(%CallTimelineEntry{kind: :tool_call_completed, payload: payload}),
    do: optional_payload(payload, "result")

  defp tool_response(%CallTimelineEntry{kind: :tool_call_failed, payload: payload}),
    do: optional_payload(payload, "reason")

  defp tool_response(_entry), do: :missing

  defp response_status(payload) do
    case Map.get(payload, "response_status", Map.get(payload, "status_code")) do
      status when is_integer(status) and status in 100..599 -> status
      _unknown -> :missing
    end
  end

  defp optional_payload(payload, key) do
    case Map.fetch(payload, key) do
      {:ok, value} -> {:present, value}
      :error -> :missing
    end
  end

  defp put_present(map, _key, :missing), do: map
  defp put_present(map, key, {:present, value}), do: Map.put(map, key, value)
  defp put_present(map, key, value), do: Map.put(map, key, value)

  defp activity_text(%CallTimelineEntry{kind: :participant_joined} = entry, names),
    do: "#{participant_label(entry.participant_id, names)} joined"

  defp activity_text(%CallTimelineEntry{kind: :participant_left} = entry, names),
    do: "#{participant_label(entry.participant_id, names)} left"

  defp activity_text(%CallTimelineEntry{kind: kind}, _names), do: humanize(kind)

  defp participant_label(nil, _names), do: "Participant"
  defp participant_label(id, names), do: Map.get(names, id, humanize(id))

  defp activity_kind(kind) when kind in [:participant_joined, :participant_left],
    do: "participant"

  defp activity_kind(kind)
       when kind in [
              :participant_transfer_started,
              :participant_transfer_completed,
              :participant_transfer_failed
            ],
       do: "transfer"

  defp activity_kind(_kind), do: "call"

  defp variables(
         %{latest: %VariableSnapshot{} = snapshot} = history,
         definitions,
         targets
       ) do
    properties = Vxpipe.Calls.VariableProperties.project(definitions, history, targets)

    %{
      "state" => "available",
      "value" =>
        %{
          "source" => snapshot.source && Atom.to_string(snapshot.source),
          "event_id" => snapshot.event_id,
          "revision" => snapshot.global_revision,
          "sections" =>
            Map.new(snapshot.sections, fn {name, section} ->
              document = %{"revision" => section.revision, "value" => section.value}

              case Map.fetch(properties, name) do
                {:ok, paths} -> {name, Map.put(document, "properties", paths)}
                :error -> {name, document}
              end
            end)
        }
        |> Map.reject(fn {_key, value} -> is_nil(value) end)
    }
  end

  defp variables(%{latest: nil}, _definitions, _targets), do: unavailable("not-captured")

  defp metrics({:available, %UsageReport{amounts: amounts}}, observation_sequences) do
    metrics =
      amounts
      |> Enum.filter(&(&1.unit in @scalar_units and is_integer(&1.quantity)))
      |> Enum.map(&metric(&1, observation_sequences))
      |> Enum.sort_by(& &1["id"])

    {metrics, %{"state" => "available"}}
  end

  defp metrics({:unavailable, _reason}, _history), do: {[], unavailable("not-loaded")}

  defp metric(%EffectiveAmount{} = amount, observation_sequences) do
    %{
      "id" => metric_id(amount),
      "revision" => metric_revision(amount, observation_sequences),
      "value" =>
        %{
          "label" => humanize(amount.component),
          "value" => amount.quantity,
          "unit" => unit(amount.unit),
          "source" => "#{amount.provider.name} · #{humanize(amount.provenance)}",
          "description" => humanize(amount.component),
          "scope" => metric_scope(amount)
        }
        |> Map.merge(metric_links(amount))
    }
  end

  defp metric_links(%EffectiveAmount{capability: :decisions} = amount),
    do: %{
      "attempt_id" => amount.attempt_id,
      "tool_call_id" => amount.attribution.tool_call_id,
      "turn_id" => amount.attribution.turn_id,
      "activation_id" => amount.attribution.activation_id
    }

  defp metric_links(_), do: %{}

  defp rewrite_metrics(history) do
    history
    |> CallInspectionGuardrails.rewrite_receipts()
    |> Enum.group_by(&elem(&1, 0))
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.map(fn {participant, receipts} ->
      %{
        "id" => "guardrail-rewrites:" <> participant,
        "revision" => receipts |> Enum.map(&elem(&1, 2)) |> Enum.max(),
        "value" => %{
          "label" => "Rewrites",
          "unit" => "rewrites",
          "value" => receipts |> Enum.uniq_by(&elem(&1, 1)) |> length(),
          "scope" => %{
            "kind" => "participant-capability",
            "capability" => "LLM",
            "participant_id" => participant
          },
          "source" => "Guardrail feedback dispatch",
          "description" => "Rejected generated candidates dispatched for a model rewrite."
        }
      }
    end)
  end

  defp metric_id(%EffectiveAmount{} = amount) do
    identity = {
      amount.attempt_id,
      amount.capability,
      amount.provider,
      amount.attribution,
      amount.component,
      amount.unit,
      amount.provenance,
      amount.included_in
    }

    digest = :crypto.hash(:sha256, :erlang.term_to_binary(identity, [:deterministic]))
    "metric:" <> Base.url_encode64(digest, padding: false)
  end

  defp usage_observation_sequences(%CallHistory{facts: facts}) do
    facts
    |> Enum.filter(&(&1.kind == :usage_observed))
    |> Map.new(&{&1.id, &1.sequence})
  end

  defp metric_revision(%EffectiveAmount{observation_ids: observation_ids}, sequences) do
    observation_ids
    |> Enum.map(&Map.get(sequences, &1, 0))
    |> Enum.max(fn -> 0 end)
  end

  defp metric_scope(%EffectiveAmount{attribution: %{participant_id: participant_id}} = amount)
       when is_binary(participant_id) do
    %{
      "kind" => "participant-capability",
      "participant_id" => participant_id,
      "capability" => capability_name(amount.capability)
    }
  end

  defp metric_scope(%EffectiveAmount{} = amount) do
    %{"kind" => "room-capability", "capability" => capability_name(amount.capability)}
  end

  defp capability_name(:decisions), do: "Decisions"
  defp capability_name(:model_inference), do: "LLM"
  defp capability_name(:speech_to_text), do: "STT"
  defp capability_name(:text_to_speech), do: "TTS"
  defp capability_name(:speech_to_speech), do: "STS"
  defp capability_name(:tool), do: "Tool"
  defp capability_name(:telephony), do: "Telephony"

  defp unit(unit) when unit in @scalar_units, do: Atom.to_string(unit)

  defp completeness(%ArchiveStatus{} = status) do
    %{
      "state" => Atom.to_string(status.state),
      "missing_sequence_count" => status.missing_sequence_count,
      "dropped_live_records" => 0
    }
  end

  defp revision(%CallTimelineEntry{source_sequence: sequence}) when is_integer(sequence),
    do: sequence

  defp revision(_entry), do: 1

  defp unavailable(reason), do: %{"state" => "unavailable", "reason" => reason}

  defp optional_instant(nil), do: nil
  defp optional_instant(%DateTime{} = datetime), do: instant(datetime)
  defp optional_atom(nil), do: nil
  defp optional_atom(value) when is_atom(value), do: Atom.to_string(value)

  defp instant(%DateTime{} = datetime) do
    utc = DateTime.shift_zone!(datetime, "Etc/UTC")
    milliseconds = utc.microsecond |> elem(0) |> div(1_000) |> Integer.to_string()

    Calendar.strftime(utc, "%Y-%m-%dT%H:%M:%S") <>
      "." <> String.pad_leading(milliseconds, 3, "0") <> "Z"
  end

  defp humanize(value) when is_atom(value), do: value |> Atom.to_string() |> humanize()

  defp humanize(value) when is_binary(value) do
    value
    |> String.replace(~r/[_-]+/, " ")
    |> String.downcase()
    |> String.capitalize()
  end
end
