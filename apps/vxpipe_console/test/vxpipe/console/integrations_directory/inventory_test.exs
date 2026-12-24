defmodule Vxpipe.Console.IntegrationsDirectory.InventoryTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Console.IntegrationsDirectory.{Inventory, Page, Request}
  alias Vxpipe.Console.Test.{FakeUserIdentity, OperatorCredentialRepository}

  @tenant "AAAAAAAAAAAAAAAA"
  @supplemental_names [
    "AssemblyAI",
    "Inworld",
    "MiniMax",
    "Mistral",
    "Sarvam",
    "Soniox",
    "TypeSafe"
  ]

  test "a search containing only the hidden MorseCode API yields an empty directory page" do
    item = put_in(provider_row(), ["connection", "provider_id"], "morse_code_api")

    pagination = %{
      "total_items" => 1,
      "start_index" => 1,
      "end_index" => 1,
      "next_cursor" => nil,
      "previous_cursor" => nil
    }

    fetcher = fn _, _ -> {:ok, %{body: %{"items" => [item], "pagination" => pagination}}} end
    opts = options(fetcher, ["morse_code_api"])

    assert {:ok, result} =
             Inventory.list(FakeUserIdentity.principal(), @tenant, %{"q" => "morsecode"}, opts)

    assert result.page["items"] == []
    assert result.connections == []
    assert result.page["pagination"]["total_items"] == 0
    assert result.page["pagination"]["start_index"] == 0
    assert result.page["pagination"]["end_index"] == 0
  end

  test "joins effective local status while sending only public parameters" do
    owner = self()

    fetcher = fn resource, params ->
      send(owner, {:public_request, resource, params})
      {:ok, %{body: %{"items" => [provider_row()]}, etag: nil}}
    end

    assert {:ok, result} =
             Inventory.list(
               FakeUserIdentity.principal(),
               @tenant,
               %{"q" => "google"},
               options(fetcher)
             )

    assert_receive {:public_request, :integrations,
                    %{"q" => "google", "scope" => "tenant", "limit" => 20}}

    assert [%{"connections" => [%{status: :invalid, can_edit: true}]}] = result.page["items"]
    refute inspect(result) =~ "private-payload"
  end

  test "lists existing MiniMax credentials as connected and uses the public card when present" do
    minimax = put_in(provider_row(), ["connection", "provider_id"], "minimax")
    page = %{"items" => [minimax]}
    opts = options(fn _, _ -> {:ok, %{body: page}} end, ["google", "minimax"])

    assert {:ok, %{page: %{"items" => [public]}, local_items: additions}} =
             Inventory.list(FakeUserIdentity.principal(), @tenant, %{"category" => "ai"}, opts)

    assert %{
             "can_connect" => false,
             "capabilities" => [:tts],
             "connections" => [
               %{
                 provider: "minimax",
                 settings: %{"region" => "global"},
                 secret_hints: %{"api_key" => "4321"},
                 last_validated_at: ~U[2026-11-28 10:00:00Z]
               }
             ]
           } = public

    refute Enum.any?(additions, &(&1["connection"]["provider_id"] == "minimax"))

    assert {:ok, %{local_items: connected}} =
             Inventory.list(
               FakeUserIdentity.principal(),
               @tenant,
               %{"category" => "connected"},
               opts
             )

    assert Enum.map(connected, & &1["connection"]["provider_id"]) == ["google", "minimax"]
  end

  test "TypeSafe lists its installed Decisions capability in the public directory and during outages" do
    definition =
      Path.expand("../../../../../../integrations/typesafe.json", __DIR__)
      |> File.read!()
      |> JSON.decode!()

    assert %{
             "name" => "TypeSafe",
             "kind" => "provider",
             "connection" => %{"provider_id" => "jev", "type" => "builtin"}
           } = definition

    row =
      definition
      |> Map.take(
        ~w(name kind connection availability summary website_url documentation_url minimum_vxpipe_version setup_url)
      )
      |> Map.merge(%{"id" => "typesafe", "category_ids" => ["ai"], "revision" => 1})

    page =
      Path.expand(
        "../../../../../../docs/assets/integrations/integrations-directory.search.example.json",
        __DIR__
      )
      |> File.read!()
      |> JSON.decode!()
      |> Map.put("items", [row])
      |> put_in(["query", "q"], "typesafe")
      |> put_in(["pagination", "total_items"], 1)
      |> put_in(["pagination", "end_index"], 1)

    principal = FakeUserIdentity.principal()
    query = %{"q" => "TypeSafe"}
    assert {:ok, request} = Request.build(:integrations, query)
    assert {:ok, ^page} = Page.validate(page, request)
    public = options(fn _, _ -> {:ok, %{body: page}} end)
    offline = options(fn _, _ -> {:error, :unavailable} end)

    assert {:ok, %{page: %{"items" => [listed]}}} =
             Inventory.list(principal, @tenant, query, public)

    assert {:ok, %{fallback_items: [local]}} = Inventory.list(principal, @tenant, query, offline)

    for item <- [listed, local] do
      assert %{
               "name" => "TypeSafe",
               "capabilities" => [:decisions],
               "can_connect" => true,
               "connection" => %{"provider_id" => "jev"}
             } = item
    end
  end

  test "the 0.1.0 catalog supplements public AI results with connectable installed providers" do
    remote = %{"items" => [provider_row()], "pagination" => %{"total_items" => 15}}
    opts = options(fn _, _ -> {:ok, %{body: remote}} end)

    list = fn params ->
      assert {:ok, result} = Inventory.list(FakeUserIdentity.principal(), @tenant, params, opts)
      assert result.page["pagination"] == remote["pagination"]
      assert [%{"connection" => %{"provider_id" => "google"}}] = result.page["items"]
      result.local_items
    end

    for params <- [%{"q" => "Jev"}, %{"q" => "TypeSafe"}] do
      assert [%{"name" => "TypeSafe", "can_connect" => true}] = list.(params)
    end

    assert Enum.map(list.(%{"category" => "ai"}), fn %{"name" => name, "can_connect" => true} ->
             name
           end) == @supplemental_names

    for name <- @supplemental_names do
      assert [%{"name" => ^name, "can_connect" => true}] = list.(%{"q" => name})
    end

    for params <- [
          %{"q" => "sheets"},
          %{"category" => "calendar"},
          %{"category" => "telephony"}
        ] do
      assert [] == list.(params)
    end

    for {previous, start_index} <- [{nil, 1}, {"older", 10}] do
      page =
        put_in(remote, ["pagination"], %{
          "previous_cursor" => previous,
          "start_index" => start_index
        })

      opts = options(fn _, _ -> {:ok, %{body: page}} end)

      assert {:ok, %{local_item_count: 7, local_items: rows}} =
               Inventory.list(
                 FakeUserIdentity.principal(),
                 @tenant,
                 %{"category" => "ai", "cursor" => "opaque"},
                 opts
               )

      assert Enum.map(rows, & &1["name"]) ==
               if(is_nil(previous), do: @supplemental_names, else: [])
    end

    present = put_in(provider_row(), ["connection", "provider_id"], "jev")
    opts = options(fn _, _ -> {:ok, %{body: %{"items" => [present]}}} end)

    assert {:ok, %{local_items: rows}} =
             Inventory.list(FakeUserIdentity.principal(), @tenant, %{"category" => "ai"}, opts)

    assert Enum.map(rows, & &1["name"]) == List.delete(@supplemental_names, "TypeSafe")
  end

  test "unknown local status prevents fetching and never becomes an enabled Connect" do
    options = options(fn _, _ -> flunk("must not fetch directory with unknown local state") end)

    calls = [
      provider_credential_repository:
        {OperatorCredentialRepository, {self(), {:error, :unavailable}}}
    ]

    assert {:error, :connection_status_unavailable} =
             Inventory.list(
               FakeUserIdentity.principal(),
               @tenant,
               %{},
               Keyword.put(options, :calls_options, calls)
             )
  end

  test "directory outages offer installed credential adapters only, without remote pagination" do
    assert {:ok, result} =
             Inventory.list(
               FakeUserIdentity.principal(),
               @tenant,
               %{},
               options(fn _, _ -> {:error, :unavailable} end)
             )

    assert result.directory_status == :unavailable
    assert result.page == nil
    ids = Enum.map(result.fallback_items, & &1["connection"]["provider_id"])
    assert "google" in ids
    assert "twilio" in ids
    refute "morse" in ids
    assert Enum.all?(result.fallback_items, &(&1["kind"] == "provider"))
  end

  test "Connected is local and preserves invalid overrides for management" do
    assert {:ok, result} =
             Inventory.list(
               FakeUserIdentity.principal(),
               @tenant,
               %{"category" => "connected"},
               options(fn _, _ -> flunk("Connected must remain local") end)
             )

    assert result.directory_status == :local

    assert [
             %{
               "connection" => %{"provider_id" => "google"},
               "connections" => [%{status: :invalid}]
             }
           ] = result.local_items
  end

  test "denied tenant access does not reach the public directory" do
    principal = %{
      FakeUserIdentity.principal()
      | account_kind: :member,
        grants: MapSet.new(),
        all_tenant_actions: MapSet.new()
    }

    assert {:error, :forbidden} =
             Inventory.list(
               principal,
               @tenant,
               %{},
               options(fn _, _ -> flunk("unauthorized fetch") end)
             )
  end

  test "saved MCPs stay local during outage and join directory identity", _context do
    saved = %{
      id: "mcp-id",
      tenant_key: @tenant,
      endpoint: "https://mcp.example.test/mcp",
      server_name: "Tools",
      auth_method: "bearer",
      generation: 1,
      status: "connected",
      directory_id: "listed-mcp",
      tool_count: 0
    }

    opts =
      options(fn _, _ -> flunk("local inventory must not fetch") end)
      |> Keyword.put(:mcp_loader, fn _, _, _ -> {:ok, [saved]} end)

    assert {:ok, result} =
             Inventory.list(
               FakeUserIdentity.principal(),
               @tenant,
               %{"category" => "connected"},
               opts
             )

    assert Enum.any?(result.local_items, &(&1["kind"] == "mcp" and &1["name"] == "Tools"))
    assert [%{id: "mcp-id", can_edit: true}] = result.mcp_connections

    row = %{
      "id" => "listed-mcp",
      "kind" => "mcp",
      "revision" => 2,
      "connection" => %{"endpoint" => saved.endpoint}
    }

    opts =
      Keyword.put(opts, :fetcher, fn _, _ ->
        {:ok, %{body: %{"items" => [row], "directory_id" => "public"}}}
      end)

    assert {:ok, result} = Inventory.list(FakeUserIdentity.principal(), @tenant, %{}, opts)

    assert [%{"mcp_connections" => [%{id: "mcp-id"}], "can_connect" => false}] =
             result.page["items"]

    assert [%{"listing" => reference}] = result.page["items"]

    select = %{
      "type" => "select",
      "label" => "Region",
      "options" => [
        %{"label" => "US", "value" => saved.endpoint},
        %{"label" => "EU", "value" => "https://eu.example.test/mcp"}
      ]
    }

    regional =
      Map.merge(row, %{
        "availability" => "available",
        "connection" => %{"endpoint" => select, "authentication" => %{"type" => "bearer"}}
      })

    shortcut =
      Map.merge(regional, %{
        "id" => "shortcut",
        "connection" => %{"endpoint" => %{"type" => "custom"}}
      })

    choices =
      Keyword.put(opts, :fetcher, fn _, _ ->
        {:ok, %{body: %{"items" => [regional, shortcut], "directory_id" => "public"}}}
      end)

    assert {:ok, updated} = Inventory.list(FakeUserIdentity.principal(), @tenant, %{}, choices)

    assert [
             %{
               "listing" => ^reference,
               "can_connect" => true,
               "mcp_connections" => [%{id: "mcp-id"}]
             },
             %{"can_connect" => true} = custom
           ] = updated.page["items"]

    refute Map.has_key?(custom, "listing")
    eu = %{saved | id: "eu", endpoint: "https://eu.example.test/mcp"}

    for {accounts, available} <- [
          {[saved, eu], false},
          {[%{saved | tenant_key: :platform}, eu], true},
          {[%{saved | directory_id: "public/listed-mcp"}], false}
        ] do
      joined = Keyword.put(choices, :mcp_loader, fn _, _, _ -> {:ok, accounts} end)
      assert {:ok, inventory} = Inventory.list(FakeUserIdentity.principal(), @tenant, %{}, joined)

      assert [%{"can_connect" => ^available, "mcp_connections" => matches}, _] =
               inventory.page["items"]

      assert length(matches) == length(accounts)
    end

    assert reference == %{
             "directory_id" => "public",
             "integration_id" => "listed-mcp",
             "entry_revision" => 2,
             "page" => %{"scope" => "tenant", "limit" => 20}
           }

    opts = Keyword.put(opts, :fetcher, fn _, _ -> {:error, :unavailable} end)
    assert {:ok, result} = Inventory.list(FakeUserIdentity.principal(), @tenant, %{}, opts)
    assert [%{id: "mcp-id"}] = result.mcp_connections

    assert Enum.any?(
             result.fallback_items,
             &(&1["mcp_connections"] == [Map.put(saved, :can_edit, true)])
           )

    for {params, expected} <- [
          {%{"q" => "tools"}, ["Tools"]},
          {%{"q" => "missing"}, []},
          {%{"category" => "telephony"}, ["Telnyx", "Twilio"]}
        ] do
      assert {:ok, result} = Inventory.list(FakeUserIdentity.principal(), @tenant, params, opts)
      assert Enum.map(result.fallback_items, & &1["name"]) == expected
    end
  end

  test "unknown MCP status fails closed" do
    opts =
      options(fn _, _ -> flunk("unknown local status must not fetch") end)
      |> Keyword.put(:mcp_loader, fn _, _, _ -> {:error, :unavailable} end)

    assert {:error, :connection_status_unavailable} =
             Inventory.list(FakeUserIdentity.principal(), @tenant, %{}, opts)
  end

  test "accepted directory identity survives an endpoint revision and remains directory scoped" do
    saved = %{
      id: "saved-listed",
      tenant_key: @tenant,
      endpoint: "https://old.example.test/mcp",
      server_name: "Saved name",
      auth_method: "bearer",
      generation: 1,
      status: "connected",
      tool_count: 0,
      directory_id: "public/calendar",
      directory_entry: %{
        "directory_id" => "public",
        "integration_id" => "calendar",
        "revision" => 1
      }
    }

    row = %{
      "id" => "calendar",
      "revision" => 2,
      "kind" => "mcp",
      "connection" => %{"endpoint" => "https://new.example.test/mcp"}
    }

    for {directory, expected} <- [{"public", [saved.id]}, {"other-directory", []}] do
      opts =
        options(fn _, _ -> {:ok, %{body: %{"directory_id" => directory, "items" => [row]}}} end)
        |> Keyword.put(:mcp_loader, fn _, _, _ -> {:ok, [saved]} end)

      assert {:ok, result} = Inventory.list(FakeUserIdentity.principal(), @tenant, %{}, opts)
      [item] = result.page["items"]
      assert Enum.map(item["mcp_connections"], & &1.id) == expected
      assert result.mcp_connections |> hd() |> Map.fetch!(:endpoint) == saved.endpoint
    end
  end

  test "native credential and MCP mutations use their separate permission grants" do
    for action <- ["tenant_api_keys.write", "tenant_services.write"] do
      actions = MapSet.new(["tenant_services.read", action])

      principal = %{
        FakeUserIdentity.principal()
        | account_kind: :member,
          grants: actions,
          all_tenant_actions: actions
      }

      saved = %{id: "saved", endpoint: "https://mcp.example.test/mcp", server_name: "Tools"}

      options =
        options(fn _, _ ->
          {:ok,
           %{
             body: %{
               "items" => [
                 provider_row(),
                 %{"kind" => "provider", "connection" => %{"provider_id" => "openai"}}
               ]
             }
           }}
        end)
        |> Keyword.put(:mcp_loader, fn _, _, _ -> {:ok, [saved]} end)

      assert {:ok, result} = Inventory.list(principal, @tenant, %{}, options)

      assert [%{"connections" => [%{can_edit: native_edit}]}, %{"can_connect" => native_connect}] =
               result.page["items"]

      assert native_edit == (action == "tenant_api_keys.write")
      assert native_connect == (action == "tenant_api_keys.write")
      assert [%{can_edit: mcp_edit}] = result.mcp_connections
      assert mcp_edit == (action == "tenant_services.write")
    end
  end

  test "native capability labels come from installed adapters on local, remote and fallback rows" do
    remote = Map.put(provider_row(), "capabilities", ["telephony", "download_code"])

    for {params, fetcher} <- [
          {%{"category" => "connected"}, fn _, _ -> flunk("connected is local") end},
          {%{}, fn _, _ -> {:ok, %{body: %{"items" => [remote]}}} end},
          {%{}, fn _, _ -> {:error, :unavailable} end}
        ] do
      assert {:ok, result} =
               Inventory.list(FakeUserIdentity.principal(), @tenant, params, options(fetcher))

      rows =
        case result.directory_status do
          :available -> result.page["items"]
          :local -> result.local_items
          :unavailable -> result.fallback_items
        end

      google = Enum.find(rows, &(&1["connection"]["provider_id"] == "google"))
      assert Map.fetch!(google, "capabilities") == [:decisions, :llm, :sts, :stt, :tts]
    end
  end

  test "listed Connect requires tenant write authority, a supported recipe and no saved match" do
    base = %{
      "id" => "calendar",
      "revision" => 1,
      "kind" => "mcp",
      "availability" => "available",
      "connection" => %{"endpoint" => "https://calendar.example.test/mcp"}
    }

    for {recipe, expected} <- [
          {%{"type" => "none"}, true},
          {%{"type" => "bearer"}, true},
          {%{"type" => "basic"}, true},
          {%{"type" => "api_key", "header_name" => "X-Key"}, true},
          {%{"type" => "api_key", "header_name" => "Host"}, false},
          {%{"type" => "oauth2", "registration" => "cimd"}, true},
          {%{"type" => "oauth2", "registration" => "dcr"}, true},
          {%{"type" => "oauth2", "registration" => "discover"}, true},
          {%{"type" => "oauth2", "registration" => "preregistered"}, true},
          {%{"type" => "oauth2", "registration" => "unsupported"}, false}
        ],
        writable <- [true, false],
        retired <- [true, false],
        connected <- [true, false] do
      actions =
        MapSet.new(
          ["tenant_services.read"] ++ if(writable, do: ["tenant_services.write"], else: [])
        )

      principal = %{
        FakeUserIdentity.principal()
        | account_kind: :member,
          grants: actions,
          all_tenant_actions: actions
      }

      row =
        base
        |> put_in(["connection", "authentication"], recipe)
        |> Map.put("availability", if(retired, do: "retired", else: "available"))

      saved = %{id: "saved", endpoint: base["connection"]["endpoint"], server_name: "Saved"}

      opts =
        options(fn _, _ -> {:ok, %{body: %{"directory_id" => "public", "items" => [row]}}} end)
        |> Keyword.put(:mcp_loader, fn _, _, _ -> {:ok, if(connected, do: [saved], else: [])} end)

      assert {:ok, result} = Inventory.list(principal, @tenant, %{}, opts)
      [item] = result.page["items"]
      assert item["can_connect"] == (expected and writable and not retired and not connected)
    end
  end

  test "mixed inherited and tenant MCP rows preserve inherited read-only editability" do
    inherited = %{
      id: "mcp-inherited",
      tenant_key: :platform,
      endpoint: "https://inherited.example.test/mcp",
      server_name: "Inherited",
      can_edit: false
    }

    owned = %{
      id: "mcp-owned",
      tenant_key: @tenant,
      endpoint: "https://owned.example.test/mcp",
      server_name: "Owned"
    }

    loader = fn _, _, _ -> {:ok, [inherited, owned]} end
    fetcher = fn _, _ -> {:ok, %{body: %{"items" => []}}} end

    writer_actions = MapSet.new(["tenant_services.read", "tenant_services.write"])

    writer = %{
      FakeUserIdentity.principal()
      | account_kind: :member,
        grants: writer_actions,
        all_tenant_actions: writer_actions
    }

    reader_actions = MapSet.new(["tenant_services.read"])

    reader = %{
      FakeUserIdentity.principal()
      | account_kind: :member,
        grants: reader_actions,
        all_tenant_actions: reader_actions
    }

    writer_opts =
      options(fetcher)
      |> Keyword.put(:mcp_loader, loader)

    assert {:ok, writer_result} = Inventory.list(writer, @tenant, %{}, writer_opts)

    assert [%{id: "mcp-inherited", can_edit: false}, %{id: "mcp-owned", can_edit: true}] =
             writer_result.mcp_connections

    reader_opts =
      options(fetcher)
      |> Keyword.put(:mcp_loader, loader)

    assert {:ok, reader_result} = Inventory.list(reader, @tenant, %{}, reader_opts)
    assert [%{can_edit: false}, %{can_edit: false}] = reader_result.mcp_connections

    platform_row = %{
      id: "mcp-platform",
      tenant_key: :platform,
      endpoint: "https://platform.example.test/mcp",
      server_name: "Platform"
    }

    platform_bindings = [
      %{
        provider: "google",
        name: "google",
        source: :platform,
        status: :invalid,
        credential_id: "credential-id",
        platform_available: true,
        saved_fields: ["api_key"],
        last_validated_at: nil,
        payload: "private-payload"
      }
    ]

    platform_opts = [
      fetcher: fetcher,
      mcp_loader: fn _, _, _ -> {:ok, [platform_row]} end,
      calls_options: [
        provider_credential_repository:
          {OperatorCredentialRepository,
           {self(), {:ok, %{tenant: nil, bindings: platform_bindings}}}}
      ]
    ]

    assert {:ok, platform_result} =
             Inventory.list(FakeUserIdentity.principal(), :platform, %{}, platform_opts)

    assert [%{id: "mcp-platform", can_edit: true}] = platform_result.mcp_connections
  end

  test "platform disables listed MCP recipe actions while tenant keeps them" do
    row = %{
      "id" => "calendar",
      "revision" => 1,
      "kind" => "mcp",
      "availability" => "available",
      "connection" => %{
        "endpoint" => "https://calendar.example.test/mcp",
        "authentication" => %{"type" => "bearer"}
      }
    }

    body = %{
      "directory_id" => "public",
      "items" => [row],
      "pagination" => %{
        "limit" => 20,
        "total_items" => 1,
        "start_index" => 1,
        "end_index" => 1,
        "next_cursor" => nil,
        "previous_cursor" => nil
      }
    }

    fetcher = fn _, _ -> {:ok, %{body: body}} end

    tenant_opts =
      options(fetcher)
      |> Keyword.put(:mcp_loader, fn _, _, _ -> {:ok, []} end)

    assert {:ok, tenant_result} =
             Inventory.list(FakeUserIdentity.principal(), @tenant, %{}, tenant_opts)

    assert [%{"id" => "calendar", "can_connect" => true, "listing" => reference}] =
             tenant_result.page["items"]

    assert reference["directory_id"] == "public"
    assert reference["page"]["scope"] == "tenant"

    platform_bindings = [
      %{
        provider: "google",
        name: "google",
        source: :platform,
        status: :invalid,
        credential_id: "credential-id",
        platform_available: true,
        saved_fields: ["api_key"],
        last_validated_at: nil,
        payload: "private-payload"
      }
    ]

    platform_opts = [
      fetcher: fetcher,
      mcp_loader: fn _, _, _ -> {:ok, []} end,
      calls_options: [
        provider_credential_repository:
          {OperatorCredentialRepository,
           {self(), {:ok, %{tenant: nil, bindings: platform_bindings}}}}
      ]
    ]

    assert {:ok, platform_result} =
             Inventory.list(FakeUserIdentity.principal(), :platform, %{}, platform_opts)

    assert [%{"id" => "calendar", "can_connect" => false}] = platform_result.page["items"]
    refute Map.has_key?(hd(platform_result.page["items"]), "listing")
  end

  defp options(fetcher, providers \\ ["google"]) do
    binding = %{
      provider: "google",
      name: "google",
      source: :tenant,
      status: :invalid,
      credential_id: "credential-id",
      platform_available: true,
      saved_fields: ["api_key"],
      last_validated_at: nil,
      payload: "private-payload"
    }

    bindings = Enum.map(providers, &%{binding | provider: &1, name: &1})

    bindings =
      Enum.map(bindings, fn
        %{provider: "minimax"} = binding ->
          Map.merge(binding, %{
            settings: %{"region" => "global"},
            secret_hints: %{"api_key" => "4321"},
            last_validated_at: ~U[2026-11-28 10:00:00Z]
          })

        binding ->
          binding
      end)

    [
      fetcher: fetcher,
      mcp_loader: fn _, _, _ -> {:ok, []} end,
      calls_options: [
        provider_credential_repository:
          {OperatorCredentialRepository,
           {self(), {:ok, %{tenant: %{key: @tenant, name: "Tenant"}, bindings: bindings}}}}
      ]
    ]
  end

  defp provider_row, do: %{"kind" => "provider", "connection" => %{"provider_id" => "google"}}
end
