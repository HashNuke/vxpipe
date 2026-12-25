defmodule Vxpipe.CallEngine.Tool.TenantTimezoneTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.TenantTimezone
  alias Vxpipe.CallEngine.Tool.{Context, CurrentTime, PlatformCatalog}
  alias Vxpipe.CallEngine.{CallInvocation, FlowDefinition, FlowDefinitionCompiler}
  alias Vxpipe.CallEngine.Command.SendText
  alias Vxpipe.CallEngine.Room.Snapshot

  test "validates IANA timezones and rejects unknown zones" do
    assert {:ok, "UTC"} = TenantTimezone.validate("UTC")
    assert {:ok, "Asia/Kolkata"} = TenantTimezone.validate("Asia/Kolkata")
    assert {:ok, "America/New_York"} = TenantTimezone.validate("America/New_York")

    assert {:ok, "America/Argentina/Buenos_Aires"} =
             TenantTimezone.validate("America/Argentina/Buenos_Aires")

    assert {:error, :invalid_timezone} = TenantTimezone.validate("Mars/Olympus")
    assert {:error, :invalid_timezone} = TenantTimezone.validate("")
    assert {:error, :invalid_timezone} = TenantTimezone.validate(nil)
  end

  test "DST shift for America/New_York winter vs summer" do
    winter_utc = ~U[2026-01-15 12:00:00Z]
    summer_utc = ~U[2026-07-15 12:00:00Z]

    assert {:ok, winter} = TenantTimezone.shift(winter_utc, "America/New_York")
    assert {:ok, summer} = TenantTimezone.shift(summer_utc, "America/New_York")

    # EST (UTC-5) in winter, EDT (UTC-4) in summer.
    # Elixir keeps base utc_offset -5h and adds std_offset 1h in summer.
    assert winter.hour == 7
    assert winter.utc_offset == -5 * 3_600
    assert winter.std_offset == 0
    assert summer.hour == 8
    assert summer.utc_offset == -5 * 3_600
    assert summer.std_offset == 3_600
  end

  test "fixed offset zone Asia/Kolkata conversion" do
    utc = ~U[2026-03-10 12:00:00Z]
    assert {:ok, ist} = TenantTimezone.shift(utc, "Asia/Kolkata")
    assert ist.hour == 17
    assert ist.minute == 30
  end

  test "Buenos Aires offset is UTC-3 without DST" do
    winter_utc = ~U[2026-01-15 12:00:00Z]
    summer_utc = ~U[2026-07-15 12:00:00Z]

    assert {:ok, winter} = TenantTimezone.shift(winter_utc, "America/Argentina/Buenos_Aires")
    assert {:ok, summer} = TenantTimezone.shift(summer_utc, "America/Argentina/Buenos_Aires")

    assert winter.utc_offset == -3 * 3_600
    assert summer.utc_offset == -3 * 3_600
    assert winter.hour == 9
    assert summer.hour == 9
    assert {:ok, _dt, offset} = winter |> DateTime.to_iso8601() |> DateTime.from_iso8601()
    assert offset == -3 * 3_600
  end

  test "legacy UTC default when context omits timezone" do
    context = %Context{
      tenant_id: "tenant-tz",
      room_id: "room-tz",
      incarnation_id: "inc-tz",
      agent_participant_id: "agent-1",
      source_participant_id: "caller-1",
      connection_id: "conn-1",
      command_id: "cmd-1",
      correlation_id: "corr-1"
    }

    assert context.tenant_timezone == "UTC"
    assert {:ok, %{"timezone" => "UTC", "iso8601" => iso}} = CurrentTime.execute(%{}, context)
    assert {:ok, _dt, 0} = DateTime.from_iso8601(iso)
  end

  test "configured tenant timezone propagates to tool result" do
    context = %Context{
      tenant_id: "tenant-tz",
      room_id: "room-tz",
      incarnation_id: "inc-tz",
      agent_participant_id: "agent-1",
      source_participant_id: "caller-1",
      connection_id: "conn-1",
      command_id: "cmd-1",
      correlation_id: "corr-1",
      tenant_timezone: "Asia/Kolkata"
    }

    for name <- ["get_datetime", "get_current_time"] do
      assert {:ok, tool} = PlatformCatalog.fetch(name)

      assert {:ok, %{"timezone" => "Asia/Kolkata", "iso8601" => iso}} =
               tool.execute(%{}, context)

      assert {:ok, _dt, offset} = DateTime.from_iso8601(iso)
      assert offset == 5 * 3_600 + 30 * 60
    end
  end

  test "platform catalog supports requested get_datetime name alongside legacy binding" do
    assert {:ok, Vxpipe.CallEngine.Tool.CurrentTime} =
             PlatformCatalog.fetch("get_current_time")

    assert {:ok, Vxpipe.CallEngine.Tool.GetDatetime} = PlatformCatalog.fetch("get_datetime")
    assert Vxpipe.CallEngine.Tool.GetDatetime.definition().name == "get_datetime"
    assert Vxpipe.CallEngine.Tool.CurrentTime.definition().name == "get_current_time"
  end

  test "call invocation pins tenant timezone into resolved plan" do
    flow_input = %{
      schema_version: FlowDefinition.schema_version(),
      incoming_call: %{caller: "caller", handled_by: "receiver"},
      defaults: %{
        model_type: "llm",
        capabilities: %{
          speech_to_text: %{provider: "morse", model: "morse"},
          text_to_speech: %{provider: "morse", model: "morse"}
        }
      },
      call_variables: %{sections: %{}},
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "receiver" => %{
          type: "agent",
          prompt: "Clock.",
          first_message: %{mode: "wait_for_input"},
          capabilities: %{model_inference: %{provider: "fixture", model: "test:scripted"}},
          tools: %{
            "clock" => %{type: "platform", tool: "get_datetime"}
          },
          transfers: []
        }
      },
      limits: %{max_duration_ms: 60_000}
    }

    assert {:ok, flow} = FlowDefinition.new(flow_input, resource_id: "tz-flow", revision: 1)

    assert {:ok, invocation} =
             CallInvocation.new(
               %{
                 flow: %{id: "tz-flow", revision: 1},
                 initial_variables: %{},
                 transport: %{type: "web"}
               },
               tenant_id: "tenant-tz",
               actor_id: "actor-tz",
               call_id: "call-tz",
               room_id: "room-tz",
               tenant_timezone: "Asia/Kolkata"
             )

    assert invocation.tenant_timezone == "Asia/Kolkata"
    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation, %{host_tools: %{}})
    assert plan.tenant_timezone == "Asia/Kolkata"

    snapshot = Snapshot.new(plan, "inc-tz", start_command_id: "cmd-tz")
    assert snapshot.tenant_timezone == "Asia/Kolkata"

    assert {:ok, command} =
             SendText.new(
               tenant_id: snapshot.tenant_id,
               actor_id: "actor-tz",
               room_id: snapshot.room_id,
               incarnation_id: snapshot.incarnation_id,
               participant_id: "caller-1",
               connection_id: "conn-1",
               correlation_id: "corr-1",
               content: "hello",
               deadline: DateTime.add(DateTime.utc_now(), 5, :second),
               tenant_timezone: snapshot.tenant_timezone
             )

    assert command.tenant_timezone == "Asia/Kolkata"
  end

  test "legacy plans and commands default to UTC" do
    assert {:ok, invocation} =
             CallInvocation.new(
               %{
                 flow: %{id: "tz-legacy", revision: 1},
                 initial_variables: %{},
                 transport: %{type: "web"}
               },
               tenant_id: "tenant-tz",
               actor_id: "actor-tz",
               call_id: "call-tz",
               room_id: "room-tz"
             )

    assert invocation.tenant_timezone == "UTC"

    assert {:ok, command} =
             SendText.new(
               tenant_id: "tenant-tz",
               actor_id: "actor-tz",
               room_id: "room-tz",
               incarnation_id: "inc-tz",
               participant_id: "caller-1",
               connection_id: "conn-1",
               correlation_id: "corr-1",
               content: "hello",
               deadline: DateTime.add(DateTime.utc_now(), 5, :second)
             )

    assert command.tenant_timezone == "UTC"
  end
end
