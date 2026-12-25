defmodule Vxpipe.Console.IntegrationsDirectory.RequestTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Console.IntegrationsDirectory.Request

  test "builds anonymous versioned requests and normalizes global search" do
    assert {:ok, request} =
             Request.build(:integrations, %{"q" => "  CaLeNdAr  ", "scope" => "tenant"})

    assert request.url ==
             "https://directory.vxpipe.com/v1/integrations"

    assert request.params == %{"q" => "calendar", "scope" => "tenant", "limit" => 20}

    providers =
      Vxpipe.Providers.Registry.catalog()
      |> Enum.filter(fn {_id, capabilities} -> :credential in capabilities end)
      |> Enum.map(&elem(&1, 0))
      |> Enum.sort()
      |> Enum.join(",")

    assert request.headers == [
             {"accept", "application/json"},
             {"x-vxpipe-version", Application.spec(:vxpipe_console, :vsn) |> to_string()},
             {"x-vxpipe-providers", providers}
           ]
  end

  test "category pages preserve opaque cursors and use their own default limit" do
    assert {:ok, request} = Request.build(:categories, %{"cursor" => "opaque+/="})
    {:ok, integrations} = Request.build(:integrations, %{})
    assert request.url == "https://directory.vxpipe.com/v1/categories"
    assert request.headers == integrations.headers
    assert request.params == %{"cursor" => "opaque+/=", "limit" => 100}
  end

  test "search uses the publisher's simple lowercase for dotted capital I" do
    assert {:ok, request} = Request.build(:integrations, %{"q" => "  İ  "})
    assert request.params["q"] == "i"
  end

  test "search limits normalized Unicode codepoints rather than grapheme clusters" do
    assert {:error, :invalid_query} =
             Request.build(:integrations, %{"q" => String.duplicate("e\u0301", 101)})

    for query <- [String.duplicate("e\u0301", 100), "  " <> String.duplicate("a", 200) <> "  "] do
      assert {:ok, _request} = Request.build(:integrations, %{"q" => query})
    end
  end

  test "rejects unsupported parameters instead of forwarding private local data" do
    for params <- [
          %{"tenant_id" => "private"},
          %{"authorization" => "private"},
          %{"providers" => "forged"},
          %{"q" => "search", "category" => "calendar"},
          %{"scope" => "other"},
          %{"limit" => 101},
          %{"limit" => "20"},
          %{"cursor" => String.duplicate("a", 2049)},
          %{"q" => String.duplicate("a", 201)}
        ] do
      assert {:error, :invalid_query} = Request.build(:integrations, params)
    end

    assert {:error, :invalid_query} = Request.build(:categories, %{"q" => "search"})
    assert {:error, :invalid_resource} = Request.build(:unknown, %{})
  end

  test "only accepts an HTTPS origin without credentials, query or path" do
    assert {:ok, request} = Request.build(:categories, %{}, "https://directory.example:8443/")
    assert request.url == "https://directory.example:8443/v1/categories"

    for origin <- [
          "http://directory.example",
          "https://user:secret@directory.example",
          "https://directory.example/path",
          "https://directory.example?token=private",
          "https://directory.example#fragment",
          "https://",
          nil
        ] do
      assert {:error, :invalid_origin} = Request.build(:categories, %{}, origin)
    end
  end

  test "category queries accept exactly the identifier grammar published by the schema" do
    for category <- ["ai", "telephony", "team--calendar", "calendar-", String.duplicate("a", 64)] do
      assert {:ok, request} = Request.build(:integrations, %{"category" => category})
      assert request.params["category"] == category
    end

    for category <- ["1calendar", "-calendar", "calendar_teams", String.duplicate("a", 65)] do
      assert {:error, :invalid_query} = Request.build(:integrations, %{"category" => category})
    end
  end
end
