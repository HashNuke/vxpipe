defmodule Vxpipe.Console.CallsInspectionBackend do
  @moduledoc false

  @behaviour Vxpipe.Console.CallInspectionBackend

  alias Vxpipe.Calls

  @impl true
  def list_calls(options, principal, request_options) do
    Calls.list_calls(principal, Keyword.merge(request_options, options))
  end

  @impl true
  def inspect_call(options, principal, call_id, request_options) do
    Calls.inspect_call(principal, call_id, Keyword.merge(request_options, options))
  end

  @impl true
  def inspect_live_call(options, principal, call_id, request_options) do
    Calls.inspect_live_call(principal, call_id, Keyword.merge(request_options, options))
  end

  @impl true
  def fetch_call_history(options, principal, call_id, request_options) do
    Calls.fetch_call_history(principal, call_id, Keyword.merge(request_options, options))
  end

  @impl true
  def audio_quality(options, principal, call_id, request_options) do
    Calls.fetch_audio_quality(principal, call_id, Keyword.merge(request_options, options))
  end

  @impl true
  def usage_report(options, principal, call_id, request_options) do
    Calls.fetch_usage_report(principal, call_id, Keyword.merge(request_options, options))
  end

  @impl true
  def fetch_prepared_call(options, tenant_key, call_id, request_options) do
    Calls.fetch_call(tenant_key, call_id, Keyword.merge(request_options, options))
  end

  @impl true
  def fetch_call_artifacts(options, authority, call_id, request_options) do
    Calls.fetch_call_artifacts(authority, call_id, Keyword.merge(request_options, options))
  end
end
