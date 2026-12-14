defmodule Vxpipe.Gateway.Telephony.CallIngressBackend do
  @moduledoc false

  alias Vxpipe.CallEngine.Room.Snapshot, as: RoomSnapshot
  alias Vxpipe.CallEngine.Telephony.Event
  alias Vxpipe.Calls.TelephonyAdmissionClaim
  alias Vxpipe.Gateway.Telephony.{ConfiguredService, IncomingLegIdentity, IngressIdentity}

  @type context :: term()

  @callback claim_incoming(context(), IngressIdentity.t(), Event.t()) ::
              {:ok, TelephonyAdmissionClaim.t()}
              | {:duplicate, TelephonyAdmissionClaim.t()}
              | {:error, term()}

  @callback start_incoming(context(), TelephonyAdmissionClaim.t(), ConfiguredService.t()) ::
              {:ok, RoomSnapshot.t()} | {:error, term()}

  @callback activate_incoming(
              context(),
              ConfiguredService.t(),
              TelephonyAdmissionClaim.t(),
              RoomSnapshot.t(),
              pid()
            ) :: {:ok, term()} | {:error, term()}

  @callback start_incoming(
              context(),
              TelephonyAdmissionClaim.t(),
              ConfiguredService.t(),
              pid(),
              reference()
            ) ::
              {:ok, RoomSnapshot.t(), reference() | nil}
              | {:error, term()}
              | {:ok, RoomSnapshot.t(), reference(), :managed_cleanup}
  @callback bind_incoming(context(), TelephonyAdmissionClaim.t(), String.t()) ::
              {:ok, :admit | :cancel, TelephonyAdmissionClaim.t()}
              | {:error, term()}
              | {:ok, :admit | :cancel, TelephonyAdmissionClaim.t(), term()}
              | {:error, term(), TelephonyAdmissionClaim.t(), term()}
  @callback identify_incoming(
              context(),
              ConfiguredService.t(),
              TelephonyAdmissionClaim.t(),
              RoomSnapshot.t(),
              pid()
            ) ::
              {:ok, IncomingLegIdentity.t()} | {:error, term()}
  @callback prepare_incoming(context(), IncomingLegIdentity.t()) ::
              {:ok, term()} | {:error, term()}
  @callback submit_incoming(context(), term()) ::
              {:ok, term()} | {:error, term(), term()} | {:error, term()}
  @callback release_incoming(context(), TelephonyAdmissionClaim.t(), reference()) ::
              :ok | {:error, term()}
  @callback cancel_incoming(context(), TelephonyAdmissionClaim.t(), reference(), atom()) ::
              :ok | {:error, term()}
  @callback end_incoming(context(), ConfiguredService.t(), Event.t(), term(), atom()) :: term()

  @callback record_caller_recovery(
              context(),
              TelephonyAdmissionClaim.t(),
              Vxpipe.Calls.CallRepository.recovery_entry(),
              String.t(),
              DateTime.t()
            ) ::
              :ok | {:error, term()}
  @optional_callbacks record_caller_recovery: 5

  @callback mark_incoming_started(
              context(),
              TelephonyAdmissionClaim.t(),
              String.t(),
              DateTime.t()
            ) :: {:ok, TelephonyAdmissionClaim.t()} | {:error, term()}

  @callback mark_incoming_failed(context(), TelephonyAdmissionClaim.t(), atom()) ::
              {:ok, TelephonyAdmissionClaim.t()} | {:error, term()}

  @callback handle_live_event(context(), TelephonyAdmissionClaim.t(), term(), pid(), Event.t()) ::
              :ok | {:error, term()}
  def dispatch_start_event(_state, _source, %Event{kind: :answered}), do: :ok

  def dispatch_start_event(state, source, %Event{kind: :media_started} = event) do
    call_backend(state.backend, :handle_live_event, [state.claim, state.activation, source, event])
  end

  def call_backend({module, context}, function, arguments) do
    apply(module, function, [context | arguments])
  rescue
    _exception -> {:error, :telephony_call_backend_failed}
  catch
    _kind, _reason -> {:error, :telephony_call_backend_failed}
  end
end
