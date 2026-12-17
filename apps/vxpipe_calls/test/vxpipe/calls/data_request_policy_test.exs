defmodule Vxpipe.Calls.DataRequestPolicyTest do
  use ExUnit.Case, async: true
  alias Vxpipe.Calls.{DataRequestPolicy, EditorToolCatalog}
  alias Vxpipe.CallEngine.Flow.DataRequest

  @url "https://example.com/crm"
  @pin %{
    id: "destination",
    tenant: "demo",
    revision: 1,
    url: @url
  }
  @binding %DataRequest{
    url: @url,
    timeout_seconds: 120,
    retry_limit: 1,
    success_field: %{section: "crm", variable: "found"},
    export_approved: true
  }
  def list(pin, "demo"), do: [Map.put(pin, :private, "excluded")]
  def resolve(pin, "demo", @url), do: {:ok, pin}
  def resolve(_, _, _), do: {:error, :not_found}

  defp options(pin), do: [data_destination_repository: {__MODULE__, pin}]
  defp participant(settings), do: %{tools: %{"data_request" => %{settings: settings}}}
  defp participants, do: %{"intake" => participant(@binding)}

  test "editor receives only the webhook identity without a field list" do
    catalog = EditorToolCatalog.list("demo", options(@pin))
    assert catalog.destinations == [Map.take(@pin, [:id, :url])]

    assert [%{type: "platform", tool: "data_request"}] =
             Enum.filter(catalog.tools, &(&1.tool == "data_request"))

    unconfigured = EditorToolCatalog.list("demo", data_destination_repository: nil)
    refute Map.has_key?(unconfigured, :destinations)
    refute Enum.any?(unconfigured.tools, &(&1.tool == "data_request"))
  end

  test "resolve only explicitly approved exports and the correct tenant and URL" do
    assert {:ok, %{"intake" => %{destination: @pin, settings: @binding}}} =
             DataRequestPolicy.resolve(participants(), "demo", options(@pin))

    for {agents, tenant, pin} <- [
          {participants(), "other", @pin},
          {participants(), "demo", %{@pin | url: "https://example.com/wrong"}},
          {%{"intake" => participant(%{@binding | export_approved: false})}, "demo", @pin}
        ] do
      assert {:error, %{code: :invalid_flow}} =
               DataRequestPolicy.resolve(agents, tenant, options(pin))
    end
  end

  test "agents can share a webhook without declaring writable fields on the URL" do
    other = %{@binding | success_field: %{section: "billing", variable: "paid"}}
    agents = Map.put(participants(), "billing", participant(other))
    assert {:ok, bindings} = DataRequestPolicy.resolve(agents, "demo", options(@pin))
    assert bindings["intake"] == %{destination: @pin, settings: @binding}
    assert bindings["billing"] == %{destination: @pin, settings: other}
  end
end
