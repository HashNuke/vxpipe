defmodule Mix.Tasks.Vxpipe.Flow.Save do
  use Mix.Task

  alias Vxpipe.Persistence.CLI

  @shortdoc "Saves an immutable flow draft revision"
  @requirements ["app.config"]

  @impl true
  def run(arguments) do
    options =
      CLI.options!(
        arguments,
        [tenant: :string, file: :string, flow_id: :string],
        [:tenant, :file]
      )

    CLI.ensure_ready!()
    flow_definition = options |> Keyword.fetch!(:file) |> CLI.read_json_file!()

    workflow_options =
      case Keyword.get(options, :flow_id) do
        nil -> []
        flow_id -> [flow_id: flow_id]
      end

    revision =
      Vxpipe.Calls.save_authorized_flow(
        Vxpipe.Calls.InstallationOperator.authority(),
        Keyword.fetch!(options, :tenant),
        flow_definition,
        workflow_options
      )
      |> CLI.unwrap!()

    CLI.output!(CLI.revision_summary(revision))
  end
end
