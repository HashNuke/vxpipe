defmodule Vxpipe.Console.DirectoryProvidersLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  @moduletag :laws

  alias Vxpipe.Console.IntegrationsDirectory.Request

  # Snapshot the compiled adapter catalog. No tenant, grants or credentials
  # participate in the anonymous filter, regardless of browsing scope.
  @expected Vxpipe.Providers.Registry.catalog()
            |> Enum.flat_map(fn {id, caps} -> if :credential in caps, do: [id], else: [] end)
            |> Enum.sort()
            |> Enum.join(",")
  @requests (for {resource, params} <- [
                   {:categories, %{}},
                   {:integrations, %{"scope" => "tenant"}},
                   {:integrations, %{"scope" => "platform"}}
                 ] do
               {:ok, request} = Request.build(resource, params)
               request
             end)
  @valid Enum.all?(@requests, &(Map.new(&1.headers)["x-vxpipe-providers"] == @expected))
  @public_origin Enum.all?(@requests, fn request ->
                   request.url == "https://directory.vxpipe.com/v1/" <> request.resource
                 end)

  laws "directory adapter discovery" do
    law(public_directory_in_all_scopes(), expects: @public_origin == true)
    law(public_catalog_in_all_scopes(), expects: @valid == true)
  end
end
