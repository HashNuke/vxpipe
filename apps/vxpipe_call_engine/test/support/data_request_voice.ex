defmodule Vxpipe.CallEngine.TestDataRequestVoice do
  @moduledoc false
  import ExUnit.Assertions
  alias Vxpipe.CallEngine.{CallVariables, TestVoiceToolRoom}

  @url "https://example.com/crm"
  @fields %{"crm" => ["found", "reference"], "internal" => ["hidden"]}
  @values %{
    "crm" => %{"found" => true, "reference" => "ref_1"},
    "internal" => %{"hidden" => "restricted-data"}
  }

  def start(options \\ []) do
    {plan, room, caller, voice, sink} =
      TestVoiceToolRoom.start_call(
        prepare_plan: &pin/2,
        speech_to_text:
          Keyword.get(options, :speech_to_text, %{provider: "morse", model: "morse"}),
        first_message: Keyword.get(options, :first_message, "wait_for_input"),
        billing_transfer: Keyword.get(options, :billing_transfer, false),
        tools:
          Map.merge(
            Keyword.get(options, :tools, %{}),
            tools(Keyword.get(options, :settings, %{}))
          ),
        wait_sounds: Keyword.get(options, :wait_sounds),
        host_tools: Keyword.get(options, :host_tools, %{}),
        call_variables: sections(),
        variable_permissions: %{"crm" => ["read"]}
      )

    ctx = context(plan, room, caller, "idle-human")
    Map.merge(ctx, %{voice: voice, sink: sink})
  end

  def tools(overrides) do
    settings = %{
      url: @url,
      success_field: %{section: "crm", variable: "found"},
      export_approved: true
    }

    %{
      "data_request" => %{
        type: "platform",
        tool: "data_request",
        settings: Map.merge(settings, overrides)
      }
    }
  end

  def sections do
    %{
      "crm" => %{
        schema: %{
          "type" => "object",
          "properties" => %{
            "found" => %{"type" => "boolean"},
            "reference" => %{"type" => "string"}
          }
        }
      },
      "internal" => %{
        schema: %{"type" => "object", "properties" => %{"hidden" => %{"type" => "string"}}}
      }
    }
  end

  def pin(plan, flow) do
    key = plan.entry_receiver
    settings = flow.participants[key].tools["data_request"].settings

    destination = %{
      id: "destination",
      tenant: plan.tenant_id,
      revision: 1,
      url: @url,
      fields: @fields
    }

    binding = %{
      flow: %{flow_id: plan.flow_id, name: "Support", published_version: 1},
      settings: settings,
      outputs: @fields,
      destination: destination
    }

    %{plan | data_requests: %{key => binding}}
  end

  def context(plan, room, caller, connection_id) do
    agent = plan.participants[plan.entry_receiver]
    writer = CallVariables.whereis(room.incarnation_id)

    [{authority, _}] =
      Registry.lookup(Vxpipe.CallEngine.RoomRegistry, {room.tenant_id, room.room_id})

    connection = Map.fetch!(:sys.get_state(authority).connections, connection_id)

    context = %{
      tenant_id: room.tenant_id,
      room_id: room.room_id,
      incarnation_id: room.incarnation_id,
      agent_participant_id: agent.participant_id,
      source_participant_id: caller.participant_id,
      activation_id: agent.activation_id,
      connection_id: connection_id,
      attachment: connection.attachment,
      tool_call_id: "lookup"
    }

    pin = plan.data_requests[plan.entry_receiver].destination

    auth = %{
      tenant_id: plan.tenant_id,
      call_id: plan.call_id,
      room_id: room.room_id,
      incarnation_id: room.incarnation_id,
      source: :data_request,
      destination: pin
    }

    %{
      writer: writer,
      context: context,
      authority: authority,
      principal: auth,
      values: @values,
      plan: plan,
      room: room,
      caller: caller
    }
  end

  def rejoin_without_activation(ctx) do
    alias Vxpipe.CallEngine
    alias Vxpipe.CallEngine.Command.JoinParticipant
    id = ctx.context.agent_participant_id
    ref = :sys.get_state(ctx.authority).participant_supervisors[id]
    pid = GenServer.whereis(ref)
    monitor = Process.monitor(pid)
    :ok = CallEngine.RoomParticipantSupervisor.stop_participant(ctx.room.incarnation_id, ref)
    assert_receive {:DOWN, ^monitor, :process, ^pid, _}, 1_000
    assert_receive {:vxpipe_connection_unavailable, :agent_unavailable}, 1_000

    {:ok, command} =
      JoinParticipant.new(
        tenant_id: ctx.plan.tenant_id,
        actor_id: ctx.plan.actor_id,
        room_id: ctx.plan.room_id,
        participant_id: id,
        role: :agent,
        deadline: DateTime.add(DateTime.utc_now(), 5, :second)
      )

    assert {:ok, %{participant_id: ^id, role: :agent}} =
             CallEngine.join_participant(command, ctx.room.incarnation_id)
  end

  def request(ctx) do
    assert {:dispatch, attempt} = CallVariables.request_data(ctx.writer, ctx.context)
    Map.put(ctx, :id, attempt.id)
  end

  def respond(ctx) do
    Vxpipe.CallEngine.patch_variables(ctx.principal, ctx.id, ctx.values)
  end
end
