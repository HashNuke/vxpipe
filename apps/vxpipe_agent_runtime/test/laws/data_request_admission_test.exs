defmodule Vxpipe.AgentRuntime.CallerAdmissionLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.AgentRuntime.{Session, SessionConfiguration}
  @moduletag :laws

  # Overrides apply to one request worker. Admission retains the same
  # observation across its bounded provider retry.
  laws "a reply-only completion clears both projected and executable tools" do
    law(cue(),
      expects:
        SessionConfiguration.request_options({:tool_result, :reply_only}) ==
          {:tool_result,
           %{
             retry_tool_result?: true,
             tool_registry: %{
               __struct__: Vxpipe.AgentRuntime.ToolRegistry,
               by_name: %{},
               model_tools: [],
               size: 0
             }
           }}
    )

    law(automatic_retry(),
      expects:
        SessionConfiguration.request_options({:engine, :reply_only}) ==
          {:engine,
           %{
             retry_tool_result?: false,
             tool_registry: %{
               __struct__: Vxpipe.AgentRuntime.ToolRegistry,
               by_name: %{},
               model_tools: [],
               size: 0
             }
           }}
    )

    law(ordinary(),
      expects:
        SessionConfiguration.request_options({:tool_result, :standard}) ==
          {:tool_result, %{retry_tool_result?: true}}
    )

    law(timeout(),
      expects:
        SessionConfiguration.request_options(:engine) == {:engine, %{retry_tool_result?: false}}
    )
  end

  # Request construction validates origin. A denied or busy request never reaches admission.
  laws "only the observer of an accepted caller turn can learn its correlation" do
    law(caller(), expects: Session.observable?(:caller, true))
    law(private_feedback(), expects: not Session.observable?(:engine, true))
    law(no_recipient(), expects: not Session.observable?(:caller, false))
  end
end
