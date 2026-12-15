defmodule Vxpipe.Providers.Telnyx.SIPLoginTest do
  use ExUnit.Case, async: true
  alias Vxpipe.Providers.Telnyx.SIPLogin

  test "a truncated carrier directory does not report a password mismatch" do
    Req.Test.stub(__MODULE__, fn conn ->
      page = Plug.Conn.fetch_query_params(conn).query_params["page"]["number"]
      send(self(), {:page, page})
      Req.Test.json(conn, %{data: [], meta: %{total_pages: 11}})
    end)

    assert {:error, :telnyx_connection_unavailable} =
             SIPLogin.verify(
               %{"api_key" => "synthetic"},
               %{username: "name", password: "example-secret"},
               plug: {Req.Test, __MODULE__}
             )

    assert_received {:page, "10"}
    refute_received {:page, "11"}
  end
end
