defmodule Vxpipe.CallEngine.TestCallStartup do
  @moduledoc "Test-owned room startup, teardown and preparation acknowledgements."

  import ExUnit.Assertions
  alias Vxpipe.CallEngine
  alias Vxpipe.CallEngine.RoomAuthority

  def start_call(plan, options \\ []) do
    with {:ok, room} <- start_call_raw(plan, options) do
      stop_on_exit(plan, room)
      await_prepared(plan)
      {:ok, room}
    end
  end

  def attach_caller(plan, room, output, options \\ []) do
    caller = Map.fetch!(plan.participants, plan.entry_caller)

    connection_id =
      Keyword.get_lazy(options, :connection_id, fn ->
        "caller-#{System.unique_integer([:positive])}"
      end)

    assert {:ok, command} =
             CallEngine.Command.AttachConnection.new(
               tenant_id: plan.tenant_id,
               actor_id: plan.actor_id,
               room_id: plan.room_id,
               incarnation_id: room.incarnation_id,
               participant_id: caller.participant_id,
               connection_id: connection_id,
               deadline: DateTime.add(DateTime.utc_now(), 5, :second)
             )

    CallEngine.TestTransferConnection.attach(command, output, options)
  end

  # Legacy fixture builders keep their fake transports in test application state.
  # Capture them here and pass them explicitly; production startup never reads it.
  def speech_runtime do
    :vxpipe_call_engine
    |> Application.get_env(Vxpipe.CallEngine.Application, [])
    |> Keyword.take([:speech_to_text, :text_to_speech, :speech_to_speech])
  end

  def start_call_raw(plan, options \\ []) do
    CallEngine.start_call(plan, Keyword.put_new(options, :speech_runtime, speech_runtime()))
  end

  # Coordinate with the fixture credential resolver so only private provider I/O
  # is substituted, after plan resolution and before the destination is allocated.
  def install_sts_fixture(authority, options) do
    assert_receive {:tenant_credential_resolver_waiting, resolver}, 2_000
    observer = self()

    :sys.replace_state(authority, fn state ->
      send(resolver, :resolve)

      receive do
        {:vxpipe_transfer_prepared, ref, prepared} ->
          prepared =
            update_in(
              prepared.destination.speech_to_speech.provider_private,
              &Keyword.merge(&1, options)
            )

          send(observer, {:fixture_sts_runtime, prepared.destination.speech_to_speech})
          send(self(), {:vxpipe_transfer_prepared, ref, prepared})
      after
        2_000 -> raise "STS destination preparation timed out"
      end

      state
    end)

    assert_receive {:fixture_sts_runtime, runtime}
    runtime
  end

  def await_entry_transfer(room) do
    incarnation = room.incarnation_id

    for kind <- [:participant_transfer_started, :participant_transfer_completed] do
      assert_receive {:test_archive_fact,
                      %{
                        kind: ^kind,
                        incarnation_id: ^incarnation,
                        payload: %{
                          "source_flow_key" => "__entry__",
                          "trigger" => %{"type" => "entry"}
                        }
                      }},
                     2_000
    end
  end

  def discard_setup_audio(sink) do
    receive do
      {:test_audio_output, ^sink, %{audio_scope: :private, correlation_id: turn}} ->
        receive do
          {:test_audio_output_finish, ^sink, ^turn} -> :ok
          {:test_audio_output_interrupt, ^sink, ^turn, _} -> :ok
        after
          0 -> :ok
        end

        discard_setup_audio(sink)
    after
      0 -> :ok
    end
  end

  defp stop_on_exit(plan, room) do
    key = {:room_incarnation, plan.tenant_id, plan.room_id, room.incarnation_id}

    case Registry.lookup(Vxpipe.CallEngine.RoomRegistry, key) do
      [{pid, _}] ->
        ExUnit.Callbacks.on_exit(fn ->
          # The test may already have ended this room. Retain the PID rather
          # than looking up an ID that a later incarnation could reuse.
          result = DynamicSupervisor.terminate_child(Vxpipe.CallEngine.RoomSupervisor, pid)
          assert result in [:ok, {:error, :not_found}]
        end)

      [] ->
        :ok
    end
  end

  def await_ready(room_id) when is_binary(room_id) do
    assert_receive {:test_call_ready, ^room_id}, 2_000
    :ok
  end

  def await_ready(%{room_monitor: monitor}) do
    assert_receive {:vxpipe_call_ready, ^monitor}, 2_000
    :ok
  end

  def await_ready(room_id, sink) do
    await_ready(room_id)
    discard_setup_audio(sink)
  end

  def await_open(plan) do
    await_open(plan, System.monotonic_time(:millisecond) + 2_000)
  end

  defp await_open(plan, deadline) do
    case RoomAuthority.input_admission(plan.tenant_id, plan.room_id) do
      :open ->
        :ok

      :opening_audio ->
        assert System.monotonic_time(:millisecond) < deadline, "call startup did not finish"

        receive do
        after
          5 -> await_open(plan, deadline)
        end
    end
  end

  def await_prepared(plan), do: await_entries(plan, System.monotonic_time(:millisecond) + 2_000)

  defp await_entries(plan, deadline) do
    case RoomAuthority.readiness_binding(room_authority(plan)) do
      {:ok, _binding} ->
        :ok

      {:error, :startup_preparing} ->
        assert System.monotonic_time(:millisecond) < deadline, "entry preparation did not finish"

        receive do
        after
          5 -> await_entries(plan, deadline)
        end
    end
  end

  defp room_authority(plan) do
    [{authority, _}] =
      Registry.lookup(Vxpipe.CallEngine.RoomRegistry, {plan.tenant_id, plan.room_id})

    authority
  end
end
