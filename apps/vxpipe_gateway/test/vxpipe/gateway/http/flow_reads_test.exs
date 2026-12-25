defmodule Vxpipe.Gateway.HTTP.FlowReadsTest do
  use ExUnit.Case, async: true

  import Plug.Conn
  import Plug.Test

  alias Vxpipe.Calls.{FlowRevision, FlowSummary, Tenant}
  alias Vxpipe.Gateway.HTTP.Endpoint

  @schema_version Vxpipe.CallEngine.Flow.schema_version()
  @tenant "AAAAAAAAAAAAAAAA"
  @other "BBBBBBBBBBBBBBBB"
  @path "/api/tenants/#{@tenant}/flows"
  @platform "vxpk_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

  test "full tenant and platform keys receive rich bounded summaries" do
    for secret <- ["full-key", @platform] do
      response = request(@path <> "?page=2&page_size=2", secret)
      assert response.status == 200
      assert_received {:list_flows, @tenant, 2, 2}
      assert get_resp_header(response, "cache-control") == ["no-store"]

      assert JSON.decode!(response.resp_body) == %{
               "tenant" => %{"key" => @tenant, "name" => "Example", "timezone" => "Asia/Kolkata"},
               "flows" => [
                 %{
                   "id" => "example",
                   "name" => "Example spec",
                   "latest_revision" => 3,
                   "published_revision" => 2,
                   "call_count" => 4,
                   "updated_at" => "2026-10-15T00:00:00Z"
                 }
               ],
               "pagination" => %{"page" => 2, "page_size" => 2, "total" => 3, "total_pages" => 2}
             }
    end
  end

  test "detail preserves portable source, explicit revision and current publication metadata" do
    for {suffix, expected} <- [{"", 3}, {"?revision=1", 1}] do
      response = request(@path <> "/example" <> suffix, "full-key")
      assert response.status == 200
      assert_received {:fetch_revision, @tenant, "example", ^expected}
      result = JSON.decode!(response.resp_body)["flow"]
      assert result["flow_id"] == "example"
      refute Map.has_key?(result, "source")

      assert result["flow_definition"] == %{
               "schema_version" => @schema_version,
               "name" => "Portable"
             }

      assert result["revision"] == expected
      assert result["latest_revision"] == 3
      assert result["published_revision"] == 2
      assert result["published"] == false
      assert result["validation_errors"] == []
      refute response.resp_body =~ "private-compiled-sentinel"
      refute response.resp_body =~ "tenant_id"
    end
  end

  test "detail embeds cached effective voices for the selected revision without resolving misses" do
    selection = %{
      "provider" => "elevenlabs",
      "credential_name" => "office",
      "model" => "eleven_flash_v2_5",
      "options" => %{"voice" => "saved-voice"}
    }

    source = %{
      "name" => "Portable",
      "defaults" => %{"model_type" => "llm", "capabilities" => %{"text_to_speech" => selection}},
      "participants" => %{
        "historical" => %{"type" => "agent"},
        "inherited" => %{"type" => "agent"},
        "__entry__" => %{"type" => "entry", "opening" => %{"type" => "text", "text" => "Welcome"}}
      }
    }

    row = %{
      provider: "elevenlabs",
      credential_name: "office",
      voice_id: "saved-voice",
      summary: JSON.encode!(%{name: "Cached voice", attributes: []})
    }

    rows = [
      Map.put(row, :field_key, ~s(["inherited","text_to_speech"])),
      Map.put(row, :field_key, ~s(["renamed","text_to_speech"])),
      row |> Map.put(:field_key, ~s(["text_to_speech"])) |> Map.put(:voice_id, "stale"),
      row
      |> Map.put(:field_key, ~s(["__entry__","text_to_speech"]))
      |> Map.put(:summary, "invalid JSON")
    ]

    response =
      request(@path <> "/example?revision=1", nil,
        browser_auth: {__MODULE__, self()},
        revision_source: source,
        summary_rows: rows,
        voice_resolver: fn _, _, _, _, _ -> flunk("detail reached the voice resolver") end
      )

    assert response.status == 200
    spec = JSON.decode!(response.resp_body)["flow"]
    assert spec["flow_definition"] == source
    assert spec["source_digest"] == "digest"
    assert spec["revision"] == 1

    assert spec["voice_summaries"] == %{
             "participants" => %{
               "__entry__" => %{"text_to_speech" => nil},
               "historical" => %{"text_to_speech" => nil},
               "inherited" => %{
                 "text_to_speech" => %{
                   "id" => "saved-voice",
                   "name" => "Cached voice",
                   "provider" => "elevenlabs",
                   "credential_name" => "office",
                   "attributes" => []
                 }
               }
             },
             "defaults" => %{"text_to_speech" => nil}
           }

    assert_received {:fetch_revision, @tenant, "example", 1}
    refute_received {:fetch_revision, _, _, _}
    assert_received {:fetch_voice_summaries, @tenant, "example"}
    refute_received {:voice_summary_upserted, _, _, _, _}
  end

  test "detail distinguishes empty enrichment from an unavailable summary store" do
    path = @path <> "/example"
    result = request(path, "full-key") |> detail()
    assert result["voice_summaries"] == %{"participants" => %{}, "defaults" => %{}}
    refute_received {:fetch_voice_summaries, _, _}

    source = %{
      "defaults" => %{
        "capabilities" => %{
          "text_to_speech" => %{
            "provider" => "elevenlabs",
            "model" => "eleven_flash_v2_5",
            "options" => %{"voice" => "saved-voice"}
          }
        }
      }
    }

    result = request(path, "full-key", revision_source: source) |> detail()

    assert result["voice_summaries"] == %{
             "participants" => %{},
             "defaults" => %{"text_to_speech" => nil}
           }

    for error <- [{:error, :unavailable}, :raise, :exit] do
      result = request(path, "full-key", revision_source: source, summary_rows: error) |> detail()
      assert result["flow_definition"] == source
      refute Map.has_key?(result, "voice_summaries")
    end
  end

  defp detail(conn) do
    assert conn.status == 200
    JSON.decode!(conn.resp_body)["flow"]
  end

  test "voice summaries require read access to the tenant and an explicit revision" do
    path = @path <> "/example/voice-summaries"
    response = request(path <> "?revision=1", nil, browser_auth: {__MODULE__, self()})
    assert response.status == 200
    assert JSON.decode!(response.resp_body) == %{"summaries" => %{}}
    assert_received {:fetch_revision, @tenant, "example", 1}
    assert request(path, "full-key").status == 400
    assert request(path <> "?revision=bad", "full-key").status == 400

    assert request(String.replace(path, @tenant, @other) <> "?revision=1", "full-key").status ==
             403

    refute_received {:fetch_revision, _, _, _}
  end

  test "voice summaries resolve missing rows and echo their identity" do
    key = ~s(["assistant","text_to_speech"])

    resolver = fn _authority, _tenant, scope, voice_id, _options ->
      send(self(), {:voice_resolved, scope, voice_id})
      {:ok, %{"id" => voice_id, "name" => "Morse", "attributes" => []}}
    end

    response =
      request(@path <> "/voice-spec/voice-summaries?revision=3", "full-key",
        voice_resolver: resolver
      )

    assert response.status == 200

    assert JSON.decode!(response.resp_body) == %{
             "summaries" => %{
               key => %{
                 "id" => "morse",
                 "name" => "Morse",
                 "attributes" => [],
                 "provider" => "morse_code_api",
                 "credential_name" => "default"
               }
             }
           }

    assert_received {:voice_resolved, %{provider: "morse_code_api", model: "morse_v1"}, "morse"}
    assert_received {:fetch_voice_summaries, @tenant, "voice-spec"}
    assert_received {:voice_summary_upserted, @tenant, "voice-spec", 3, entry}
    assert entry.field_key == key
    assert entry.provider == "morse_code_api"
    assert entry.voice_id == "morse"
  end

  defp voice_resolver_options(options) do
    case Keyword.fetch(options, :voice_resolver) do
      {:ok, resolver} -> [voice_resolver: resolver]
      :error -> []
    end
  end

  test "auth precedence and scope reject unauthorized reads before repository access" do
    for secret <- [nil, "invalid", "revoked", "vxop_legacy"] do
      assert request(@path, secret).status == 401
    end

    assert request(@path, "calls-key").status == 403
    assert request(String.replace(@path, @tenant, @other), "full-key").status == 403
    assert request(@path <> "/example", "calls-key").status == 403
    refute_received {:list_flows, _, _, _}
    refute_received {:fetch_revision, _, _, _}
    refute_received {:fetch_voice_summaries, _, _}

    browser = {__MODULE__, self()}
    assert request(@path, nil, browser_auth: browser).status == 200
    assert_received :browser_authenticated

    denied =
      request(@path, nil, browser_auth: browser, headers: [{"authorization", "Basic invalid"}])

    assert denied.status == 401
    refute_received :browser_authenticated
  end

  test "new page bounds, missing records and failures use safe errors and keep browser hooks" do
    for query <- ["page=0", "page=2147483648", "page_size=51", "page_size[]=1", "q=x"] do
      response = request(@path <> "?" <> query, nil, browser_auth: {__MODULE__, self()})
      assert response.status == 422
      assert JSON.decode!(response.resp_body)["error"]["code"] == "invalid_page"
      assert get_resp_header(response, "x-browser-response") == ["preserved"]
    end

    refute_received {:list_flows, _, _, _}

    assert request(@path <> "?page=2", "full-key", empty: true).status == 422
    empty = request(@path, "full-key", empty: true)
    assert JSON.decode!(empty.resp_body)["pagination"]["total_pages"] == 0

    for query <- ["revision=0", "revision=2147483648", "revision[]=1", "api_key=x"] do
      assert request(@path <> "/example?" <> query, "full-key").status == 400
    end

    assert request(@path <> "/missing", "full-key").status == 404

    for failure <- [:raised, :returned] do
      response = request(@path, "full-key", failure: failure)
      assert response.status == 503
      refute response.resp_body =~ "private"
    end

    assert request(@path, "full-key", enabled: false).status == 404
  end

  test "mount forwards the read configuration" do
    options =
      Vxpipe.Gateway.HTTP.Mount.init(path_prefix: "/voice", flow_reads: [enabled: true])

    response = conn(:get, "/voice" <> @path) |> Vxpipe.Gateway.HTTP.Mount.call(options)
    assert response.status == 401
    assert response.halted
  end

  def authenticate(conn, observer) do
    send(observer, :browser_authenticated)
    conn = register_before_send(conn, &put_resp_header(&1, "x-browser-response", "preserved"))

    {:ok, conn,
     %Vxpipe.Identity.Principal{
       user_public_id: "user",
       session_public_id: "session",
       account_kind: :member,
       grants: MapSet.new(["flows.read"]),
       assigned_tenants: %{@tenant => :read},
       all_tenant_actions: MapSet.new()
     }}
  end

  def fetch_api_key_by_digest(_context, digest) do
    case Enum.find(["full-key", "calls-key", "revoked"], &(:crypto.hash(:sha256, &1) == digest)) do
      nil ->
        {:error, :not_found}

      secret ->
        {:ok,
         %{
           id: "key",
           tenant_key: @tenant,
           scopes: MapSet.new(if(secret == "calls-key", do: [:calls], else: [:admin])),
           revoked_at: if(secret == "revoked", do: ~U[2026-10-15 00:00:00Z])
         }}
    end
  end

  def authenticate_platform(_context, digest) do
    if digest == :crypto.hash(:sha256, @platform),
      do: {:ok, "platform"},
      else: {:error, :invalid_api_key}
  end

  def list_flows(context, tenant, limit, offset) do
    send(context.observer, {:list_flows, tenant, limit, offset})

    case context.failure do
      :raised ->
        raise "private storage failure"

      :returned ->
        {:error, {:private, "database"}}

      nil ->
        summaries =
          if context.empty,
            do: [],
            else: [
              %FlowSummary{
                id: "example",
                name: "Example spec",
                latest_revision: 3,
                published_revision: 2,
                call_count: 4,
                updated_at: ~U[2026-10-15 00:00:00Z]
              }
            ]

        {:ok,
         {%Tenant{
            key: tenant,
            name: "Example",
            timezone: "Asia/Kolkata",
            inserted_at: ~U[2026-10-15 00:00:00Z]
          }, summaries, if(context.empty, do: 0, else: 3)}}
    end
  end

  def next_revision(_context, _tenant, "missing"), do: {:ok, 1}
  def next_revision(_context, _tenant, _id), do: {:ok, 4}

  def fetch_revision(context, tenant, "voice-spec", version) do
    send(context.observer, {:fetch_revision, tenant, "voice-spec", version})

    {:ok,
     %FlowRevision{
       tenant_key: tenant,
       flow_id: "voice-spec",
       revision: version,
       schema_version: @schema_version,
       source: %{
         "schema_version" => @schema_version,
         "name" => "Portable",
         "defaults" => %{"model_type" => "llm"},
         "participants" => %{
           "assistant" => %{
             "type" => "agent",
             "capabilities" => %{
               "text_to_speech" => %{
                 "provider" => "morse_code_api",
                 "model" => "morse_v1",
                 "credential_name" => "default",
                 "options" => %{"voice" => "morse"}
               }
             }
           }
         }
       },
       source_digest: "digest",
       compiled_metadata: %{private: "private-compiled-sentinel"},
       validation_errors: [],
       routes: [],
       telephony_routes: [],
       published_at: nil,
       inserted_at: ~U[2026-10-15 00:00:00Z]
     }}
  end

  def fetch_revision(context, tenant, id, version) do
    send(context.observer, {:fetch_revision, tenant, id, version})

    {:ok,
     %FlowRevision{
       tenant_key: tenant,
       flow_id: id,
       revision: version,
       schema_version: @schema_version,
       source:
         context.revision_source || %{"schema_version" => @schema_version, "name" => "Portable"},
       source_digest: "digest",
       compiled_metadata: %{private: "private-compiled-sentinel"},
       validation_errors: [],
       routes: [],
       telephony_routes: [],
       published_at: nil,
       inserted_at: ~U[2026-10-15 00:00:00Z]
     }}
  end

  def fetch_published_revision(_context, _tenant, _id), do: {:ok, %{revision: 2}}

  def fetch_voice_summaries(context, tenant, id) do
    send(context.observer, {:fetch_voice_summaries, tenant, id})

    case context.summary_rows do
      :raise -> raise "summary store unavailable"
      :exit -> exit(:summary_store_unavailable)
      {:error, _} = error -> error
      rows -> {:ok, rows}
    end
  end

  def upsert_voice_summary(context, tenant, id, revision, entry) do
    send(context.observer, {:voice_summary_upserted, tenant, id, revision, entry})
    :ok
  end

  defp request(path, secret, options \\ []) do
    context = %{
      observer: self(),
      empty: Keyword.get(options, :empty, false),
      failure: Keyword.get(options, :failure),
      revision_source: Keyword.get(options, :revision_source),
      summary_rows: Keyword.get(options, :summary_rows, [])
    }

    endpoint =
      Endpoint.init(
        flow_reads: [
          enabled: Keyword.get(options, :enabled, true),
          browser_auth: Keyword.get(options, :browser_auth),
          calls_options:
            Enum.map(
              [
                :credential_repository,
                :access_key_repository,
                :admin_repository,
                :flow_repository
              ],
              &{&1, {__MODULE__, context}}
            ) ++ voice_resolver_options(options)
        ]
      )

    headers =
      Keyword.get(
        options,
        :headers,
        if(secret, do: [{"authorization", "Bearer " <> secret}], else: [])
      )

    Endpoint.call(%{conn(:get, path) | req_headers: headers}, endpoint)
  end
end
