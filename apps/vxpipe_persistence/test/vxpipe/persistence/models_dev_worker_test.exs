defmodule Vxpipe.Persistence.ModelsDevWorkerTest do
  use Vxpipe.Persistence.DataCase, async: false
  alias Vxpipe.Persistence.{ModelsDevWorker, ProviderCatalogStore, Repo}
  alias Vxpipe.AgentRuntime.{ModelCatalog, ProviderSelection}

  test "one conditional fetch updates supported provider rows and preserves them after failure" do
    fixture = File.read!(Path.expand("../../fixtures/catalog/models-dev.json", __DIR__))
    start_supervised!(ModelsDevWorker.validator_child_spec())
    start_supervised!({Oban, name: Vxpipe.Persistence.Jobs, repo: Repo, testing: :manual})
    assert ModelsDevWorker.refresh_needed?(Repo)
    assert :ok = ModelsDevWorker.enqueue_missing()
    assert :ok = ModelsDevWorker.enqueue_missing()
    assert [%Oban.Job{args: %{}}] = Repo.all(Oban.Job)

    assert :ok =
             ModelsDevWorker.refresh(Repo, fn [] ->
               {:ok, %Req.Response{status: 200, body: fixture, headers: %{"etag" => ["v1"]}}}
             end)

    refute ModelsDevWorker.refresh_needed?(Repo)

    for provider <- ["fireworks", "zenmux", "google"] do
      assert {:ok, row} = ProviderCatalogStore.fetch(Repo, "llm_models:" <> provider, 1)
      refute row.value =~ "cost"

      assert {:ok, [%{id: "latest", context_limit: 16384}]} =
               ModelCatalog.models(provider, {ProviderCatalogStore, Repo})
    end

    assert {:ok, record} = ModelCatalog.resolve("google", "latest", {ProviderCatalogStore, Repo})
    previous = Application.get_env(:vxpipe_agent_runtime, :provider_catalog_repository)

    Application.put_env(
      :vxpipe_agent_runtime,
      :provider_catalog_repository,
      {ProviderCatalogStore, Repo}
    )

    on_exit(fn ->
      if previous,
        do: Application.put_env(:vxpipe_agent_runtime, :provider_catalog_repository, previous),
        else: Application.delete_env(:vxpipe_agent_runtime, :provider_catalog_repository)
    end)

    assert {:ok, config} =
             Vxpipe.AgentRuntime.Provider.ReqLLM.new(api_key: "fixture", model: "google:latest")

    assert config.model.limits.context == 16384
    assert record.capabilities.streaming.tool_calls and record.capabilities.tools.enabled

    for invalid <- [[], Map.delete(Jason.decode!(fixture), "zenmux")] do
      assert {:error, :invalid_catalog} =
               ModelsDevWorker.refresh(Repo, fn _ ->
                 {:ok, %Req.Response{status: 200, body: Jason.encode!(invalid)}}
               end)
    end

    assert :miss = ProviderCatalogStore.fetch(Repo, "llm_models:other", 1)

    assert :ok =
             ModelsDevWorker.refresh(Repo, fn [{"if-none-match", "v1"}] ->
               {:ok, %Req.Response{status: 304}}
             end)

    assert {:error, _} =
             ModelsDevWorker.refresh(Repo, fn _ -> {:ok, %Req.Response{status: 503}} end)

    assert {:ok, %{value: value}} = ProviderCatalogStore.fetch(Repo, "llm_models:google", 1)
    assert value =~ "latest"

    assert :ok =
             ModelsDevWorker.refresh(Repo, fn [{"if-none-match", "v1"}] ->
               {:ok, %Req.Response{status: 200, body: fixture, headers: %{"etag" => ["v2"]}}}
             end)

    assert {:ok, %{value: ^value}} = ProviderCatalogStore.fetch(Repo, "llm_models:google", 1)
  end

  test "invalid feed records are excluded individually from stored provider rows" do
    start_supervised!(ModelsDevWorker.validator_child_spec())

    catalog =
      File.read!(Path.expand("../../fixtures/catalog/models-dev.json", __DIR__))
      |> Jason.decode!()

    bad =
      catalog["zenmux"]["models"]["latest"]
      |> Map.put("id", "broken")
      |> put_in(["limit", "context"], "bad")

    catalog = put_in(catalog, ["zenmux", "models", "broken"], bad)

    assert :ok =
             ModelsDevWorker.refresh(Repo, fn _ ->
               {:ok, %Req.Response{status: 200, body: Jason.encode!(catalog)}}
             end)

    for provider <- ~w(openai zenmux mistral) do
      assert {:ok, row} = ProviderCatalogStore.fetch(Repo, "llm_models:" <> provider, 1)
      assert [%{"id" => "latest"}] = Jason.decode!(row.value)["models"]
      assert {:ok, _models} = ModelCatalog.models(provider, {ProviderCatalogStore, Repo})
    end
  end

  describe "execution metadata on models.dev rows" do
    setup do
      start_supervised!(ModelsDevWorker.validator_child_spec())

      fixture =
        File.read!(Path.expand("../../fixtures/catalog/models-dev.json", __DIR__))
        |> Jason.decode!()

      # Reuse the fixture's reasoning/tool model with each production recommended ID.
      defaults = %{
        "openai" => "gpt-5",
        "google" => "gemini-2.5-flash",
        "zenmux" => "openai/gpt-5",
        "deepseek" => "deepseek-flash",
        "mistral" => "mistral-small-latest",
        "openrouter" => "google/gemini-3.5-flash-lite",
        "fireworks" => "accounts/fireworks/models/nemotron-lightning-3p5-30b-a3b"
      }

      catalog =
        Enum.reduce(defaults, fixture, fn {provider, id}, acc ->
          source = if provider == "fireworks", do: "fireworks-ai", else: provider
          model = Map.put(acc[source]["models"]["latest"], "id", id)
          put_in(acc, [source, "models", id], model)
        end)

      id = "gpt-5.4"

      catalog =
        put_in(
          catalog,
          ["openai", "models", id],
          Map.put(fixture["openai"]["models"]["latest"], "id", id)
        )

      assert :ok =
               ModelsDevWorker.refresh(Repo, fn _ ->
                 {:ok, %Req.Response{status: 200, body: Jason.encode!(catalog)}}
               end)

      %{repository: {ProviderCatalogStore, Repo}, defaults: defaults}
    end

    test "known OpenAI reasoning models keep execution hints and current feed limits", %{
      repository: repo
    } do
      assert {:ok, model} = ModelCatalog.resolve("openai", "gpt-5", repo)

      assert {:ok, opts} =
               ProviderSelection.translate("openai", model, %{"max_tokens" => 123}, %{})

      assert opts[:generation_options][:max_completion_tokens] == 123
      assert {:ok, bundled} = LLMDB.model({:openai, "gpt-5"})

      for key <- ~w(wire constraints reasoning_options),
          do: assert(model.extra[key] == bundled.extra[key])

      assert model.limits.context == 16384
      assert {:ok, models} = ModelCatalog.models("openai", repo)
      assert Enum.any?(models, &(&1.id == "gpt-5" and &1.default))
    end

    test "an incomplete bundled entry also gets the OpenAI reasoning token key", %{
      repository: repo
    } do
      assert {:ok, bundled} = LLMDB.model({:openai, "gpt-5.4"})
      assert is_nil(get_in(bundled.extra || %{}, ["constraints", "token_limit_key"]))
      assert {:ok, model} = ModelCatalog.resolve("openai", "gpt-5.4", repo)
      assert {:ok, opts} = ProviderSelection.translate("openai", model, %{}, %{})
      assert opts[:generation_options][:max_completion_tokens] == 4096
    end

    test "unbundled OpenAI reasoning models accept completion tokens and are listed", %{
      repository: repo
    } do
      assert {:error, _} = LLMDB.model({:openai, "latest"})
      assert {:ok, model} = ModelCatalog.resolve("openai", "latest", repo)

      assert {:ok, opts} =
               ProviderSelection.translate("openai", model, %{"max_tokens" => 123}, %{})

      assert opts[:generation_options][:max_completion_tokens] == 123
      assert {:ok, models} = ModelCatalog.models("openai", repo)
      assert Enum.any?(models, &(&1.id == "latest"))
    end

    test "every provider lists and marks its recommended model when present in the feed", %{
      repository: repo,
      defaults: defaults
    } do
      for {provider, id} <- defaults do
        assert {:ok, cached} = ModelCatalog.models(provider, repo)
        assert [%{id: ^id}] = Enum.filter(cached, & &1.default)
      end
    end
  end

  test "a previously stored invalid record cannot hide a valid model" do
    good = %{
      "id" => "latest",
      "name" => "Latest",
      "limits" => %{"context" => 10, "output" => 1},
      "modalities" => %{"input" => ["text"], "output" => ["text"]},
      "tool_call" => true,
      "reasoning" => false
    }

    zero = good |> Map.put("id", "zero") |> put_in(["limits", "output"], 0)
    value = Jason.encode!(%{models: [zero, nil, %{"limits" => 5}, good]})
    assert :ok = ProviderCatalogStore.put(Repo, "llm_models:openai", 1, value, DateTime.utc_now())
    repo = {ProviderCatalogStore, Repo}
    assert {:ok, [%{id: "latest"}]} = ModelCatalog.models("openai", repo)
    assert {:error, :model_not_found} = ModelCatalog.resolve("openai", "zero", repo)
    assert {:ok, %{id: "latest"}} = ModelCatalog.resolve("openai", "latest", repo)
  end
end
