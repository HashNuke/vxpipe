defmodule Vxpipe.Console.TestCallInspectionBackend do
  @moduledoc false

  @behaviour Vxpipe.Console.CallInspectionBackend

  alias Vxpipe.Calls.UsageReport

  @impl true
  def list_calls({observer, responses}, principal, options) do
    send(observer, {:list_calls, principal, options})
    Map.fetch!(responses, :list_calls)
  end

  @impl true
  def inspect_call({observer, responses}, principal, call_id, options) do
    send(observer, {:inspect_call, principal, call_id, options})
    Map.fetch!(responses, :inspect_call)
  end

  @impl true
  def inspect_live_call({observer, responses}, principal, call_id, options) do
    send(observer, {:inspect_live_call, principal, call_id, options})
    Map.fetch!(responses, :inspect_live_call)
  end

  @impl true
  def fetch_call_history({observer, responses}, principal, call_id, options) do
    send(observer, {:fetch_call_history, principal, call_id, options})
    Map.fetch!(responses, :fetch_call_history)
  end

  @impl true
  def audio_quality({observer, responses}, principal, call_id, options) do
    send(observer, {:audio_quality, principal, call_id, options})
    Map.get(responses, :audio_quality, {:error, :unavailable})
  end

  @impl true
  def usage_report({observer, responses}, principal, call_id, options) do
    send(observer, {:usage_report, principal, call_id, options})
    Map.get(responses, :usage_report, {:ok, %UsageReport{amounts: [], totals: []}})
  end

  @impl true
  def fetch_prepared_call({observer, responses}, tenant_key, call_id, options) do
    send(observer, {:fetch_prepared_call, tenant_key, call_id, options})
    Map.fetch!(responses, :fetch_prepared_call)
  end

  @impl true
  def fetch_call_artifacts({observer, responses}, authority, call_id, options) do
    send(observer, {:fetch_call_artifacts, authority, call_id, options})
    Map.get(responses, :fetch_call_artifacts, {:ok, []})
  end
end
