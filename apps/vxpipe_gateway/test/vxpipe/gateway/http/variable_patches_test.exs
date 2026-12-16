defmodule Vxpipe.Gateway.HTTP.VariablePatchesTest do
  use ExUnit.Case, async: true
  import Plug.Conn
  import Plug.Test
  alias Vxpipe.Calls.PreparedCall
  alias Vxpipe.Gateway.HTTP.Endpoint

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
  @key "vxd_" <> String.duplicate("x", 43)
  @digest :crypto.hash(:sha256, "example")
  @body %{"request_id" => @request, "variables" => %{"crm" => %{"found" => false}}}

  def authenticate(_, @tenant, @key), do: {:ok, @destination}
  def authenticate(_, _, _), do: {:error, :unauthorized}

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
         plan: %{data_requests: %{"origin" => %{destination: @destination}}}
       )}

  def fetch_call(_, _, _), do: {:error, :not_found}

  def fetch_api_key_by_digest(_, @digest),
    do: {:ok, %{tenant_key: @tenant, id: "api", revoked_at: nil, scopes: MapSet.new([:calls])}}

  def fetch_api_key_by_digest(_, _), do: {:error, :not_found}
  def fetch(_, @tenant, "api", "1"), do: {:ok, %{"crm" => ["name"]}}

  def patch_variables(principal, id, fields) do
    send(self(), {:write, principal.live, id})

    case fields do
      %{"error" => value} ->
        {:error, String.to_existing_atom(value)}

      _ ->
        {:ok,
         %{
           notification: if(principal.live, do: :pending, else: :not_requested),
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
      data_destination_repository: {__MODULE__, nil},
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
      conn(:patch, @path <> query, JSON.encode!(Keyword.get(opts, :body, @body)))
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

  test "only an explicit single live=1 opts the write into agent continuation" do
    for query <- ["", "?live=0"] do
      response = request(query)
      assert response.status == 200
      assert get_resp_header(response, "cache-control") == ["no-store"]
      assert get_resp_header(response, "access-control-allow-origin") == []

      assert JSON.decode!(response.resp_body) == %{
               "notification" => "not_requested",
               "global_revision" => 2,
               "section_revisions" => %{"crm" => 1},
               "request_id" => @request,
               "success" => false,
               "event_id" => "evt"
             }

      assert_received {:write, false, @request}
    end

    response = request("?live=1")
    assert response.status == 202
    assert JSON.decode!(response.resp_body)["notification"] == "pending"
    assert_received {:write, true, @request}

    for query <- ["?live=true", "?live", "?live=1&live=0", "?live=1&live=1"] do
      assert request(query).status == 422
    end

    assert request("", body: Map.put(@body, "live", true)).status == 422
    refute_received {:write, _, _}
  end

  test "ordinary API writes take their retry key only from the header" do
    fields = %{"variables" => %{"crm" => %{"name" => "Example"}}}
    assert request("", key: "example", body: fields).status == 422

    for {query, status, live} <- [{"", 200, false}, {"?live=1", 202, true}] do
      response = request(query, key: "example", body: fields, id: "writer-retry")
      assert response.status == status
      assert_received {:write, ^live, "writer-retry"}
      refute response.resp_body =~ "writer-retry"
      refute response.resp_body =~ "request_id"
      refute response.resp_body =~ "private"
    end
  end

  test "errors are bounded and access has no browser fallback" do
    assert request("", enabled: false).status == 404
    assert request("", key: nil).status == 401
    assert request("", key: "bad").status == 401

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
