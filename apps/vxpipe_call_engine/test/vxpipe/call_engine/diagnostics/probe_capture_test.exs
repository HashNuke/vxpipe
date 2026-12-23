defmodule Vxpipe.CallEngine.Diagnostics.ProbeCaptureTest do
  use ExUnit.Case, async: true
  alias Vxpipe.CallEngine.CallVariablesFixture
  alias Vxpipe.CallEngine.Diagnostics.ProbeCapture
  alias Vxpipe.CallEngine.Media.AudioFrame
  alias Vxpipe.CallEngine.MediaPolicy.Authority

  setup tags do
    base = CallVariablesFixture.resolved_plan()
    caller = Map.fetch!(base.participants, base.entry_caller)
    agent = Map.fetch!(base.participants, base.entry_receiver)

    staff = %{
      caller
      | participant_id: "staff",
        while_present: %{caller.while_present | record_audio: false}
    }

    plan = %{
      base
      | diagnostic: true,
        media_policy: %{base.media_policy | record_audio: true},
        transport: if(tags[:sip], do: :telephony, else: :web),
        participants:
          Map.merge(base.participants, %{
            "staff" => staff,
            "second" => %{agent | participant_id: "second-agent"}
          })
    }

    incarnation = "inc-#{System.unique_integer([:positive])}"

    authority =
      [plan: plan, incarnation_id: incarnation]
      |> Authority.child_spec()
      |> Map.put(:significant, false)
      |> start_supervised!()

    opts = %{
      tenant_key: plan.tenant_id,
      call_id: plan.call_id,
      room_id: plan.room_id,
      incarnation_id: incarnation,
      participant_id: caller.participant_id,
      agent_id: agent.participant_id,
      owner: self(),
      recording: true,
      ttl_ms: 60_000
    }

    {:ok, _} = Authority.admit(authority, opts.agent_id)
    {:ok, _} = Authority.admit(authority, opts.participant_id)

    frame = %AudioFrame{
      tenant_id: opts.tenant_key,
      room_id: opts.room_id,
      participant_id: opts.participant_id,
      incarnation_id: incarnation,
      connection_id: "web-1",
      track_id: "track-1",
      codec: :linear16,
      sample_rate: 16_000,
      channels: 1,
      source_epoch: make_ref(),
      sequence_number: 1,
      timestamp: 320,
      received_at: System.monotonic_time(:millisecond),
      payload: :binary.copy(<<42, 0>>, 320)
    }

    %{
      opts: opts,
      frame: frame,
      authority: authority,
      entry: Map.fetch!(plan.participants, "__entry__").participant_id
    }
  end

  test "an automatic phone diagnostic requires the exact staff IDs without agent privileges" do
    alias Vxpipe.CallEngine.Diagnostics.ProbePolicy
    base = CallVariablesFixture.resolved_plan()
    caller = base.participants[base.entry_caller]

    phone = %{
      caller
      | participant_id: "staff",
        flow_key: "desk",
        connection: %{
          caller.connection
          | mode: :dial,
            admission: :transfer,
            service: "asterisk_ba8bf3c6-824b-42ca-86c7-b89d6be83624",
            sip_credential_id: "ba8bf3c6-824b-42ca-86c7-b89d6be83624",
            connection_type: "sip",
            number: "1002"
        }
    }

    caller = %{
      caller
      | connection: %{phone.connection | mode: :receive, admission: :start_call, number: nil}
    }

    plan = %{
      base
      | diagnostic: true,
        transport: :telephony,
        entry_receiver: "desk",
        phone_handler: %Vxpipe.CallEngine.Flow.PhoneHandler{},
        data_requests: %{},
        participants: %{
          base.entry_caller => caller,
          "desk" => phone,
          "__entry__" => %{base.participants["__entry__"] | transfers: ["desk"]}
        }
    }

    refute ProbePolicy.prepare(put_in(plan.participants["hidden"], %{}))
    policy = ProbePolicy.prepare(plan)
    assert %{scope: %{agent_id: nil, staff_ids: ["staff"]}} = policy

    for invalid <- [
          put_in(plan.participants["desk"].participant_id, caller.participant_id),
          put_in(plan.participants["desk"].flow_key, "other"),
          put_in(plan.participants["desk"].tools, %{"extra" => %{}}),
          put_in(plan.participants["desk"].keypad_actions, [%{}]),
          put_in(plan.participants["another"], base.participants[base.entry_receiver])
        ] do
      assert is_nil(ProbePolicy.prepare(invalid))
    end

    snapshot = %{
      present_participant_ids: MapSet.new([caller.participant_id, "staff"]),
      effective: %Vxpipe.CallEngine.MediaPolicy.Effective{
        audio_routes: :unrestricted,
        transcript_routes: :unrestricted,
        record_audio: false,
        save_transcripts: false
      },
      revision: 1
    }

    grant =
      Map.merge(policy.scope, %{
        agent_ids: [],
        recording: false,
        incarnation_id: "inc",
        connection_id: "sip"
      })

    assert {:ok, watcher} = ProbePolicy.watch(policy, self(), grant, snapshot)
    assert ProbePolicy.interval(watcher.gate) > 0
    assert :error = ProbePolicy.watch(policy, self(), %{grant | staff_ids: ["other"]}, snapshot)
    assert :error = ProbePolicy.watch(policy, self(), %{grant | agent_ids: ["staff"]}, snapshot)
  end

  test "audio needs the exact grant, caller, connection, epoch and renewed read permission", c do
    assert :ignored = ProbeCapture.offer(:stt_accepted, c.frame)

    for wrong <- [:tenant_key, :room_id, :call_id, :participant_id, :agent_id] do
      assert {:error, :capture_unavailable} = ProbeCapture.open(Map.put(c.opts, wrong, "other"))
    end

    {:ok, handle} = ProbeCapture.open(c.opts)
    assert :ok = bind(c.frame)
    refute inspect(handle) =~ c.opts.tenant_key

    for changes <- [
          %{connection_id: "other"},
          %{participant_id: "staff"},
          %{source_epoch: make_ref()},
          %{tenant_id: "other"}
        ] do
      refute :ok == ProbeCapture.offer(:stt_accepted, struct!(c.frame, changes))
    end

    assert :ok = ProbeCapture.offer(:stt_accepted, c.frame)
    assert {:ok, summary} = ProbeCapture.evidence(handle)
    assert %{frames: 1, windows: [], coverage: "withheld"} = stage(summary, "stt_accepted")
    assert {:ok, evidence} = ProbeCapture.evidence(handle, recording: true)

    assert %{windows: [%{rate: 16000, samples: 320, codec: "s16le", data_b64: samples}]} =
             stage(evidence, "stt_accepted")

    assert Base.decode64!(samples) == c.frame.payload
    assert :ok = ProbeCapture.finish(handle)
    refute :ok == ProbeCapture.offer(:stt_accepted, c.frame)
    assert {:ok, %{status: "finished"}} = ProbeCapture.evidence(handle, recording: true)
    assert :ok = ProbeCapture.close(handle)
    assert {:error, :capture_unavailable} = ProbeCapture.evidence(handle, recording: true)
  end

  test "recording opt-out permits only counters even after a raw request", c do
    {:ok, handle} = ProbeCapture.open(%{c.opts | recording: false})
    assert :ok = bind(c.frame)
    assert :ok = ProbeCapture.offer(:native_accepted, c.frame)
    assert {:ok, report} = ProbeCapture.evidence(handle, recording: true)
    assert %{frames: 1, windows: [], coverage: "withheld"} = stage(report, "native_accepted")
    refute :erlang.term_to_binary(:sys.get_state(handle.pid)) =~ c.frame.payload
    assert :ok = ProbeCapture.close(handle)
  end

  test "a stalled observer drops excess frames and revocation immediately fences reads", c do
    {:ok, handle} = ProbeCapture.open(c.opts)
    assert :ok = bind(c.frame)
    monitor = Process.monitor(handle.pid)
    :ok = :sys.suspend(handle.pid)
    for _ <- 1..1_000, do: ProbeCapture.offer(:stt_accepted, c.frame)
    assert {:message_queue_len, len} = Process.info(handle.pid, :message_queue_len)
    assert len <= 64
    :ok = :sys.resume(handle.pid)

    assert {:ok, %{observer_dropped: lost} = report} =
             ProbeCapture.evidence(handle, recording: true)

    assert lost > 0
    assert stage(report, "stt_accepted").coverage == "partial"
    assert stage(report, "stt_accepted").observer_dropped == lost
    assert :ok = ProbeCapture.offer(:stt_accepted, c.frame)
    {:ok, more} = ProbeCapture.evidence(handle, recording: true)
    assert List.last(stage(more, "stt_accepted").windows).segment == lost
    assert {:ok, _} = Authority.admit(c.authority, "staff")
    assert {:error, :capture_unavailable} = ProbeCapture.evidence(handle, recording: true)
    assert_receive {:DOWN, ^monitor, :process, _, _}
  end

  test "only the latest ten seconds are retained, and owner death purges immediately", c do
    owner = start_supervised!({Agent, fn -> :alive end}, restart: :temporary)
    {:ok, handle} = ProbeCapture.open(%{c.opts | owner: owner})
    assert :ok = bind(c.frame)

    for n <- 1..11 do
      frame = %{c.frame | sequence_number: n, payload: :binary.copy(<<n, 0>>, 16_000)}
      assert :ok = ProbeCapture.offer(:native_accepted, frame)
      _ = :sys.get_state(handle.pid)
    end

    {:ok, report} = ProbeCapture.evidence(handle, recording: true)

    assert Enum.map(stage(report, "native_accepted").windows, & &1.sequence) ==
             Enum.to_list(2..11)

    monitor = Process.monitor(handle.pid)
    Agent.stop(owner)
    assert_receive {:DOWN, ^monitor, :process, _, _}
  end

  test "an opening participant and a single pinned active agent each have distinct intervals",
       c do
    {:ok, _} = Authority.leave(c.authority, c.opts.agent_id)
    {:ok, _} = Authority.admit(c.authority, c.entry)

    assert {:error, :capture_unavailable} =
             ProbeCapture.open(Map.put(c.opts, :agent_ids, [c.opts.agent_id, "staff"]))

    {:ok, handle} =
      ProbeCapture.open(Map.put(c.opts, :agent_ids, [c.opts.agent_id, "second-agent"]))

    assert :ok = bind(c.frame)
    assert :ok = ProbeCapture.offer(:caller_rtp, c.frame)
    {:ok, _} = Authority.leave(c.authority, c.entry)
    {:ok, _} = Authority.admit(c.authority, c.opts.agent_id)

    first =
      Map.merge(c.frame, %{
        participant_id: c.opts.agent_id,
        audio_scope: :conversation,
        origin: :participant
      })

    second = %{first | participant_id: "second-agent"}
    assert :ok = ProbeCapture.offer(:converted_reply, first)
    assert :ignored = ProbeCapture.offer(:converted_reply, second)
    {:ok, _} = Authority.admit(c.authority, "second-agent")
    assert :ignored = ProbeCapture.offer(:caller_rtp, c.frame)
    assert :ignored = ProbeCapture.offer(:converted_reply, first)
    {:ok, _} = Authority.leave(c.authority, c.opts.agent_id)
    assert :ignored = ProbeCapture.offer(:converted_reply, first)
    assert :ok = ProbeCapture.offer(:converted_reply, second)
    {:ok, report} = ProbeCapture.evidence(handle, recording: true)
    assert [%{epoch: a}] = stage(report, "caller_rtp").windows
    assert [%{epoch: b}, %{epoch: d}] = stage(report, "converted_reply").windows
    assert a < b and b < d
    assert :ok = ProbeCapture.close(handle)
  end

  test "finish is permanent even before an agent joins", c do
    {:ok, _} = Authority.leave(c.authority, c.opts.agent_id)
    {:ok, handle} = ProbeCapture.open(c.opts)
    assert :ok = bind(c.frame)
    assert :ok = ProbeCapture.finish(handle)
    {:ok, _} = Authority.admit(c.authority, c.opts.agent_id)
    assert :ignored = ProbeCapture.offer(:caller_rtp, c.frame)
    assert :ok = ProbeCapture.close(handle)
  end

  test "revocation purges a suspended observer without waiting for it", c do
    {:ok, handle} = ProbeCapture.open(c.opts)
    monitor = Process.monitor(handle.pid)
    :ok = :sys.suspend(handle.pid)
    assert {:ok, _} = Authority.admit(c.authority, "staff")
    assert_receive {:DOWN, ^monitor, :process, _, _}
  end

  @tag :sip
  test "a SIP probe accepts its exact leg and original PCMU packet only", c do
    assert {:error, :capture_unavailable} = ProbeCapture.open(c.opts)
    {:ok, handle} = ProbeCapture.open(Map.put(c.opts, :connection_id, "caller-leg"))
    assert :ignored = bind(c.frame)

    packet = %{
      c.frame
      | connection_id: "caller-leg",
        codec: :pcmu,
        sample_rate: 8000,
        payload: :binary.copy(<<42>>, 160)
    }

    assert :ignored = ProbeCapture.offer(:caller_rtp, %{packet | connection_id: "callee-leg"})
    assert :ok = ProbeCapture.offer(:caller_rtp, packet)
    {:ok, report} = ProbeCapture.evidence(handle, recording: true)
    assert report.connection_id == "caller-leg"

    assert [%{codec: "pcmu", rate: 8000, samples: 160, data_b64: bytes}] =
             stage(report, "caller_rtp").windows

    assert Base.decode64!(bytes) == packet.payload
    assert :ok = ProbeCapture.close(handle)
  end

  test "an authenticated cutover closes the old source epoch without rebinding the leg", c do
    {:ok, handle} = ProbeCapture.open(c.opts)
    f = c.frame
    assert :ok = bind(f)
    assert :ok = ProbeCapture.offer(:normalized_input, f)
    next = %{f | source_epoch: make_ref()}
    token = make_ref()
    assert :ignored = ProbeCapture.hold_source(f, "wrong", token)
    assert :ok = ProbeCapture.hold_source(f, f.connection_id, token)

    assert :ignored =
             ProbeCapture.commit_source(f, f.connection_id, make_ref(), next.source_epoch)

    assert :ok = ProbeCapture.commit_source(f, f.connection_id, token, next.source_epoch)
    assert :ignored = ProbeCapture.offer(:normalized_input, f)
    assert :ok = ProbeCapture.offer(:normalized_input, next)
    {:ok, report} = ProbeCapture.evidence(handle, recording: true)
    assert [%{epoch: a}, %{epoch: b}] = stage(report, "normalized_input").windows
    assert b > a
    assert :ok = ProbeCapture.close(handle)
  end

  test "an unauthorized participant present at open denies even a metrics-only grant", c do
    {:ok, _} = Authority.admit(c.authority, "staff")
    assert {:error, :capture_unavailable} = ProbeCapture.open(%{c.opts | recording: false})
  end

  @tag :sip
  test "SIP opt-out still counts both matched stages without retaining PCM", c do
    opts = Map.merge(c.opts, %{recording: false, connection_id: "sip-leg"})
    {:ok, handle} = ProbeCapture.open(opts)
    binding = Map.put(c.frame, :client_state_leg_id, "sip-leg")

    current =
      Map.merge(c.frame, %{
        source_participant_id: c.opts.agent_id,
        origin: :participant,
        audio_scope: :conversation
      })

    ref = ProbeCapture.stage_sip(current, "sip-leg", c.frame.payload)
    assert is_reference(ref)

    assert :ok =
             ProbeCapture.sent_sip(binding, ref, %{
               sequence_number: 1,
               timestamp: 0,
               payload: :binary.copy(<<42>>, 160)
             })

    {:ok, report} = ProbeCapture.evidence(handle, recording: true)
    assert %{frames: 1, windows: [], coverage: "withheld"} = stage(report, "egress_pcm")
    assert %{frames: 1, windows: [], coverage: "withheld"} = stage(report, "egress_rtp")
    assert :ok = ProbeCapture.close(handle)
  end

  test "consecutive 20ms frames keep the source clock through WebRTC conversion", c do
    {:ok, handle} = ProbeCapture.open(c.opts)
    f = c.frame
    assert :ok = bind(f)

    current =
      Map.merge(f, %{
        source_participant_id: c.opts.agent_id,
        origin: :participant,
        audio_scope: :conversation
      })

    for n <- [1, 2] do
      input = %{f | sample_rate: 48000, sequence_number: n, timestamp: n * 960}
      assert :ok = ProbeCapture.normalized(input, f.payload, f.sample_rate)
      remapped = %{f | sequence_number: n, timestamp: n * 320}

      for stage <- [:stt_accepted, :native_accepted],
          do: assert(:ok == ProbeCapture.offer(stage, remapped))

      packet = %{sequence_number: n, timestamp: n * 960, payload: <<0xF8, 0xFF, 0xFE>>}
      assert :ok = ProbeCapture.egress(current, f.connection_id, f.payload, packet)
    end

    {:ok, report} = ProbeCapture.evidence(handle, recording: true)

    for name <- ~w(normalized_input stt_accepted native_accepted egress_pcm egress_rtp) do
      [one, two] = stage(report, name).windows

      assert one.clock_rate ==
               if(name in ~w(stt_accepted native_accepted), do: 16000, else: 48000)

      assert one.samples * one.clock_rate == (two.timestamp - one.timestamp) * one.rate
    end

    assert :ok = ProbeCapture.close(handle)
  end

  test "a policy pause or exclusion separates only the affected stage windows", c do
    {:ok, handle} = ProbeCapture.open(c.opts)
    f = c.frame
    assert :ok = bind(f)

    reply =
      Map.merge(f, %{
        participant_id: c.opts.agent_id,
        origin: :participant,
        audio_scope: :conversation,
        sequence_number: nil,
        timestamp: nil
      })

    assert :ok = ProbeCapture.offer(:converted_reply, reply)
    assert :ok = ProbeCapture.offer(:provider_reply, reply)
    assert :ignored = ProbeCapture.offer(:converted_reply, %{reply | audio_scope: :private})
    assert :ok = ProbeCapture.offer(:converted_reply, reply)
    assert :ok = ProbeCapture.offer(:native_accepted, f)
    assert :ok = ProbeCapture.offer(:held_input, f)
    assert :ok = ProbeCapture.offer(:native_accepted, f)
    {:ok, _} = Authority.leave(c.authority, c.opts.agent_id)
    assert :ignored = ProbeCapture.offer(:converted_reply, reply)
    {:ok, report} = ProbeCapture.evidence(handle, recording: true)

    assert %{
             excluded: 2,
             coverage: "partial",
             windows: [%{segment: 0, epoch: a}, %{segment: 1, epoch: b}]
           } = stage(report, "converted_reply")

    assert a == b

    assert %{excluded: 1, coverage: "partial", windows: [%{segment: 0}, %{segment: 1}]} =
             stage(report, "native_accepted")

    assert %{excluded: 0, coverage: "observed", windows: [%{segment: 0}]} =
             stage(report, "provider_reply")

    assert :ok = ProbeCapture.close(handle)
  end

  @tag :sip
  test "a held SIP source requires a committed room cutover even before its first packet", c do
    {:ok, handle} = ProbeCapture.open(Map.put(c.opts, :connection_id, c.frame.connection_id))
    f = %{c.frame | codec: :pcmu, sample_rate: 8000, payload: :binary.copy(<<42>>, 160)}
    token = make_ref()
    assert :ok = ProbeCapture.hold_source(f, f.connection_id, token)
    assert :ignored = ProbeCapture.offer(:caller_rtp, f)
    assert :ignored = ProbeCapture.commit_source(f, f.connection_id, make_ref(), f.source_epoch)
    assert :ignored = ProbeCapture.offer(:caller_rtp, f)
    assert :ok = ProbeCapture.commit_source(f, f.connection_id, token, f.source_epoch)
    assert :ok = ProbeCapture.offer(:caller_rtp, f)
    assert :ok = ProbeCapture.close(handle)
  end

  defp bind(frame), do: ProbeCapture.bind(frame, frame.connection_id, frame.source_epoch)
  defp stage(report, name), do: Enum.find(report.stages, &(&1.stage == name))
end
