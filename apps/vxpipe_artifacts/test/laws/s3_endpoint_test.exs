defmodule Vxpipe.Artifacts.S3EndpointLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  @moduletag :laws

  @styles (for settings <- [[], [virtual_host: true]] do
             {:ok, options} =
               Vxpipe.Artifacts.S3DocumentConfiguration.build(
                 [bucket: "calls", endpoint: "https://objects.example.test"] ++ settings
               )

             get_in(options, [:client_options, :request_options, :virtual_host])
           end)
  @valid @styles == [false, true]

  laws "custom S3 endpoints" do
    law(virtual_hosting_requires_opt_in(), expects: @valid == true)
  end
end
