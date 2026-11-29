defmodule Vxpipe.AgentRuntime.InworldSelectionTest do
  use ExUnit.Case, async: true

  alias Vxpipe.AgentRuntime.{ModelCatalog, ProviderSelection}

  test "the single catalog entry streams on the workspace router with its bound credential" do
    assert {:ok, [%{id: "openai/gpt-5", default: true, tool_support: true}]} =
             ModelCatalog.models("inworld")

    assert {:ok, options} = ProviderSelection.translate("inworld", "openai/gpt-5", %{}, %{})

    assert {:ok, config} =
             Vxpipe.AgentRuntime.Provider.ReqLLM.Config.new([api_key: "fixture"] ++ options)

    assert config.streaming
    assert %LLMDB.Model{provider: :openai} = config.model
    assert config.generation_options[:on_unsupported] == :error
    context = ReqLLM.Context.new([ReqLLM.Context.user("Hello")])

    assert {:ok, request} =
             ReqLLM.Providers.OpenAI.attach_stream(
               config.model,
               context,
               Keyword.put(config.generation_options, :api_key, config.api_key),
               nil
             )

    assert {request.method, request.scheme, request.host, request.path} ==
             {"POST", :https, "api.inworld.ai", "/v1/chat/completions"}

    assert Enum.any?(request.headers, fn {k, v} ->
             String.downcase(k) == "authorization" and v == "Bearer fixture"
           end)

    assert %{"model" => "openai/gpt-5", "stream" => true} = JSON.decode!(request.body)
  end

  test "rejects alternate models and endpoint overrides" do
    for {id, options} <- [
          {"gpt-5", %{}},
          {"openai/gpt-5", %{"base_url" => "https://example.invalid"}}
        ] do
      assert {:error, :invalid_provider_selection} =
               ProviderSelection.translate("inworld", id, %{}, options)
    end
  end
end
