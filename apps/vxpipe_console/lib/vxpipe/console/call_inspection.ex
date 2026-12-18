defmodule Vxpipe.Console.CallInspection do
  @moduledoc "Loads validated call-inspection projections for Console pages."

  alias Vxpipe.Calls.{
    CallDetailPage,
    CallHistory,
    CallListPage,
    CallReadAccess,
    LiveCallInspection,
    PreparedCall,
    Principal,
    UsageReport
  }

  @spec list_calls(Principal.t(), keyword()) ::
          {:ok, CallListPage.t()} | {:error, term()}
  def list_calls(%Principal{} = principal, options \\ []) when is_list(options) do
    {module, backend_options, request_options} = backend(options)

    module
    |> apply(:list_calls, [backend_options, principal, request_options])
    |> validate_response(CallListPage)
  end

  @spec inspect_call(CallReadAccess.authority(), String.t(), keyword()) ::
          {:ok, CallDetailPage.t()} | {:error, term()}
  def inspect_call(authority, call_id, options \\ [])
      when is_binary(call_id) and is_list(options) do
    {module, backend_options, request_options} = backend(options)

    module
    |> apply(:inspect_call, [backend_options, authority, call_id, request_options])
    |> validate_response(CallDetailPage)
  end

  @spec inspect_live_call(Principal.t(), String.t(), keyword()) ::
          {:ok, LiveCallInspection.t()} | {:error, term()}
  def inspect_live_call(%Principal{} = principal, call_id, options \\ [])
      when is_binary(call_id) and is_list(options) do
    {module, backend_options, request_options} = backend(options)

    module
    |> apply(:inspect_live_call, [backend_options, principal, call_id, request_options])
    |> validate_response(LiveCallInspection)
  end

  @spec fetch_call_history(CallReadAccess.authority(), String.t(), keyword()) ::
          {:ok, CallHistory.t()} | {:error, term()}
  def fetch_call_history(authority, call_id, options \\ [])
      when is_binary(call_id) and is_list(options) do
    {module, backend_options, request_options} = backend(options)

    module
    |> apply(:fetch_call_history, [backend_options, authority, call_id, request_options])
    |> validate_response(CallHistory)
  end

  def audio_quality(authority, call_id, options) do
    {module, backend_options, request_options} = backend(options)

    with true <- Code.ensure_loaded?(module) and function_exported?(module, :audio_quality, 4),
         {:ok, %{call_id: ^call_id, streams: streams}} when is_list(streams) <-
           module.audio_quality(backend_options, authority, call_id, request_options) do
      streams
    else
      {:error, reason}
      when reason in [:repository_unavailable, :invalid_audio_quality, :storage_unavailable] ->
        :unavailable

      _ ->
        []
    end
  end

  @spec usage_report(CallReadAccess.authority(), String.t(), keyword()) ::
          {:ok, UsageReport.t()} | {:error, term()}
  def usage_report(authority, call_id, options \\ [])
      when is_binary(call_id) and is_list(options) do
    {module, backend_options, request_options} = backend(options)

    module
    |> apply(:usage_report, [backend_options, authority, call_id, request_options])
    |> validate_response(UsageReport)
  end

  @spec fetch_prepared_call(String.t(), String.t(), keyword()) ::
          {:ok, PreparedCall.t()} | {:error, term()}
  def fetch_prepared_call(tenant_key, call_id, options \\ [])
      when is_binary(tenant_key) and is_binary(call_id) and is_list(options) do
    {module, backend_options, request_options} = backend(options)

    module
    |> apply(:fetch_prepared_call, [backend_options, tenant_key, call_id, request_options])
    |> validate_response(PreparedCall)
  end

  @spec fetch_call_artifacts(CallReadAccess.authority(), String.t(), keyword()) ::
          {:ok, [Vxpipe.Calls.CallArtifact.t()]} | {:error, term()}
  def fetch_call_artifacts(authority, call_id, options \\ [])
      when is_binary(call_id) and is_list(options) do
    {module, backend_options, request_options} = backend(options)

    if Code.ensure_loaded?(module) and function_exported?(module, :fetch_call_artifacts, 4) do
      module
      |> apply(:fetch_call_artifacts, [backend_options, authority, call_id, request_options])
      |> validate_artifacts()
    else
      {:ok, []}
    end
  end

  defp backend(options) do
    {backend, request_options} = Keyword.pop(options, :backend)

    {module, backend_options} =
      backend || Application.fetch_env!(:vxpipe_console, :call_inspection_backend)

    {module, backend_options, request_options}
  end

  defp validate_response({:ok, value}, expected_module) do
    if is_struct(value, expected_module),
      do: {:ok, value},
      else: {:error, :invalid_inspection_response}
  end

  defp validate_response({:error, _reason} = error, _expected_module), do: error
  defp validate_response(_value, _expected_module), do: {:error, :invalid_inspection_response}

  defp validate_artifacts({:ok, artifacts}) when is_list(artifacts) do
    if Enum.all?(artifacts, &is_struct(&1, Vxpipe.Calls.CallArtifact)),
      do: {:ok, artifacts},
      else: {:error, :invalid_inspection_response}
  end

  defp validate_artifacts({:error, _reason} = error), do: error
  defp validate_artifacts(_value), do: {:error, :invalid_inspection_response}
end
