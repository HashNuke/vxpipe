defmodule Mix.Tasks.Vxpipe.WebhookKey.Reencrypt do
  use Mix.Task
  alias Vxpipe.Persistence.{CLI, Repo, TenantWebhookKeys}

  @requirements ["app.config"]
  @shortdoc "Re-encrypts one bounded batch of tenant webhook signing keys"

  @moduledoc """
  Re-encrypts stored webhook signing keys with the active installation key.
  Tenant signing keys, versions, overlapping signatures and callback tokens stay unchanged.

  Use --batch-size 1..500 (default 100). Keep both encryption keys available
  across every writer and reader until remaining_by_key is empty across all stores.
  Busy rows are skipped and remain in the counts. A failed batch rolls back.
  """

  @impl true
  def run(arguments) do
    size =
      case OptionParser.parse(arguments, strict: [batch_size: :integer]) do
        {[], [], []} -> 100
        {[batch_size: n], [], []} when n in 1..500 -> n
        _ -> Mix.raise("use only --batch-size 1..500")
      end

    CLI.ensure_ready!()

    Repo
    |> TenantWebhookKeys.configured()
    |> TenantWebhookKeys.reencrypt(size)
    |> CLI.unwrap!()
    |> CLI.output!()
  end
end
