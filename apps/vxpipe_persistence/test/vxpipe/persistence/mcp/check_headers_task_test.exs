defmodule Vxpipe.Persistence.MCP.CheckHeadersTaskTest do
  use Vxpipe.Persistence.DataCase, async: false

  import ExUnit.CaptureIO

  alias Vxpipe.Calls.Administration
  alias Vxpipe.Persistence.{CredentialKeyring, CredentialStore}
  alias Vxpipe.Persistence.MCP.ConnectionStore

  setup do
    previous = Application.get_env(:vxpipe_calls, Vxpipe.Calls)
    shell = Mix.shell()
    Mix.shell(Mix.Shell.IO)

    on_exit(fn ->
      Mix.shell(shell)

      if previous,
        do: Application.put_env(:vxpipe_calls, Vxpipe.Calls, previous),
        else: Application.delete_env(:vxpipe_calls, Vxpipe.Calls)
    end)

    {:ok, keyring} = CredentialKeyring.new("old", %{"old" => :crypto.strong_rand_bytes(32)})

    {:ok, tenant, _} =
      Administration.bootstrap_tenant("Header inventory", [:admin],
        credential_repository: {CredentialStore, Repo}
      )

    attributes = %{
      endpoint: "https://mcp.example.test/mcp",
      endpoint_identity: "https://mcp.example.test/mcp",
      directory_id: "calendar",
      server_name: "Calendar",
      auth_method: "bearer",
      catalog: []
    }

    secrets = %{
      "headers" => [
        %{"name" => "TE", "value" => "sensitive-trailer"},
        %{"name" => "X-Key", "value" => " sensitive-key"},
        %{"name" => "MCP-Example", "value" => "internal\ttab"}
      ]
    }

    {:ok, connection} =
      ConnectionStore.create([repo: Repo, keyring: keyring], tenant.key, attributes, secrets)

    context = [repo: Repo, keyring: keyring]

    Application.put_env(:vxpipe_calls, Vxpipe.Calls,
      mcp_connection_repository: {ConnectionStore, context}
    )

    %{tenant: tenant, connection: connection, context: context}
  end

  test "inventory reports affected fields without exposing stored values", data do
    assert Process.whereis(Vxpipe.Persistence.Jobs) == nil

    output =
      capture_io(fn ->
        Mix.Tasks.Vxpipe.McpCredential.CheckHeaders.run(["--batch-size", "1"])
      end)

    assert Process.whereis(Vxpipe.Persistence.Jobs) == nil

    lines =
      output
      |> String.split("\n", trim: true)
      |> Enum.map(&JSON.decode!/1)

    finding = Enum.find(lines, &Map.has_key?(&1, "connection_id"))
    assert finding["connection_id"] == data.connection.id

    assert finding["fields"] == [
             %{"name" => "te", "reason" => "reserved"},
             %{"name" => "x-key", "reason" => "edge_whitespace"}
           ]

    assert %{"checked" => 1} = Enum.find(lines, &Map.has_key?(&1, "checked"))

    refute output =~ "sensitive-trailer"
    refute output =~ "sensitive-key"
    refute output =~ "internal"
    refute output =~ data.tenant.key
    refute output =~ "mcp.example.test"
  end

  test "cold inventory uses the configured repository without starting persistence workers" do
    probe = """
    alias Vxpipe.Persistence.{MCP.ConnectionStore, Repo}
    nil = Process.whereis(Repo)
    nil = Process.whereis(Vxpipe.Persistence.Supervisor)
    Application.put_env(:vxpipe_persistence, :enabled, true)
    Application.put_env(:vxpipe_calls, Vxpipe.Calls,
      mcp_connection_repository: {ConnectionStore, [repo: Repo]})
    Mix.Tasks.Vxpipe.McpCredential.CheckHeaders.run([])
    nil = Process.whereis(Vxpipe.Persistence.Supervisor)
    false = Enum.any?(Application.started_applications(), fn {app, _, _} -> app == :vxpipe_persistence end)
    IO.puts("inventory completed")
    """

    {output, status} =
      System.cmd("mix", ["run", "--no-start", "--no-compile", "--no-deps-check", "-e", probe],
        cd: Path.expand("../../../../../..", __DIR__),
        env: [{"MIX_ENV", "test"}, {"ERL_FLAGS", "+S 2:2"}],
        stderr_to_stdout: true
      )

    assert status == 0
    assert output =~ "inventory completed"
  end

  test "rejects invalid flags without echoing values" do
    for arguments <- [
          ["--token", "private-marker"],
          ["--batch-size", "0"],
          ["--batch-size", "501"],
          ["--from-id", "-1"],
          ["private-marker"]
        ] do
      error =
        assert_raise Mix.Error, fn ->
          Mix.Tasks.Vxpipe.McpCredential.CheckHeaders.run(arguments)
        end

      refute Exception.message(error) =~ "private-marker"
    end
  end

  test "missing storage fails safely without success output", data do
    Application.put_env(:vxpipe_calls, Vxpipe.Calls, [])

    error =
      assert_raise Mix.Error, fn ->
        capture_io(fn -> Mix.Tasks.Vxpipe.McpCredential.CheckHeaders.run([]) end)
      end

    assert Exception.message(error) =~ "MCP credential storage is not configured"
    refute Exception.message(error) =~ data.tenant.key
  end
end
