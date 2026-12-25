defmodule Vxpipe.CallEngine.DataRequestFixture do
  @moduledoc false
  import ExUnit.Callbacks
  import Vxpipe.CallEngine.CallVariablesFixture
  alias Vxpipe.CallEngine.{CallVariables, FlowDefinition}

  def check(:available, _), do: :ok

  def callback(attempt, destination) do
    Map.merge(Map.take(attempt, [:tenant_id, :call_id, :incarnation_id]), %{
      source: :data_request,
      recipients: %{attempt.participant_key => attempt.participant_id},
      destination: destination
    })
  end

  def data_room(options \\ []) do
    options = Keyword.put_new(options, :data_request_source, {__MODULE__, :available})
    {second, options} = Keyword.pop(options, :second, false)
    {protected, options} = Keyword.pop(options, :protected, false)
    {evidence, options} = Keyword.pop(options, :evidence, [])
    {retry_mode, options} = Keyword.pop(options, :retry_mode, "agent")

    input =
      flow_input()
      |> put_in([:call_variables, :sections, "customer", :schema, "properties", "found"], %{
        "type" => "boolean"
      })
      |> put_in([:call_variables, :sections, "customer", :schema, "properties", "verified"], %{
        "type" => "boolean"
      })
      |> put_in([:participants, "reception", :tools], %{
        "data_request" => %{
          type: "platform",
          tool: "data_request",
          settings: %{
            url: "https://example.com/crm",
            export_approved: true,
            evidence_sections: evidence,
            retry_mode: retry_mode,
            success_field: %{section: "customer", variable: "found"}
          }
        }
      })

    plan = resolved_plan(input)
    {:ok, flow} = FlowDefinition.new(input, resource_id: "support", revision: 1)
    settings = flow.participants["reception"].tools["data_request"].settings

    settings =
      if protected,
        do: %{settings | protected_transfers: ["billing"], protected_tools: ["lookup"]},
        else: settings

    # Old plans could carry a URL-wide field list. The request must ignore it.
    # The independent ordinary PATCH tests also reuse it for machine grants.
    outputs = %{
      "customer" => ["found", "id"],
      "intake" => ["note", "priority"],
      "private" => ["secret"]
    }

    destination = %{
      id: "destination-#{System.unique_integer([:positive])}",
      tenant: plan.tenant_id,
      revision: 1,
      url: settings.url,
      fields:
        if(second, do: Map.put(outputs, "customer", ["found", "id", "verified"]), else: outputs)
    }

    binding = %{
      flow: %{flow_id: "support", name: "Support", published_version: 3},
      settings: settings,
      destination: destination
    }

    plan = %{plan | data_requests: %{"reception" => binding}}
    owner = plan.participants["reception"]

    plan =
      if second do
        other = %{
          owner
          | participant_id: "part_second",
            activation_id: "act_second",
            flow_key: "second"
        }

        binding = put_in(binding.settings.success_field.variable, "verified")

        plan
        |> put_in([Access.key!(:participants), "second"], other)
        |> put_in([Access.key!(:data_requests), "second"], binding)
      else
        plan
      end

    incarnation =
      if protected, do: "rinc-protected-#{System.unique_integer([:positive])}", else: "rinc-test"

    context = %{
      tenant_id: plan.tenant_id,
      room_id: plan.room_id,
      incarnation_id: incarnation,
      agent_participant_id: owner.participant_id,
      activation_id: owner.activation_id,
      source_participant_id: plan.participants["caller"].participant_id,
      connection_id: "c",
      attachment: make_ref(),
      tool_call_id: "lookup"
    }

    server =
      start_supervised!(
        {CallVariables,
         [
           plan: plan,
           incarnation_id: incarnation,
           register: protected
         ] ++ options},
        significant: false
      )

    :ok =
      CallVariables.caller_connection(
        server,
        context.source_participant_id,
        :attach,
        context.connection_id,
        context.attachment
      )

    {server, context, destination}
  end
end
