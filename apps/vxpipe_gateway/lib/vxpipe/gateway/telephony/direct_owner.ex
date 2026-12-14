defmodule Vxpipe.Gateway.Telephony.DirectOwner do
  @moduledoc "A monitored peer for one direct leg. Only a terminal event confirms hangup."

  @deadline_ms 5_000

  def attach(owner, direction, binding) when is_pid(owner) do
    monitor = Process.monitor(owner)
    send(owner, {:telephony_attached, direction, binding})
    {owner, monitor}
  end

  def request_end({owner, monitor}, binding, reason) do
    send(owner, {:telephony_end, self(), binding.remote_attempt_id, reason})
    Process.send_after(self(), {:direct_end_timeout, monitor}, @deadline_ms)
  end

  def cleanup_deadline, do: Process.send_after(self(), :direct_cleanup_timeout, @deadline_ms)
end
