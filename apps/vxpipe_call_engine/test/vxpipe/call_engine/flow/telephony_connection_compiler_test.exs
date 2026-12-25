defmodule Vxpipe.CallEngine.Flow.TelephonyConnectionCompilerTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.FlowDefinition
  alias Vxpipe.CallEngine.Flow.NumberFromVariable
  alias Vxpipe.CallEngine.Error

  test "Telnyx flows refer to the service, never to an application ID or name" do
    input =
      put_in(base_flow(), [:participants, "caller", :connection], %{
        service: "telnyx",
        mode: "receive",
        admission: "start_call",
        number: "+15550001000"
      })

    assert {:ok, _spec} = FlowDefinition.new(input, resource_id: "reception", revision: 1)

    for field <- [:application_id, :application_name, :provider_connection_id] do
      invalid =
        update_in(
          input,
          [:participants, "caller", :connection],
          &Map.put(&1, field, "application")
        )

      assert {:error, %Error{code: :invalid_flow}} =
               FlowDefinition.new(invalid, resource_id: "reception", revision: 1)
    end
  end

  test "a SIP record ID selects SIP and cannot be supplied on web or replaced by credentials" do
    alias Vxpipe.CallEngine.Flow.ConnectionIntent
    id = "62ca306d-8a57-472f-a9f9-0919166f9c4a"

    input = %{
      "service" => "sales",
      "mode" => "dial",
      "number" => "+15550001000",
      "sip_credential_id" => id
    }

    assert {:ok, %{connection_type: "sip", sip_credential_id: ^id}} =
             ConnectionIntent.new(input, [])

    for value <- [nil, "", "wrong", 1, %{"password" => "fixture"}] do
      assert {:error, %Error{}} =
               ConnectionIntent.new(Map.put(input, "sip_credential_id", value), [])
    end

    for field <- ["username", "password", "sip_password", "sip_username"] do
      assert {:error, %Error{}} = ConnectionIntent.new(Map.put(input, field, "fixture"), [])
    end

    assert {:error, %Error{}} =
             ConnectionIntent.new(
               %{
                 "service" => "web",
                 "mode" => "receive",
                 "admission" => "start_call",
                 "sip_credential_id" => id
               },
               []
             )
  end

  test "SIP can be required on both incoming and transfer participants" do
    input =
      base_flow()
      |> put_in([:participants, "caller", :connection], %{
        service: "primary-phone",
        connection_type: "sip",
        mode: "receive",
        number: "+15550001000",
        admission: "start_call"
      })
      |> put_in([:participants, "reception", :transfers], ["human-support"])
      |> put_in([:participants, "human-support"], %{
        type: "human",
        description: "A human support specialist",
        connection: %{
          service: "primary-phone",
          connection_type: "sip",
          mode: "dial",
          number: "+15550001001"
        }
      })

    assert {:ok, flow} =
             FlowDefinition.new(input, resource_id: "support", revision: 1)

    assert %{
             service: "primary-phone",
             connection_type: "sip",
             mode: :receive,
             admission: :start_call,
             number: "+15550001000",
             number_from_variable: nil
           } = flow.participants["caller"].connection

    assert %{
             service: "primary-phone",
             connection_type: "sip",
             mode: :dial,
             admission: :transfer,
             number: "+15550001001",
             number_from_variable: nil
           } = flow.participants["human-support"].connection

    for type <- ["SIP", "unknown", nil, %{}] do
      invalid = put_in(input, [:participants, "caller", :connection, :connection_type], type)

      assert {:error, %Error{code: :invalid_flow}} =
               FlowDefinition.new(invalid, resource_id: "support", revision: 1)
    end
  end

  test "accepts provider-neutral receive and literal dial connection intents" do
    input =
      base_flow()
      |> put_in([:participants, "caller", :connection], %{
        service: "primary-phone",
        mode: "receive",
        number: "+15550001000",
        admission: "start_call"
      })
      |> put_in([:participants, "reception", :transfers], ["human-support"])
      |> put_in([:participants, "human-support"], %{
        type: "human",
        description: "A human support specialist",
        connection: %{
          service: "primary-phone",
          mode: "dial",
          number: "+15550001001"
        }
      })

    assert {:ok, flow} =
             FlowDefinition.new(input, resource_id: "support", revision: 1)

    assert %{
             service: "primary-phone",
             mode: :receive,
             admission: :start_call,
             number: "+15550001000",
             number_from_variable: nil
           } = flow.participants["caller"].connection

    assert %{
             service: "primary-phone",
             mode: :dial,
             admission: :transfer,
             number: "+15550001001",
             number_from_variable: nil
           } = flow.participants["human-support"].connection
  end

  test "accepts a protected string variable as the dial destination" do
    input =
      base_flow()
      |> put_in([:participants, "reception", :transfers], ["human-support"])
      |> put_in([:participants, "reception", :variable_permissions], %{
        "routing" => ["read"]
      })
      |> put_in([:participants, "human-support"], %{
        type: "human",
        connection: %{
          service: "primary-phone",
          mode: "dial",
          number_from_variable: %{
            section: "routing",
            variable: "support_number"
          }
        }
      })

    assert {:ok, flow} =
             FlowDefinition.new(input, resource_id: "support", revision: 1)

    assert %NumberFromVariable{section: "routing", variable: "support_number"} =
             flow.participants["human-support"].connection.number_from_variable
  end

  test "rejects ambiguous, absent, misplaced, and malformed phone destinations" do
    base =
      base_flow()
      |> put_in([:participants, "reception", :transfers], ["human-support"])
      |> put_in([:participants, "human-support"], %{
        type: "human",
        connection: %{
          service: "primary-phone",
          mode: "dial",
          number: "+15550001001"
        }
      })

    cases = [
      {put_in(base, [:participants, "human-support", :connection, :number], "555-0001"),
       ["participants", "human-support", "connection", "number"]},
      {base
       |> update_in([:participants, "human-support", :connection], &Map.delete(&1, :number)),
       ["participants", "human-support", "connection", "number"]},
      {put_in(base, [:participants, "human-support", :connection, :number_from_variable], %{
         section: "routing",
         variable: "support_number"
       }), ["participants", "human-support", "connection", "number_from_variable"]},
      {base
       |> put_in([:participants, "human-support", :connection, :mode], "receive")
       |> put_in([:participants, "human-support", :connection, :admission], "transfer")
       |> put_in(
         [:participants, "human-support", :connection, :number_from_variable],
         %{section: "routing", variable: "support_number"}
       )
       |> update_in([:participants, "human-support", :connection], &Map.delete(&1, :number)),
       ["participants", "human-support", "connection", "number_from_variable"]},
      {base
       |> put_in([:participants, "human-support", :connection, :admission], "start_call"),
       ["participants", "human-support", "connection", "admission"]}
    ]

    for {input, path} <- cases do
      assert {:error,
              %Error{
                code: :invalid_flow,
                details: %{"path" => ^path}
              }} = FlowDefinition.new(input, resource_id: "support", revision: 1)
    end
  end

  test "rejects an undeclared, non-string, or agent-writable routing variable" do
    dynamic = dynamic_flow()

    cases = [
      {put_in(
         dynamic,
         [:participants, "human-support", :connection, :number_from_variable, :section],
         "missing"
       ), ["participants", "human-support", "connection", "number_from_variable", "section"]},
      {put_in(
         dynamic,
         [:participants, "human-support", :connection, :number_from_variable, :variable],
         "missing"
       ), ["participants", "human-support", "connection", "number_from_variable", "variable"]},
      {put_in(
         dynamic,
         [:call_variables, :sections, "routing", :schema, "properties", "support_number", "type"],
         "integer"
       ), ["participants", "human-support", "connection", "number_from_variable", "variable"]},
      {put_in(dynamic, [:participants, "reception", :variable_permissions], %{
         "routing" => ["read", "write"]
       }), ["participants", "reception", "variable_permissions", "routing"]}
    ]

    for {input, path} <- cases do
      assert {:error,
              %Error{
                code: :invalid_flow,
                details: %{"path" => ^path}
              }} = FlowDefinition.new(input, resource_id: "support", revision: 1)
    end
  end

  defp dynamic_flow do
    base_flow()
    |> put_in([:participants, "reception", :transfers], ["human-support"])
    |> put_in([:participants, "human-support"], %{
      type: "human",
      connection: %{
        service: "primary-phone",
        mode: "dial",
        number_from_variable: %{section: "routing", variable: "support_number"}
      }
    })
  end

  defp base_flow do
    %{
      schema_version: FlowDefinition.schema_version(),
      incoming_call: %{caller: "caller", handled_by: "reception"},
      defaults: %{model_type: "llm", capabilities: %{}},
      call_variables: %{
        sections: %{
          "routing" => %{
            schema: %{
              "type" => "object",
              "properties" => %{
                "support_number" => %{"type" => ["string", "null"]}
              },
              "additionalProperties" => false
            }
          }
        }
      },
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "reception" => %{
          type: "agent",
          prompt: "Route the caller safely.",
          tools: %{},
          transfers: []
        }
      }
    }
  end
end
