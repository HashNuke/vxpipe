defmodule Vxpipe.Persistence.FlowSaveTaskTest do
  use Vxpipe.Persistence.DataCase, async: false
  alias Vxpipe.Calls
  alias Vxpipe.Persistence.{FlowStore, CredentialStore}
  alias Mix.Tasks.Vxpipe.Flow.Save

  setup do
    previous = Application.get_env(:vxpipe_calls, Calls)
    shell = Mix.shell()
    Mix.shell(Mix.Shell.Process)

    Application.put_env(
      :vxpipe_calls,
      Calls,
      Keyword.merge(previous || [],
        credential_repository: {CredentialStore, Repo},
        flow_repository: {FlowStore, Repo},
        registries: %{host_tools: %{}}
      )
    )

    on_exit(fn ->
      Mix.shell(shell)

      if previous,
        do: Application.put_env(:vxpipe_calls, Calls, previous),
        else: Application.delete_env(:vxpipe_calls, Calls)
    end)

    {:ok, tenant, _} = Calls.bootstrap_tenant("CLI identity", [:admin])
    %{tenant: tenant}
  end

  @tag :tmp_dir
  test "the ID flag references an existing spec and cannot set the ID of a new one", ctx do
    path = Path.join(ctx.tmp_dir, "source.json")

    source = %{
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
        "assistant" => %{"type" => "agent", "prompt" => "Help."}
      }
    }

    File.write!(path, JSON.encode!(source))
    args = ["--tenant", ctx.tenant.key, "--file", path]
    assert_raise Mix.Error, ~r/not_found/, fn -> Save.run(args ++ ["--flow-id", "new"]) end
    assert {:error, :not_found} = Calls.fetch_flow(ctx.tenant.key, "new", 1)
    Save.run(args)
    assert_receive {:mix_shell, :info, [json]}
    first = JSON.decode!(json)
    id = first["flow_id"]
    assert id =~ ~r/\A[1-9][0-9]*\z/
    Save.run(args ++ ["--flow-id", id])
    assert_receive {:mix_shell, :info, [updated]}
    assert JSON.decode!(updated)["flow_id"] == id
    assert JSON.decode!(updated)["revision"] == 2
  end
end
