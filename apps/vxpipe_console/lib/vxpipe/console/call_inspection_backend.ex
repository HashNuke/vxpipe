defmodule Vxpipe.Console.CallInspectionBackend do
  @moduledoc "Read boundary used by the Console call-inspection workflow."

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

  @callback list_calls(term(), Principal.t(), keyword()) ::
              {:ok, CallListPage.t()} | {:error, term()}

  @callback inspect_call(term(), CallReadAccess.authority(), String.t(), keyword()) ::
              {:ok, CallDetailPage.t()} | {:error, term()}

  @callback inspect_live_call(term(), Principal.t(), String.t(), keyword()) ::
              {:ok, LiveCallInspection.t()} | {:error, term()}

  @callback fetch_call_history(term(), CallReadAccess.authority(), String.t(), keyword()) ::
              {:ok, CallHistory.t()} | {:error, term()}

  @callback audio_quality(term(), CallReadAccess.authority(), String.t(), keyword()) ::
              {:ok, map()} | {:error, term()}

  @callback usage_report(term(), CallReadAccess.authority(), String.t(), keyword()) ::
              {:ok, UsageReport.t()} | {:error, term()}

  @callback fetch_prepared_call(term(), String.t(), String.t(), keyword()) ::
              {:ok, PreparedCall.t()} | {:error, term()}

  @callback fetch_call_artifacts(term(), CallReadAccess.authority(), String.t(), keyword()) ::
              {:ok, [Vxpipe.Calls.CallArtifact.t()]} | {:error, term()}

  @optional_callbacks fetch_call_artifacts: 4, audio_quality: 4
end
