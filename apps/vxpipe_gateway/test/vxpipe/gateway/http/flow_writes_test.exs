defmodule Vxpipe.Gateway.HTTP.FlowWritesTest do
  use ExUnit.Case, async: true
  import Plug.Conn
  import Plug.Test
  alias Vxpipe.Calls.{InstallationOperator, Principal}
  alias Vxpipe.Gateway.HTTP.Endpoint

  @tenant "AAAAAAAAAAAAAAAA"
  @operator "/api/platform/tenants/#{@tenant}/flows"
  @tenant_path "/api/tenants/#{@tenant}/flows"

  test "only a single canonical flow definition reaches the writer" do
    for {method, path} <- [{:post, @tenant_path}, {:put, @tenant_path <> "/existing"}],
        body <- [
          %{},
          %{"source" => %{}},
          %{"flow_spec" => %{}},
          %{"flow_definition" => []},
          %{"flow_definition" => %{}, "source" => %{}},
          %{"flow_definition" => %{}, "flow_spec" => %{}}
        ] do
      assert request(method, path, "tenant-key", body).status == 400
    end

    refute_received {:save, _, _, _, _, _, _, _}
  end

  test "routes create, update and publish with the authenticated principal and safe responses" do
    for {path, key, kind} <- [
          {@operator, "operator-key", InstallationOperator},
          {@tenant_path, "tenant-key", Principal}
        ] do
      created = request(:post, path, key, %{"flow_definition" => %{"name" => "Example"}})
      assert created.status == 201
      assert_receive {:save, author, @tenant, %{"name" => "Example"}, nil, %{}, nil, nil}
      assert is_struct(author, kind)
      assert JSON.decode!(created.resp_body)["flow"]["revision"] == 1
      refute created.resp_body =~ "must-not-echo"
      assert get_resp_header(created, "cache-control") == ["no-store"]

      assert request(:put, path <> "/existing", key, %{"flow_definition" => %{}}).status == 201
      assert_receive {:save, ^author, @tenant, %{}, "existing", %{}, nil, nil}

      renamed =
        request(:put, path <> "/existing", key, %{
          "flow_definition" => %{},
          "participant_renames" => %{"helper" => "aide"}
        })

      assert renamed.status == 201
      assert_receive {:save, ^author, @tenant, %{}, "existing", %{"helper" => "aide"}, nil, nil}

      published = request(:post, path <> "/existing/revisions/2/publish", key, %{})
      assert published.status == 200
      assert_receive {:publish, ^author, @tenant, "existing", 2}
      assert JSON.decode!(published.resp_body)["flow"]["published"]
    end
  end

  test "rejects missing, wrong-scope and calls-only keys before any authoring operation" do
    for {path, key, status} <- [
          {@operator, nil, 401},
          {@operator, "tenant-key", 401},
          {@tenant_path, "operator-key", 401},
          {@tenant_path, "calls-only", 403},
          {String.replace(@tenant_path, @tenant, "BBBBBBBBBBBBBBBB"), "tenant-key", 401}
        ] do
      assert request(:post, path, key, %{"flow_definition" => %{}}).status == status
    end

    refute_received {:save, _, _, _, _, _, _, _}
    refute_received {:publish, _, _, _, _}
  end

  test "participant renames ride with the save and malformed renames are rejected" do
    for body <- [
          %{"flow_definition" => %{}, "voice_summaries" => %{}},
          %{"flow_definition" => %{}, "participant_renames" => []},
          %{"flow_definition" => %{}, "participant_renames" => %{"a b" => "c"}},
          %{"flow_definition" => %{}, "participant_renames" => %{"a" => "b", "c" => 1}},
          %{"flow_definition" => %{}, "participant_renames" => %{"a" => "x", "b" => "x"}},
          %{"flow_definition" => %{}, "participant_renames" => %{"a" => "b"}, "extra" => true}
        ] do
      assert request(:post, @tenant_path, "tenant-key", body).status == 400
    end

    refute_received {:save, _, _, _, _, _, _, _}

    big = Map.new(1..51, fn index -> {"from#{index}", "to#{index}"} end)

    assert request(:put, @tenant_path <> "/existing", "tenant-key", %{
             "flow_definition" => %{},
             "participant_renames" => big
           }).status == 201

    assert_received {:save, _, _, _, "existing", ^big, nil, nil}
  end

  test "input cannot inject authority or options, and publication needs a positive revision" do
    for body <- [
          %{"flow_definition" => %{}, "service_authoring_owner" => "platform"},
          %{"flow_definition" => [], "authority" => "operator"},
          %{}
        ] do
      assert request(:post, @tenant_path, "tenant-key", body).status == 400
    end

    for revision <- ["0", "-1", "not-a-revision"] do
      assert request(
               :post,
               @operator <> "/existing/revisions/#{revision}/publish",
               "operator-key",
               %{}
             ).status == 400
    end

    assert request(:post, @operator <> "/existing/revisions/1/publish", "operator-key", %{
             "flow_definition" => %{}
           }).status == 400

    assert request(:put, @operator <> "/" <> String.duplicate("a", 129), "operator-key", %{
             "flow_definition" => %{}
           }).status == 400

    refute_received {:save, _, _, _, _, _, _, _}
    refute_received {:publish, _, _, _, _}
  end

  test "scope-denied service references return 403 without exposing backend details" do
    error =
      Vxpipe.CallEngine.Error.new(:provider_service_forbidden, "private backend message",
        details: %{"private" => "do-not-echo"}
      )

    response =
      request(:post, @tenant_path, "tenant-key", %{"flow_definition" => %{}}, {:error, error})

    assert response.status == 403
    assert JSON.decode!(response.resp_body)["error"]["code"] == "provider_service_forbidden"
    refute response.resp_body =~ "private"
    refute response.resp_body =~ "do-not-echo"
  end

  test "a missing outgoing caller ID is reported as such, not as a credential failure" do
    error =
      Vxpipe.CallEngine.Error.new(:telephony_caller_id_missing, "private backend message",
        details: %{"path" => ["participants", "callee", "connection", "service"]}
      )

    response =
      request(:post, @tenant_path <> "/existing/revisions/1/publish", "tenant-key", %{}, {
        :error,
        error
      })

    assert response.status == 422
    assert JSON.decode!(response.resp_body)["error"]["code"] == "telephony_caller_id_missing"

    assert JSON.decode!(response.resp_body)["error"]["path"] == [
             "participants",
             "callee",
             "connection",
             "service"
           ]

    refute response.resp_body =~ "private"
  end

  test "backend failures become a safe unavailable response" do
    response = request(:post, @operator, "operator-key", %{"flow_definition" => %{}}, :crash)
    assert response.status == 503

    assert JSON.decode!(response.resp_body) == %{
             "error" => %{"code" => "flow_authoring_unavailable"}
           }

    refute response.resp_body =~ "private"
  end

  test "invalid sources return the validator's field path and reason on create and update" do
    incoming = source()

    outgoing =
      incoming
      |> Map.delete("incoming_call")
      |> Map.put("outgoing_call", %{"callee" => "caller", "handled_by" => "assistant"})
      |> put_in(["participants", "caller", "connection"], %{
        "service" => "phone",
        "mode" => "dial",
        "number" => "+15550001000"
      })

    cases = [
      {update_in(incoming, ["participants", "assistant"], &Map.delete(&1, "prompt")),
       ["participants", "assistant", "prompt"]},
      {put_in(incoming, ["incoming_call", "handled_by"], "missing"),
       ["incoming_call", "handled_by"]},
      {put_in(outgoing, ["participants", "assistant"], %{
         "type" => "human",
         "connection" => %{"service" => "web", "mode" => "receive", "admission" => "transfer"}
       }), ["outgoing_call", "handled_by"]},
      {put_in(outgoing, ["outgoing_call", "ring_timeout_ms"], 1),
       ["outgoing_call", "ring_timeout_ms"]},
      {put_in(outgoing, ["participants", "caller", "connection", "number"], "private-number"),
       ["participants", "caller", "connection", "number"]},
      {put_in(incoming, ["participants", "assistant", "transfers"], ["missing"]),
       ["participants", "assistant", "transfers", "0"]},
      {put_in(incoming, ["participants", "assistant", "tools"], %{
         "transfer" => %{"type" => "platform", "name" => "transfer"}
       }), ["participants", "assistant", "tools", "transfer"]}
    ]

    for {source, path} <- cases do
      assert {:error, error} =
               Vxpipe.CallEngine.FlowDefinition.new(source, resource_id: "test", revision: 1)

      assert error.details["path"] == path

      for {method, route} <- [{:post, @tenant_path}, {:put, @tenant_path <> "/existing"}] do
        response =
          request(method, route, "tenant-key", %{"flow_definition" => source}, {:error, error})

        assert response.status == 422

        assert JSON.decode!(response.resp_body) == %{
                 "error" => %{
                   "code" => "invalid_flow",
                   "path" => path,
                   "reason" => error.details["reason"]
                 }
               }

        refute response.resp_body =~ "private-number"
      end
    end
  end

  test "save and publish preserve specific failures with fixed public explanations" do
    for {failure, status, code} <- [
          {:revision_conflict, 409, "revision_conflict"},
          {:revision_generation_exhausted, 409, "revision_conflict"},
          {:invalid_telephony_route, 422, "invalid_telephony_route"},
          {:private_flow_material, 422, "private_flow_material"}
        ] do
      for {route, body} <- [
            {@tenant_path, %{"flow_definition" => %{}}},
            {@tenant_path <> "/existing/revisions/1/publish", %{}}
          ] do
        response = request(:post, route, "tenant-key", body, {:error, failure})

        assert response.status == status

        assert %{"code" => ^code, "path" => [], "reason" => reason} =
                 JSON.decode!(response.resp_body)["error"]

        assert is_binary(reason) and reason != ""
      end
    end
  end

  test "publication and saved validation errors expose every recognized draft issue" do
    first =
      Vxpipe.CallEngine.Error.new(:missing_model_selection, "private-message",
        details: %{
          "path" => ["defaults", "capabilities", "text_to_speech"],
          "reason" => "agent requires text_to_speech for agent replies.",
          "consumer" => "agent",
          "purpose" => "agent_reply",
          "secret" => "private-secret"
        }
      )

    second =
      Vxpipe.CallEngine.Error.new(:opening_model_conflict, "private-message",
        details: %{
          "path" => ["opening_audio", "type"],
          "reason" => "Text opening audio requires text-to-speech in the call defaults.",
          "secret" => "private-secret"
        }
      )

    errors = [Vxpipe.CallEngine.Error.to_public(first), Vxpipe.CallEngine.Error.to_public(second)]

    response =
      request(
        :post,
        @tenant_path <> "/existing/revisions/1/publish",
        "tenant-key",
        %{},
        {:error, {:flow_not_publishable, errors}}
      )

    assert response.status == 409

    assert %{
             "code" => "flow_not_publishable",
             "path" => first_path,
             "reason" => first_reason,
             "validation_errors" => [
               %{
                 "code" => "missing_model_selection",
                 "path" => first_issue_path,
                 "reason" => first_issue_reason
               },
               %{
                 "code" => "opening_model_conflict",
                 "path" => ["opening_audio", "type"],
                 "reason" => second_reason
               }
             ]
           } = JSON.decode!(response.resp_body)["error"]

    assert first_path == first.details["path"]
    assert first_reason == first.details["reason"]
    assert first_issue_path == first.details["path"]
    assert first_issue_reason == first.details["reason"]
    assert is_binary(second_reason) and second_reason != ""

    revision = %Vxpipe.Calls.FlowRevision{
      tenant_key: @tenant,
      flow_id: "id",
      revision: 1,
      schema_version: "20261004.01",
      flow_definition: %{},
      source_digest: "digest",
      compiled_metadata: %{},
      validation_errors: errors,
      routes: [],
      telephony_routes: [],
      published_at: nil,
      inserted_at: DateTime.utc_now()
    }

    saved =
      request(:post, @tenant_path, "tenant-key", %{"flow_definition" => %{}}, {:ok, revision})

    assert [
             %{
               "code" => "missing_model_selection",
               "path" => saved_first_path,
               "reason" => saved_first_reason
             },
             %{"code" => "opening_model_conflict", "path" => ["opening_audio", "type"]}
           ] = JSON.decode!(saved.resp_body)["flow"]["validation_errors"]

    assert saved_first_path == first.details["path"]
    assert saved_first_reason == first.details["reason"]

    assert [%{code: "missing_model_selection"}, %{code: "opening_model_conflict"}] =
             Vxpipe.Calls.FlowErrors.validation_errors(errors)

    fetched =
      Vxpipe.Gateway.FlowJSON.read(%{
        flow: revision,
        latest_revision: 1,
        published_revision: nil
      })

    assert [
             %{code: "missing_model_selection", path: fetched_first_path},
             %{code: "opening_model_conflict", path: ["opening_audio", "type"]}
           ] = fetched.flow.validation_errors

    assert fetched_first_path == first.details["path"]

    refute response.resp_body =~ "private"
    refute saved.resp_body =~ "private"
    refute inspect(fetched) =~ "private"
  end

  test "invalid values never appear in field error responses" do
    for source <- [
          put_in(
            source(),
            ["participants", "assistant", "prompt"],
            String.duplicate("secret-prompt", 3000)
          ),
          put_in(source(), ["participants", "__entry__"], %{
            "type" => "entry",
            "opening" => %{
              "type" => "file_url",
              "url" => "https://secret-user:secret-pass@example.com/audio?signature=private"
            }
          })
        ] do
      assert {:error, error} =
               Vxpipe.CallEngine.FlowDefinition.new(source, resource_id: "test", revision: 1)

      response =
        request(
          :post,
          @tenant_path,
          "tenant-key",
          %{"flow_definition" => source},
          {:error, error}
        )

      assert response.status == 422
      assert is_list(JSON.decode!(response.resp_body)["error"]["path"])
      refute response.resp_body =~ "secret-"
      refute response.resp_body =~ "signature="
    end
  end

  test "browser response hooks survive input and authoring failures" do
    for {body, result, status} <- [
          {%{}, nil, 400},
          {%{"flow_definition" => %{}}, {:error, :revision_conflict}, 409}
        ] do
      response = request(:post, @tenant_path, nil, body, result, {__MODULE__, []})
      assert response.status == status
      assert get_resp_header(response, "x-browser-response") == ["preserved"]
    end
  end

  def authenticate(conn, []) do
    conn = register_before_send(conn, &put_resp_header(&1, "x-browser-response", "preserved"))

    {:ok, conn,
     %Principal{tenant_key: @tenant, api_key_id: "synthetic", scopes: MapSet.new([:admin])}}
  end

  defp source do
    %{
      "schema_version" => "20261128.01",
      "incoming_call" => %{"caller" => "caller", "handled_by" => "assistant"},
      "defaults" => %{
        "model_type" => "llm",
        "capabilities" => %{
          "speech_to_text" => %{"provider" => "morse", "model" => "morse"},
          "model_inference" => %{"provider" => "fixture", "model" => "test"},
          "text_to_speech" => %{"provider" => "morse", "model" => "morse"}
        }
      },
      "participants" => %{
        "caller" => %{
          "type" => "human",
          "connection" => %{"service" => "web", "mode" => "receive", "admission" => "start_call"}
        },
        "assistant" => %{"type" => "agent", "prompt" => "Help the caller."}
      }
    }
  end

  defp request(method, path, key, body, result \\ nil, browser_auth \\ nil) do
    options =
      Endpoint.init(
        flow_authoring: [
          enabled: true,
          browser_auth: browser_auth,
          backend: {Vxpipe.Gateway.TestFlowAuthoringBackend, {self(), result}}
        ]
      )

    conn =
      conn(method, path, JSON.encode!(body)) |> put_req_header("content-type", "application/json")

    conn = if key, do: put_req_header(conn, "authorization", "Bearer " <> key), else: conn
    Endpoint.call(conn, options)
  end
end
