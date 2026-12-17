defmodule Vxpipe.Gateway.HTTP.VariablePatchesTest do
  use ExUnit.Case, async: true
  import Plug.Conn
  import Plug.Test
  alias Vxpipe.Calls.PreparedCall
  alias Vxpipe.Gateway.HTTP.Endpoint

  @committed ~U[2026-12-16 12:31:03.123456Z]
  @ended ~U[2026-12-16 12:31:04.567890Z]
  @tenant "AAAAAAAAAAAAAAAA"
  @call "11111111-1111-4111-8111-111111111111"
  @request "22222222-2222-4222-8222-222222222222"
  @path "/api/tenants/#{@tenant}/calls/#{@call}/variables"
  @destination %{
    id: "destination",
    tenant: @tenant,
    revision: 1,
    url: "https://example.com/crm",
    fields: %{"crm" => ["found"]}
  }
  @key "vxdr_" <> String.duplicate("x", 43)
  @response_digest :crypto.hash(:sha256, @key)
  @digest :crypto.hash(:sha256, "example")
  @response_path "/api/data-requests/#{@request}"
  @body %{"variables" => %{"crm" => %{"found" => false}}}

  @target %{
    tenant_id: @tenant,
    call_id: @call,
    room_id: "room",
    incarnation_id: "here",
    participant_key: "origin",
    participant_id: "part_origin",
    activation_id: "act_origin"
  }
  def fetch(_, @response_digest, @request),
    do:
      {:ok,
       %{
         expires_at: ~U[2099-01-01 10:00:00Z],
         destination: @destination,
         target: @target,
         digest: nil,
         receipt: nil
       }}

  def fetch(_, _, _), do: {:error, :not_found}
  def record(_, @destination, _, receipt), do: {:ok, receipt}

  def data_request_target(@destination, @request),
    do: {:ok, @target}

  def data_request_target(_, _), do: {:error, :not_found}

  def fetch_call(_, @tenant, @call),
    do:
      {:ok,
       struct(PreparedCall,
         tenant_key: @tenant,
         id: @call,
         room_id: "room",
         incarnation_id: "here",
         state: :running,
         flow_id: "1",
         incarnation_binding_verified: true,
         plan: %{
           participants: %{"origin" => %{participant_id: "part_origin"}},
           data_requests: %{"origin" => %{destination: @destination}}
         }
       )}

  def fetch_call(_, _, _), do: {:error, :not_found}

  def fetch_api_key_by_digest(_, @digest),
    do: {:ok, %{tenant_key: @tenant, id: "api", revoked_at: nil, scopes: MapSet.new([:calls])}}

  def fetch_api_key_by_digest(_, _), do: {:error, :not_found}
  def fetch(_, @tenant, "api", "1"), do: {:ok, %{"crm" => ["name"]}}

  def patch_variables(principal, id, fields) do
    send(self(), {:write, principal.source, id})

    case fields do
      %{"missing" => true} ->
        {:ok,
         %{
           request_id: id,
           failed_at: @ended,
           failure_reason: :participant_unavailable,
           private: "private"
         }}

      %{"superseded" => true} ->
        {:ok,
         %{
           global_revision: 2,
           request_id: id,
           committed_at: @committed,
           queued_at: nil,
           superseded_at: @ended
         }}

      %{"queued" => true} ->
        {:ok,
         %{
           global_revision: 2,
           request_id: id,
           committed_at: @committed,
           queued_at: @ended,
           superseded_at: nil
         }}

      %{"error" => value} ->
        {:error, String.to_existing_atom(value)}

      _ ->
        {:ok,
         %{
           committed_at: @committed,
           queued_at: nil,
           superseded_at: nil,
           request_id: if(principal.source == :data_request, do: id),
           success: if(principal.source == :data_request, do: false),
           global_revision: 2,
           section_revisions: %{"crm" => 1},
           event_id: "evt",
           private: "private"
         }}
    end
  end

  defp request(query, opts \\ []) do
    calls = [
      data_request_repository: {__MODULE__, nil},
      credential_repository: {__MODULE__, nil},
      variable_grant_repository: {__MODULE__, nil},
      call_repository: {__MODULE__, nil},
      variable_writer: __MODULE__
    ]

    options =
      Endpoint.init(
        call_admission: [
          enabled: Keyword.get(opts, :enabled, true),
          backend: {Vxpipe.Gateway.CallAdmission, calls}
        ],
        cors: [allowed_origins: ["https://example.com"]]
      )

    req =
      conn(
        Keyword.get(opts, :method, :post),
        Keyword.get(opts, :path, @response_path) <> query,
        JSON.encode!(Keyword.get(opts, :body, @body))
      )
      |> put_req_header("content-type", "application/json")
      |> put_req_header("origin", "https://example.com")

    req =
      case Keyword.get(opts, :key, @key) do
        nil -> req
        key -> put_req_header(req, "authorization", "Bearer " <> key)
      end

    req = if opts[:id], do: put_req_header(req, "idempotency-key", opts[:id]), else: req
    Endpoint.call(req, options)
  end

  test "a callback for an absent participant returns a failure timestamp without a commit or decision" do
    response = request("", body: %{"variables" => %{"missing" => true}})
    assert response.status == 200

    assert JSON.decode!(response.resp_body) == %{
             "request_id" => @request,
             "failed_at" => DateTime.to_iso8601(@ended),
             "failure_reason" => "participant_unavailable"
           }
  end

  test "a response uses only the URL ID, authorization and variables and requests notification on commit" do
    response = request("")
    assert response.status == 202
    assert get_resp_header(response, "cache-control") == ["no-store"]
    assert get_resp_header(response, "access-control-allow-origin") == []

    assert JSON.decode!(response.resp_body) == %{
             "committed_at" => DateTime.to_iso8601(@committed),
             "queued_at" => nil,
             "superseded_at" => nil,
             "global_revision" => 2,
             "section_revisions" => %{"crm" => 1},
             "request_id" => @request,
             "success" => false,
             "event_id" => "evt"
           }

    assert_received {:write, :data_request, @request}
    assert request("", id: @request).status == 202
    assert_received {:write, :data_request, @request}
    assert request("", id: "other").status == 422
    for query <- ["?live=1", "?live=0", "?call_id=x"], do: assert(request(query).status == 422)
    assert request("", body: Map.put(@body, "live", true)).status == 422
    assert request("", body: Map.put(@body, "request_id", @request)).status == 422
    assert request("", path: "/api/data-requests/#{@call}").status == 404
    assert request("", path: "/api/data-requests/bad").status == 404
    refute_received {:write, _, _}
  end

  test "the committed result can be superseded before delivery" do
    response = request("", body: %{"variables" => %{"superseded" => true}})
    assert response.status == 200

    assert JSON.decode!(response.resp_body) == %{
             "request_id" => @request,
             "global_revision" => 2,
             "committed_at" => DateTime.to_iso8601(@committed),
             "superseded_at" => DateTime.to_iso8601(@ended),
             "queued_at" => nil
           }
  end

  test "an acknowledged response includes its original commit and queue time" do
    response = request("", body: %{"variables" => %{"queued" => true}})
    assert response.status == 200

    assert JSON.decode!(response.resp_body) == %{
             "request_id" => @request,
             "global_revision" => 2,
             "committed_at" => DateTime.to_iso8601(@committed),
             "queued_at" => DateTime.to_iso8601(@ended),
             "superseded_at" => nil
           }
  end

  test "ordinary API writes require explicit grants, are silent and require a retry key" do
    fields = %{"variables" => %{"crm" => %{"name" => "Example"}}}
    opts = [method: :patch, path: @path, key: "example", body: fields]
    assert request("", opts).status == 422
    opts = Keyword.put(opts, :id, "writer-retry")
    response = request("", opts)
    assert response.status == 200
    assert_received {:write, :api, "writer-retry"}
    assert JSON.decode!(response.resp_body)["committed_at"] == DateTime.to_iso8601(@committed)

    for field <- ["queued_at", "superseded_at", "notification"],
        do: refute(response.resp_body =~ field)

    refute response.resp_body =~ "writer-retry"
    refute response.resp_body =~ "request_id"
    refute response.resp_body =~ "private"
    assert request("?live=1", opts).status == 422
    assert request("", Keyword.put(opts, :key, @key)).status == 401

    assert request("", Keyword.put(opts, :body, Map.put(fields, "request_id", @request))).status ==
             422

    refute_received {:write, _, _}
  end

  test "errors are bounded and access has no browser fallback" do
    assert request("", enabled: false).status == 404
    assert request("", key: nil).status == 401
    assert request("", key: "bad").status == 401
    assert request("", key: "example").status == 401

    for {error, expected} <- [
          forbidden: 403,
          not_found: 404,
          conflict: 409,
          expired: 410,
          invalid_patch: 422,
          unavailable: 503,
          overloaded: 503
        ] do
      response = request("", body: %{@body | "variables" => %{"error" => Atom.to_string(error)}})
      assert response.status == expected
      refute response.resp_body =~ @key
      assert JSON.decode!(response.resp_body)["error"]["retryable"] == (expected == 503)
    end
  end
end
