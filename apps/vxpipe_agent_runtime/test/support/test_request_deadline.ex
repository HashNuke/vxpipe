defmodule Vxpipe.AgentRuntime.TestRequestDeadline do
  @moduledoc "Observe and expire one actual request timer after the provider has started."
  import ExUnit.Assertions
  import ExUnit.Callbacks

  def watch(session) when is_pid(session) do
    trace = :trace.session_create(__MODULE__, self(), [])
    on_exit(fn -> :trace.session_destroy(trace) end)
    match = [{[:_, session, {:agent_runtime_request_timeout, :_}, []], [], [{:return_trace}]}]
    1 = :trace.function(trace, {:erlang, :send_after, 4}, match, [:local])
    1 = :trace.process(trace, session, true, [:call])

    fn delay ->
      assert_receive {:trace, ^session, :call,
                      {:erlang, :send_after,
                       [^delay, ^session, {:agent_runtime_request_timeout, token} = message, []]}},
                     1_000

      assert_receive {:trace, ^session, :return_from, {:erlang, :send_after, 4}, timer}, 1_000
      :trace.process(trace, session, false, [:call])
      assert is_reference(token)
      assert %{active_token: ^token, request_timer: ^timer} = :sys.get_state(session)
      remaining = Process.cancel_timer(timer)
      assert is_integer(remaining) and remaining > 0
      send(session, message)
    end
  end
end
