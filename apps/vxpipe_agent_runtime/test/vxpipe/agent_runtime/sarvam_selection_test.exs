defmodule Vxpipe.AgentRuntime.SarvamSelectionTest do
  use ExUnit.Case, async: true

  alias Vxpipe.AgentRuntime.{ModelCatalog, ProviderSelection}

  test "the single catalog entry streams on the Sarvam endpoint with its bound credential" do
    assert {:ok, [%{id: "sarvam-105b", default: true, tool_support: true}]} =
             ModelCatalog.models("sarvam")

    assert {:ok, options} = ProviderSelection.translate("sarvam", "sarvam-105b", %{}, %{})

    assert {:ok, config} =
             Vxpipe.AgentRuntime.Provider.ReqLLM.Config.new([api_key: "fixture"] ++ options)

    assert config.streaming
    assert %LLMDB.Model{provider: :openai} = config.model
    assert config.generation_options[:on_unsupported] == :error
    context = ReqLLM.Context.new([ReqLLM.Context.user("Hello")])

    assert {:ok, request, _http_context, _canonical} =
             ReqLLM.Streaming.FinchClient.build_stream_request(
               ReqLLM.Providers.OpenAI,
               config.model,
               context,
               Keyword.put(config.generation_options, :api_key, config.api_key),
               nil
             )

    assert {request.method, request.scheme, request.host, request.path} ==
             {"POST", :https, "api.sarvam.ai", "/v2/chat/completions"}

    assert Enum.any?(request.headers, fn {k, v} ->
             String.downcase(k) == "authorization" and v == "Bearer fixture"
           end)

    assert %{"model" => "sarvam-105b", "stream" => true, "reasoning_effort" => nil} =
             JSON.decode!(request.body)
  end

  test "rejects alternate models and endpoint overrides" do
    for {id, options} <- [
          {"gpt-5", %{}},
          {"sarvam-105b", %{"base_url" => "https://example.invalid"}}
        ] do
      assert {:error, :invalid_provider_selection} =
               ProviderSelection.translate("sarvam", id, %{}, options)
    end
  end
end
