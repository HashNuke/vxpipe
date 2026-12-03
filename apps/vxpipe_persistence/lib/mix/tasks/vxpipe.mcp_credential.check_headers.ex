defmodule Mix.Tasks.Vxpipe.McpCredential.CheckHeaders do
  use Mix.Task

  alias Vxpipe.Calls.Repositories
  alias Vxpipe.Persistence.CLI
  alias Vxpipe.Persistence.MCP.ConnectionStore

  @shortdoc "Reports stored custom MCP header issues without revealing secrets"
  @requirements ["app.config"]

  @moduledoc """
  Read-only inventory of stored custom MCP headers for the House migration preflight.

  Scans tenant connections in bounded ID batches. Output contains only public
  connection IDs, lowercased header names and safe reasons; never header values,
  endpoints, tenant keys, secrets or paths. Unreadable credentials are reported
  as generic unreadable findings. Invalid names are never echoed.

  Use --batch-size 1..500 (default 100) and --from-id >= 0 (default 0).
  This command accepts no secret flags or credential payload.
  """

  @impl true
  def run(arguments) do
    {batch_size, from_id} = options!(arguments)

    context =
      case Repositories.fetch([], :mcp_connection_repository) do
        {:ok, {ConnectionStore, context}} when is_list(context) -> context
        _unconfigured -> Mix.raise("MCP credential storage is not configured")
      end

    repo =
      case Keyword.fetch(context, :repo) do
        {:ok, repo} when is_atom(repo) -> repo
        _unconfigured -> Mix.raise("MCP credential storage is not configured")
      end

    case Ecto.Migrator.with_repo(repo, fn started ->
           scan!(Keyword.put(context, :repo, started), from_id, batch_size, 0)
         end) do
      {:ok, _, _} -> :ok
      {:error, _} -> Mix.raise("could not start configured Vxpipe persistence")
    end
  end

  defp scan!(context, cursor, batch_size, checked) do
    %{checked: count, findings: findings, next: next} =
      context |> ConnectionStore.header_compatibility(cursor, batch_size) |> CLI.unwrap!()

    Enum.each(findings, &CLI.output!/1)

    if is_nil(next) do
      CLI.output!(%{checked: checked + count})
    else
      scan!(context, next, batch_size, checked + count)
    end
  end

  defp options!(arguments) do
    case OptionParser.parse(arguments, strict: [batch_size: :integer, from_id: :integer]) do
      {options, [], []} ->
        batch_size = Keyword.get(options, :batch_size, 100)
        from_id = Keyword.get(options, :from_id, 0)

        if batch_size in 1..500 and is_integer(from_id) and from_id >= 0,
          do: {batch_size, from_id},
          else: Mix.raise("batch size must be an integer from 1 to 500 and from-id must be >= 0")

      _invalid ->
        Mix.raise("invalid check-headers arguments; use only --batch-size 1..500 --from-id >= 0")
    end
  end
end
