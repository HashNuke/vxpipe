defmodule Vxpipe.Console.Test.MorseRestartProbe do
  alias Vxpipe.CallEngine
  alias Vxpipe.CallEngine.{CallInvocation, FlowDefinition, FlowDefinitionCompiler}
  alias Vxpipe.CallEngine.Command.AttachConnection
  alias Vxpipe.CallEngine.Diagnostics.{AgentRuntimeModelProvider, ModelFixture}
  alias Vxpipe.CallEngine.Event.{AgentTurnCompleted, ParticipantTranscription, TextOutput}
  alias Vxpipe.CallEngine.Media.AudioFrame
  alias Vxpipe.CallEngine.Provider.MorseCode.{Config, Decoder, Encoder}
  alias Vxpipe.CallEngine.Speech.SocketConnection
  alias Vxpipe.Calls.{Administration, ProviderCredentials, ProviderCredentialSource}
  alias Vxpipe.Console.Test.{PCMOutput, SpeechConnection}

  alias Vxpipe.Persistence.{
    FlowStore,
    CredentialKeyring,
    CredentialStore,
    ProviderCredentialStore,
    Repo
  }

  alias Vxpipe.Providers.MorseCodeApi.{CredentialValidation, STT, STTSession, TTSSession}

  @key "synthetic persisted restart key"

  def run("seed", path, _ca) do
    options = repositories()
    {:ok, tenant, _} = Administration.bootstrap_tenant("Morse restart fixture", [:admin], options)

    {:ok, service} =
      ProviderCredentials.provision(
        :platform,
        "morse_code_api",
        "voice",
        "api_key",
        %{"api_key" => @key},
        options
      )

    {:ok, draft} = Vxpipe.Calls.save_flow(tenant.key, source(), options)
    [] = draft.validation_errors

    {:ok, publication} =
      Vxpipe.Calls.publish_flow(tenant.key, draft.flow_id, draft.revision, options)

    File.write!(
      path,
      Jason.encode!(%{
        tenant: tenant.key,
        id: publication.flow_id,
        revision: publication.revision,
        service: service.id,
        version: service.version,
        digest: digest(publication.flow_definition)
      })
    )

    IO.puts("Morse restart fixture persisted")
  end

  def run("reject_tls", _path, _ca) do
    origin = System.fetch_env!("MORSE_CODE_API_BASE_URL")
    {:error, error} = Req.get(origin <> "/v1/models", retry: false, max_redirects: 0)
    true = String.contains?(inspect(error), ["unknown_ca", "selfsigned_peer"])
    {:ok, config} = STT.new(api_key: @key)

    {:error, :connection_unavailable} =
      SocketConnection.open(STT.connection_options(config),
        connect_timeout: 1_000,
        receive_timeout: 1_000
      )

    IO.puts("Morse untrusted HTTPS and WSS rejected")
  end

  def run(mode, path, ca) when mode in ["room", "outage"] do
    if ca != "none", do: :ok = :public_key.cacerts_load(String.to_charlist(ca))
    options = repositories()
    pin = path |> File.read!() |> Jason.decode!()

    {:ok, service} =
      ProviderCredentialSource.resolve(options, pin["tenant"], "morse_code_api", "voice")

    true = service.id == pin["service"] and service.version == pin["version"]

    {:ok, publication} =
      Vxpipe.Calls.fetch_flow(pin["tenant"], pin["id"], pin["revision"], options)

    true = digest(publication.flow_definition) == pin["digest"]
    {:ok, probe} = CredentialValidation.request(service.auth_kind, service.payload)
    {:ok, %{status: 200}} = Req.get(probe ++ [retry: false, max_redirects: 0])

    {:ok, %{status: 200}} =
      Req.get(System.fetch_env!("MORSE_CODE_API_BASE_URL") <> "/v1/voices",
        headers: [{"xi-api-key", Map.fetch!(service.payload, "api_key")}],
        retry: false,
        max_redirects: 0
      )

    {:ok, supervisor} =
      DynamicSupervisor.start_link(strategy: :one_for_one, name: __MODULE__.Supervisor)

    try do
      {:ok, model} =
        DynamicSupervisor.start_child(supervisor, {ModelFixture, response: "TEST", delay_ms: 0})

      {:ok, sink} = DynamicSupervisor.start_child(supervisor, {PCMOutput, observer: self()})

      settings =
        Application.fetch_env!(:vxpipe_call_engine, Vxpipe.CallEngine.Application)
        |> Keyword.update!(
          :agent_runtime,
          &Keyword.put(&1, :fixture, {AgentRuntimeModelProvider, [fixture: model]})
        )
        |> Keyword.put(:text_to_speech,
          providers: %{TTSSession => [enabled: true, maximum_requests: 4]}
        )
        |> Keyword.put(:speech_to_text,
          providers: %{
            STTSession => [
              enabled: true,
              media_ingress: [
                maximum_frames: 50,
                maximum_bytes: 262_144,
                maximum_age_ms: 2_000,
                maximum_consecutive_overflows: 5
              ]
            ]
          }
        )

      Application.put_env(:vxpipe_call_engine, Vxpipe.CallEngine.Application, settings)

      {:ok, spec} =
        FlowDefinition.new(publication.flow_definition,
          resource_id: publication.flow_id,
          revision: publication.revision
        )

      {:ok, invocation} =
        CallInvocation.new(
          %{
            flow: %{id: publication.flow_id, revision: publication.revision},
            transport: %{type: "web"}
          },
          tenant_id: pin["tenant"],
          actor_id: "restart-fixture"
        )

      {:ok, plan} = FlowDefinitionCompiler.compile(spec, invocation, %{host_tools: %{}})

      {:ok, room} =
        Vxpipe.CallEngine.TestCallStartup.start_call_raw(plan,
          credential_source: {ProviderCredentialSource, options}
        )

      {:ok, monitor} = CallEngine.monitor_room(plan.tenant_id, plan.room_id, room.incarnation_id)
      caller = Map.fetch!(plan.participants, plan.entry_caller)

      identity = [
        tenant_id: plan.tenant_id,
        actor_id: plan.actor_id,
        room_id: plan.room_id,
        incarnation_id: room.incarnation_id,
        participant_id: caller.participant_id,
        connection_id: "morse-restart-caller"
      ]

      {:ok, command} =
        AttachConnection.new(
          identity ++ [deadline: DateTime.add(DateTime.utc_now(), 20, :second)]
        )

      {:ok, connection} =
        DynamicSupervisor.start_child(
          supervisor,
          {SpeechConnection, command: command, observer: self(), output: sink}
        )

      {:ok, attachment} = SpeechConnection.attach(connection)

      try do
        receive do
          {:configured_speech_ready, ^connection} -> :ok
        after
          15_000 -> raise "Morse restart room did not become ready"
        end

        exercise(mode, connection, identity, sink)
      after
        GenServer.stop(attachment.room_authority, :shutdown)
      end

      receive do
        {:DOWN, ^monitor, :process, _, _} -> :ok
      after
        5_000 -> raise "Morse restart room did not retire"
      end

      if mode == "outage" do
        receive do
          {:configured_speech_closed, ^connection} -> :ok
        after
          5_000 -> raise "Morse outage connection did not observe room retirement"
        end

        reject_stale_reply(sink)
        IO.puts("Morse outage retired recognition without publishing a final or reply")
      end
    after
      Supervisor.stop(supervisor)
    end

    IO.puts("Morse persisted service and room verified: " <> pin["digest"])
  end

  defp exercise("room", connection, identity, sink) do
    {:ok, profile} = Config.new()
    {:ok, pcm} = Encoder.encode(profile, "E E")
    stream(connection, identity, pcm, 0)

    turn =
      receive do
        {:vxpipe_event, %ParticipantTranscription{final: true, text: "E E", correlation_id: turn}} ->
          turn
      after
        10_000 -> raise "Morse restart transcript missing"
      end

    audio = audio(sink, turn, [])
    {:ok, decoder} = Decoder.new(profile)
    {:ok, decoder, events} = Decoder.push(decoder, audio)
    {:ok, _decoder, tail} = Decoder.flush(decoder)
    ["TEST"] = for {:final, text} <- events ++ tail, do: text
    :ok = PCMOutput.complete(sink)

    receive do
      {:vxpipe_event, %AgentTurnCompleted{correlation_id: ^turn}} -> :ok
    after
      5_000 -> raise "Morse restart reply did not complete"
    end
  end

  defp exercise("outage", connection, identity, _sink) do
    {:ok, profile} = Config.new()
    {:ok, pcm} = Encoder.encode(profile, "E E")
    # One dot plus a word gap, with no second dot or utterance-final silence.
    prefix_bytes = div(profile.sample_rate * profile.unit_duration_ms * 8 * 2, 1_000)
    stream(connection, identity, binary_part(pcm, 0, prefix_bytes), 0)

    receive do
      {:vxpipe_event, %ParticipantTranscription{final: false, text: "E"}} -> :ok
    after
      5_000 -> raise "Morse outage fixture never received a partial transcript"
    end

    ingress = SpeechConnection.attachment(connection).media_ingress
    monitor = Process.monitor(ingress)
    origin = System.fetch_env!("MORSE_CODE_API_BASE_URL")

    {:ok, %{status: 204}} =
      Req.post(origin <> "/__fixture/stop", retry: false, max_redirects: 0)

    receive do
      {:vxpipe_connection_unavailable, :speech_to_text_unavailable} -> :ok
    after
      10_000 -> raise "Morse outage was not reported to the room connection"
    end

    receive do
      {:DOWN, ^monitor, :process, ^ingress, _reason} -> :ok
    after
      5_000 -> raise "Morse outage left the recognition ingress running"
    end

    {:ok, %{status: 502}} =
      Req.get(origin <> "/v1/models",
        headers: [{"xi-api-key", @key}],
        retry: false,
        max_redirects: 0
      )
  end

  defp reject_stale_reply(sink) do
    receive do
      {:vxpipe_event, %ParticipantTranscription{final: true}} ->
        raise "Morse outage published a stale final transcript"

      {:vxpipe_event, %TextOutput{}} ->
        raise "Morse outage published a reply"

      {:vxpipe_event, %AgentTurnCompleted{}} ->
        raise "Morse outage completed an invented turn"

      {:configured_pcm, ^sink, _frame} ->
        raise "Morse outage produced reply audio"
    after
      0 -> :ok
    end
  end

  defp repositories do
    if Process.whereis(Repo) == nil, do: {:ok, _} = Repo.start_link()
    :ok = Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    {:ok, keyring} = CredentialKeyring.new("fixture", %{"fixture" => :binary.copy(<<42>>, 32)})

    [
      credential_repository: {CredentialStore, Repo},
      provider_credential_repository: {ProviderCredentialStore, [repo: Repo, keyring: keyring]},
      flow_repository: {FlowStore, Repo}
    ]
  end

  defp source do
    %{
      schema_version: Vxpipe.CallEngine.FlowDefinition.schema_version(),
      name: "Morse persisted restart",
      incoming_call: %{caller: "caller", handled_by: "assistant"},
      wait_sounds: nil,
      defaults: %{
        model_type: "llm",
        capabilities: %{
          model_inference: %{provider: "fixture", model: "echo"},
          speech_to_text: %{
            provider: "morse_code_api",
            model: "morse_stt_v1",
            credential_name: "voice"
          },
          text_to_speech: %{
            provider: "morse_code_api",
            model: "morse_v1",
            credential_name: "voice",
            options: %{voice: "morse"}
          }
        }
      },
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "assistant" => %{
          type: "agent",
          prompt: "Reply briefly.",
          first_message: %{mode: "wait_for_input"},
          tools: %{},
          transfers: []
        }
      }
    }
  end

  defp digest(source),
    do: Base.encode16(:crypto.hash(:sha256, Jason.encode!(source)), case: :lower)

  defp stream(_connection, _identity, "", _position), do: :ok

  defp stream(connection, identity, pcm, position) do
    size = min(byte_size(pcm), 640)
    <<chunk::binary-size(size), rest::binary>> = pcm

    frame =
      struct!(
        AudioFrame,
        Keyword.take(identity, [
          :tenant_id,
          :room_id,
          :incarnation_id,
          :participant_id,
          :connection_id
        ]) ++
          [
            track_id: "configured-speech",
            codec: :linear16,
            sample_rate: 16_000,
            channels: 1,
            sequence_number: div(position, 640),
            timestamp: div(position, 2),
            payload: chunk,
            received_at: System.monotonic_time(:millisecond)
          ]
      )

    :ok = CallEngine.push_audio(SpeechConnection.attachment(connection), frame)
    token = make_ref()
    Process.send_after(self(), {:pace, token}, div(size, 32))

    receive do
      {:pace, ^token} -> :ok
    after
      2_000 -> raise "Morse restart media pacing deadline"
    end

    stream(connection, identity, rest, position + size)
  end

  defp audio(sink, turn, frames) do
    receive do
      {:configured_pcm, ^sink, %{correlation_id: ^turn, payload: pcm}} ->
        audio(sink, turn, [pcm | frames])

      {:configured_pcm_finished, ^sink, ^turn} ->
        frames |> Enum.reverse() |> IO.iodata_to_binary()
    after
      10_000 -> raise "Morse restart PCM missing"
    end
  end
end

[mode, path, ca] = System.argv()
Vxpipe.Console.Test.MorseRestartProbe.run(mode, path, ca)
