defmodule Vxpipe.CallEngine.Flow.PortablePromptBindingsTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.FlowDefinition

  test "portable source and editor agree on the accepted binding shapes" do
    fixture =
      Path.expand("../../../fixtures/typed_prompt_bindings.json", __DIR__)
      |> File.read!()
      |> JSON.decode!()

    for %{"name" => name, "valid" => valid, "text" => text} = example <- fixture["cases"] do
      prefix = "📋 Check the caller’s request carefully before acting.\r\n"

      prompt =
        prefix <>
          text <> " and confirm the result with the caller before ending the conversation."

      mention =
        example
        |> Map.drop(["name", "valid"])
        |> Map.merge(%{"start" => byte_size(prefix), "end" => byte_size(prefix <> text)})

      source =
        fixture["source"]
        |> put_in(["participants", "owner", "prompt"], prompt)
        |> put_in(["participants", "owner", "prompt_mentions"], [mention])

      case FlowDefinition.new(source, resource_id: "support", revision: 1) do
        {:ok, _flow} ->
          assert valid, name

        {:error, error} ->
          refute valid, "#{name}: #{inspect(error)}"
          assert "prompt_mentions" in error.details["path"], name
      end
    end
  end
end
