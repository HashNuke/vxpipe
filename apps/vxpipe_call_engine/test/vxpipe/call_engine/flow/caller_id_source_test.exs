defmodule Vxpipe.CallEngine.Flow.CallerIdSourceTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.Flow

  defp base_flow do
    %{
      schema_version: Flow.schema_version(),
      incoming_call: %{caller: "caller", handled_by: "reception"},
      defaults: %{model_type: "llm", capabilities: %{}},
      call_variables: %{sections: %{}},
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{
            service: "primary-phone",
            mode: "receive",
            admission: "start_call",
            number: "+15550001000"
          }
        },
        "reception" => %{
          type: "agent",
          prompt: "Route safely.",
          tools: %{},
          transfers: ["staff"]
        },
        "staff" => %{
          type: "human",
          connection: %{service: "primary-phone", mode: "dial", number: "+15550001001"}
        }
      }
    }
  end

  test "parses incoming_number and explicit number, rejects on receive and outgoing callee" do
    incoming =
      base_flow()
      |> put_in([:participants, "staff", :connection, :caller_id], %{type: "incoming_number"})

    assert {:ok, flow} = Flow.new(incoming, resource_id: "h3", revision: 1)
    assert flow.participants["staff"].connection.caller_id == %{type: :incoming_number}

    explicit =
      base_flow()
      |> put_in([:participants, "staff", :connection, :caller_id], %{
        type: "number",
        number: "+15550009999"
      })

    assert {:ok, flow2} = Flow.new(explicit, resource_id: "h3", revision: 1)

    assert flow2.participants["staff"].connection.caller_id == %{
             type: :number,
             number: "+15550009999"
           }

    invalid_e164 =
      base_flow()
      |> put_in([:participants, "staff", :connection, :caller_id], %{
        type: "number",
        number: "123"
      })

    assert {:ok, flow3} = Flow.new(invalid_e164, resource_id: "h3", revision: 1)
    assert flow3.participants["staff"].connection.caller_id == %{type: :number, number: "123"}

    receive_with =
      base_flow()
      |> put_in([:participants, "caller", :connection, :caller_id], %{type: "incoming_number"})

    assert {:error, err} = Flow.new(receive_with, resource_id: "h3", revision: 1)
    assert err.details["path"] == ["participants", "caller", "connection", "caller_id"]

    outgoing = %{
      schema_version: Flow.schema_version(),
      outgoing_call: %{callee: "customer", handled_by: "assistant"},
      defaults: %{model_type: "llm", capabilities: %{}},
      call_variables: %{sections: %{}},
      participants: %{
        "customer" => %{
          type: "human",
          connection: %{
            service: "primary-phone",
            mode: "dial",
            number: "+15550001001",
            caller_id: %{type: "number", number: "+15550009999"}
          }
        },
        "assistant" => %{type: "agent", prompt: "Hi.", tools: %{}, transfers: []}
      }
    }

    assert {:error, err2} = Flow.new(outgoing, resource_id: "h3out", revision: 1)
    assert err2.details["path"] == ["participants", "customer", "connection", "caller_id"]
  end
end
