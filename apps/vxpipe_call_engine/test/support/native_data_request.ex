defmodule Vxpipe.CallEngine.TestNativeDataRequest do
  @moduledoc false

  def response(value \\ "private-reference") do
    {:ok, input} =
      Vxpipe.AgentRuntime.Input.platform(
        :call_variables_updated,
        %{
          "event_id" => "update_1",
          "request_id" => "84c6848e-dab5-4807-92e2-d38fb3b41cdb",
          "global_revision" => 1,
          "success" => true,
          "changes" => %{"crm" => %{"reference" => value, "found" => true}}
        },
        :listener
      )

    input
  end
end
