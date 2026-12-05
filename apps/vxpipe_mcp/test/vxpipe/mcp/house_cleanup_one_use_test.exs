defmodule Vxpipe.MCP.HouseCleanupOneUseTest do
  use ExUnit.Case, async: false

  alias Vxpipe.MCP.{HouseOptions, RuntimeAuthProvider, SessionLifecycle}
  alias Vxpipe.MCP.Test.RuntimeAuthFixture

  @endpoint "https://mcp.example.test/mcp"

  test "preflight and wire admission distinguish preparation from submission for POST and GET" do
    owner = self()

    gate = fn method, stage, nil ->
      send(owner, {method, stage})
      :ok
    end

    {:ok, %{connect: opts}} = HouseOptions.build(endpoint: @endpoint, submission_admission: gate)

    for {http_method, method} <- [{"POST", :post}, {"GET", :get}] do
      ctx = %{http_method: http_method, purpose: :operation}
      assert :ok = opts[:prepare_request].(ctx)
      assert_received {^method, :prepare}
      assert :ok = opts[:admit].(ctx)
      assert_received {^method, :submit}
    end
  end

  test "preparing DELETE leaves the one-use claim available only for DELETE" do
    {admission, permission} = start_grant()

    {:ok, %{connect: options}} =
      HouseOptions.build(endpoint: @endpoint, submission_admission: admission)

    preflight = Keyword.fetch!(options, :prepare_request)
    final = Keyword.fetch!(options, :cleanup_headers)
    context = %{purpose: :cleanup, http_method: "DELETE", cleanup_context: permission}

    for method <- ["POST", "GET"] do
      assert {:error, _} = preflight.(%{context | http_method: method})
      assert {:error, _} = final.(%{context | http_method: method})
    end

    assert :ok = preflight.(context)
    assert :ok = preflight.(context)
    assert {:ok, []} = final.(context)
    assert {:error, _} = preflight.(context)
  end

  test "live cancellation uses ordinary POST credentials and cannot present a retirement grant" do
    owner = self()

    gate = fn :post, stage, nil ->
      send(owner, {:post_admission, stage})
      :ok
    end

    final = provider_cleanup_fn(gate)
    cancel = %{purpose: :cleanup, http_method: "POST", rpc_method: "notifications/cancelled"}
    assert {:ok, [{"authorization", "Bearer synthetic-house-request"}]} = final.(cancel)
    assert_received {:post_admission, :prepare}
    assert_received {:post_admission, :submit}
    assert {:error, _} = final.(Map.put(cancel, :cleanup_context, make_ref()))
    refute_received {:post_admission, _}

    {retiring, permission} = start_grant()
    final = provider_cleanup_fn(retiring)
    assert {:error, _} = final.(cancel)
    assert {:error, _} = final.(Map.put(cancel, :cleanup_context, permission))

    assert {:ok, [{"authorization", "Bearer synthetic-house-cleanup"}]} =
             final.(%{http_method: "DELETE", cleanup_context: permission})
  end

  test "provider cleanup grant authorizes headers exactly once serially" do
    {admission, permission} = start_grant()
    cleanup_fn = provider_cleanup_fn(admission)
    context = %{purpose: :cleanup, http_method: "DELETE", cleanup_context: permission}

    assert {:ok, headers} = cleanup_fn.(context)
    assert {"authorization", "Bearer synthetic-house-cleanup"} in headers

    assert {:error, {:cleanup_denied, :session_retired}} = cleanup_fn.(context)
  end

  test "provider cleanup grant authorizes headers exactly once concurrently" do
    {admission, permission} = start_grant()
    cleanup_fn = provider_cleanup_fn(admission)
    context = %{purpose: :cleanup, http_method: "DELETE", cleanup_context: permission}

    results =
      1..2
      |> Enum.map(fn _ -> Task.async(fn -> cleanup_fn.(context) end) end)
      |> Enum.map(&Task.await(&1, 2_000))

    ok = Enum.filter(results, &match?({:ok, _}, &1))
    denied = Enum.filter(results, &match?({:error, {:cleanup_denied, _}}, &1))

    assert length(ok) == 1
    assert length(denied) == 1
    assert [{"authorization", "Bearer synthetic-house-cleanup"}] = elem(hd(ok), 1)
  end

  test "static cleanup snapshot is one-use against the grant" do
    {admission, permission} = start_grant()

    {:ok, %{connect: connect}} =
      HouseOptions.build(
        endpoint: @endpoint,
        headers: [{"x-workspace", "team"}],
        submission_admission: admission
      )

    cleanup_fn = Keyword.fetch!(connect, :cleanup_headers)
    context = %{purpose: :cleanup, http_method: "DELETE", cleanup_context: permission}

    assert {:ok, [{"x-workspace", "team"}]} = cleanup_fn.(context)
    assert {:error, {:cleanup_denied, :session_retired}} = cleanup_fn.(context)
  end

  test "empty (none) cleanup is one-use against the grant" do
    {admission, permission} = start_grant()

    {:ok, %{connect: connect}} =
      HouseOptions.build(endpoint: @endpoint, submission_admission: admission)

    cleanup_fn = Keyword.fetch!(connect, :cleanup_headers)
    context = %{purpose: :cleanup, http_method: "DELETE", cleanup_context: permission}

    assert {:ok, []} = cleanup_fn.(context)
    assert {:error, {:cleanup_denied, :session_retired}} = cleanup_fn.(context)
  end

  test "saved OAuth cleanup is one-use against the grant" do
    {admission, permission} = start_grant()
    owner = self()

    {:ok, descriptor} =
      RuntimeAuthProvider.init(%{
        tenant: "tenant",
        connection_id: "oauth",
        generation: 1,
        auth_method: "oauth",
        endpoint: @endpoint,
        resolver:
          {RuntimeAuthFixture,
           {owner,
            %{
              request:
                {:ok,
                 %{
                   auth_method: "oauth",
                   token: "synthetic-house-activation",
                   headers: [{"authorization", "Bearer synthetic-house-activation"}]
                 }},
              cleanup: {:ok, %{auth_method: "oauth", token: "synthetic-house-cleanup"}}
            }}}
      })

    {:ok, pinned} = Vxpipe.MCP.OAuthSessionHeaders.init(descriptor)

    {:ok, %{connect: connect}} =
      HouseOptions.build(
        endpoint: @endpoint,
        auth_provider: {Vxpipe.MCP.OAuthSessionHeaders, pinned},
        submission_admission: admission
      )

    cleanup_fn = Keyword.fetch!(connect, :cleanup_headers)
    context = %{purpose: :cleanup, http_method: "DELETE", cleanup_context: permission}

    assert {:ok, headers} = cleanup_fn.(context)
    assert {"authorization", "Bearer synthetic-house-cleanup"} in headers
    assert {:error, {:cleanup_denied, :session_retired}} = cleanup_fn.(context)
  end

  test "replayed or missing cleanup context fails closed without headers" do
    {admission, permission} = start_grant()
    cleanup_fn = provider_cleanup_fn(admission)

    assert {:error, {:cleanup_denied, :session_retired}} =
             cleanup_fn.(%{http_method: "DELETE", cleanup_context: make_ref()})

    assert {:error, {:cleanup_denied, :session_retired}} = cleanup_fn.(%{})

    assert {:ok, _} = cleanup_fn.(%{http_method: "DELETE", cleanup_context: permission})

    assert {:error, {:cleanup_denied, :session_retired}} =
             cleanup_fn.(%{http_method: "DELETE", cleanup_context: permission})
  end

  test "effective denial precedes the lifecycle submit gate for normal requests" do
    owner = self()

    gate = fn method, stage, nil ->
      send(owner, {method, stage})
      :ok
    end

    {:ok, denied} =
      RuntimeAuthProvider.init(%{
        tenant: "tenant",
        connection_id: "connection",
        generation: 1,
        auth_method: "bearer",
        endpoint: @endpoint,
        resolver: {RuntimeAuthFixture, {owner, %{admission: fn -> {:error, :shadowed} end}}}
      })

    {:ok, %{connect: opts}} =
      HouseOptions.build(
        endpoint: @endpoint,
        submission_admission: gate,
        auth_provider: {RuntimeAuthProvider, denied}
      )

    assert {:error, _} = opts[:admit].(%{http_method: "POST", purpose: :operation})
    refute_received {:post, :submit}
  end

  test "effective denial precedes the lifecycle submit gate for cancel POST" do
    owner = self()

    gate = fn :post, stage, nil ->
      send(owner, {:post_admission, stage})
      :ok
    end

    {:ok, denied} =
      RuntimeAuthProvider.init(%{
        tenant: "tenant",
        connection_id: "connection",
        generation: 1,
        auth_method: "bearer",
        endpoint: @endpoint,
        resolver:
          {RuntimeAuthFixture,
           {owner,
            %{
              admission: fn -> {:error, :shadowed} end,
              request:
                {:ok,
                 %{
                   auth_method: "bearer",
                   headers: [{"authorization", "Bearer synthetic-house-request"}]
                 }}
            }}}
      })

    {:ok, %{connect: connect}} =
      HouseOptions.build(
        endpoint: @endpoint,
        submission_admission: gate,
        auth_provider: {RuntimeAuthProvider, denied}
      )

    final = Keyword.fetch!(connect, :cleanup_headers)
    cancel = %{purpose: :cleanup, http_method: "POST", rpc_method: "notifications/cancelled"}

    assert {:error, _} = final.(cancel)
    assert_received {:post_admission, :prepare}
    refute_received {:post_admission, :submit}
  end

  test "effective denial leaves the one-use retirement permission available" do
    {admission, permission} = start_grant()
    owner = self()

    {:ok, denied} =
      RuntimeAuthProvider.init(%{
        tenant: "tenant",
        connection_id: "connection",
        generation: 1,
        auth_method: "bearer",
        endpoint: @endpoint,
        resolver:
          {RuntimeAuthFixture,
           {owner,
            %{
              admission: fn -> {:error, :shadowed} end,
              cleanup:
                {:ok,
                 %{
                   auth_method: "bearer",
                   headers: [{"authorization", "Bearer synthetic-house-cleanup"}]
                 }}
            }}}
      })

    {:ok, %{connect: denied_connect}} =
      HouseOptions.build(
        endpoint: @endpoint,
        submission_admission: admission,
        auth_provider: {RuntimeAuthProvider, denied}
      )

    denied_final = Keyword.fetch!(denied_connect, :cleanup_headers)
    context = %{purpose: :cleanup, http_method: "DELETE", cleanup_context: permission}

    assert {:error, _} = denied_final.(context)

    {:ok, allowed} =
      RuntimeAuthProvider.init(%{
        tenant: "tenant",
        connection_id: "connection",
        generation: 1,
        auth_method: "bearer",
        endpoint: @endpoint,
        resolver:
          {RuntimeAuthFixture,
           {owner,
            %{
              admission: fn -> :ok end,
              cleanup:
                {:ok,
                 %{
                   auth_method: "bearer",
                   headers: [{"authorization", "Bearer synthetic-house-cleanup"}]
                 }}
            }}}
      })

    {:ok, %{connect: allowed_connect}} =
      HouseOptions.build(
        endpoint: @endpoint,
        submission_admission: admission,
        auth_provider: {RuntimeAuthProvider, allowed}
      )

    allowed_final = Keyword.fetch!(allowed_connect, :cleanup_headers)

    assert {:ok, headers} = allowed_final.(context)
    assert {"authorization", "Bearer synthetic-house-cleanup"} in headers
  end

  defp provider_cleanup_fn(admission) do
    {:ok, auth} =
      RuntimeAuthProvider.init(%{
        tenant: "tenant",
        connection_id: "connection",
        generation: 1,
        auth_method: "bearer",
        endpoint: @endpoint,
        resolver:
          {RuntimeAuthFixture,
           {self(),
            %{
              request:
                {:ok,
                 %{
                   auth_method: "bearer",
                   headers: [{"authorization", "Bearer synthetic-house-request"}]
                 }},
              cleanup:
                {:ok,
                 %{
                   auth_method: "bearer",
                   headers: [{"authorization", "Bearer synthetic-house-cleanup"}]
                 }}
            }}}
      })

    {:ok, %{connect: connect}} =
      HouseOptions.build(
        endpoint: @endpoint,
        auth_provider: {RuntimeAuthProvider, auth},
        submission_admission: admission
      )

    Keyword.fetch!(connect, :cleanup_headers)
  end

  defp start_grant do
    integration = spawn(fn -> Process.sleep(:infinity) end)
    host = spawn(fn -> Process.sleep(:infinity) end)
    client = spawn(fn -> Process.sleep(:infinity) end)
    deadline = System.monotonic_time(:millisecond) + 5_000

    {:ok, _} =
      start_supervised(
        {SessionLifecycle,
         [integration: integration, host: host, caller: self(), deadline: deadline]},
        id: make_ref()
      )

    on_exit(fn ->
      Process.exit(integration, :kill)
      Process.exit(host, :kill)
      Process.exit(client, :kill)
    end)

    {:ok, permission} = SessionLifecycle.begin_close(integration, client, self(), deadline)

    admission = fn method, stage, granted ->
      SessionLifecycle.admit(integration, method, stage, granted)
    end

    {admission, permission}
  end
end
