defmodule Vxpipe.Gateway.HTTP.FlowIdentityTest do
  use ExUnit.Case, async: true
  import Plug.Conn
  import Plug.Test
  alias Vxpipe.Calls.{Administration, Flows, TestMemoryRepository}
  alias Vxpipe.Gateway.HTTP.Endpoint

  setup do
    repository = start_supervised!(TestMemoryRepository)

    options = [
      credential_repository: {TestMemoryRepository, repository},
      flow_repository: {TestMemoryRepository, repository},
      registries: %{host_tools: %{}}
    ]

    {:ok, tenant, key} = Administration.bootstrap_tenant("HTTP identity", [:admin], options)
    {:ok, other, _} = Administration.bootstrap_tenant("Other tenant", [:admin], options)

    endpoint =
      Endpoint.init(
        flow_authoring: [enabled: true, backend: {Vxpipe.Gateway.FlowAuthoring, options}]
      )

    %{
      options: options,
      endpoint: endpoint,
      tenant: tenant,
      other: other,
      key: key,
      path: "/api/tenants/#{tenant.key}/flows"
    }
  end

  test "PUT cannot allocate a client-selected ID, including a well-formed UUID", ctx do
    for id <- ["new", "999999999", "11111111-1111-4111-8111-111111111111"] do
      response = request(ctx, :put, ctx.path <> "/" <> id, %{"flow_definition" => source()})
      assert response.status == 404
      assert JSON.decode!(response.resp_body)["error"]["code"] == "flow_not_found"
      assert {:error, :not_found} = Flows.fetch(ctx.tenant.key, id, 1, ctx.options)
    end
  end

  test "POST generates identity, PUT only appends within its tenant, and bodies cannot assign IDs",
       ctx do
    for field <- ["id", "public_id", "flow_id"] do
      for {method, suffix} <- [{:post, ""}, {:put, "/new"}] do
        assert request(ctx, method, ctx.path <> suffix, %{
                 "flow_definition" => source(),
                 field => "11111111-1111-4111-8111-111111111111"
               }).status == 400
      end
    end

    created = request(ctx, :post, ctx.path, %{"flow_definition" => source()})
    assert created.status == 201, created.resp_body
    first = JSON.decode!(created.resp_body)["flow"]
    id = first["flow_id"]
    assert id =~ ~r/\A[1-9][0-9]*\z/

    updated =
      request(ctx, :put, ctx.path <> "/" <> id, %{
        "flow_definition" => Map.put(source(), "name", "Updated")
      })

    assert updated.status == 201
    assert JSON.decode!(updated.resp_body)["flow"]["flow_id"] == id
    assert JSON.decode!(updated.resp_body)["flow"]["revision"] == 2
    assert {:ok, first_revision} = Flows.fetch(ctx.tenant.key, id, 1, ctx.options)
    assert first_revision.flow_definition == source()
    {:ok, foreign} = Flows.save(ctx.other.key, source(), ctx.options)

    assert request(ctx, :put, ctx.path <> "/" <> foreign.flow_id, %{"flow_definition" => source()}).status ==
             404

    assert {:error, :not_found} =
             Flows.fetch(ctx.tenant.key, foreign.flow_id, 1, ctx.options)
  end

  defp request(ctx, method, path, body) do
    conn(method, path, JSON.encode!(body))
    |> put_req_header("content-type", "application/json")
    |> put_req_header("authorization", "Bearer " <> ctx.key.secret)
    |> Endpoint.call(ctx.endpoint)
  end

  defp source do
    %{
      "schema_version" => "20261128.01",
      "incoming_call" => %{"caller" => "caller", "handled_by" => "assistant"},
      "defaults" => %{
        "model_type" => "llm",
        "capabilities" => %{
          "speech_to_text" => %{"provider" => "morse", "model" => "morse"},
          "model_inference" => %{"provider" => "fixture", "model" => "test:identity"},
          "text_to_speech" => %{"provider" => "morse", "model" => "morse"}
        }
      },
      "participants" => %{
        "caller" => %{
          "type" => "human",
          "connection" => %{"service" => "web", "mode" => "receive", "admission" => "start_call"}
        },
        "assistant" => %{
          "type" => "agent",
          "prompt" => "Help.",
          "capabilities" => %{
            "model_inference" => %{"provider" => "fixture", "model" => "test:identity"}
          }
        }
      }
    }
  end
end
