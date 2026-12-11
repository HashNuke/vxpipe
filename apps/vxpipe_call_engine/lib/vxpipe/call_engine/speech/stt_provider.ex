defmodule Vxpipe.CallEngine.Speech.STTProvider do
  @moduledoc """
  A supervised speech recognizer. Configuration is pure and public; startup receives
  the descriptor, an opaque event channel and trusted private options. Publish
  cumulative turn transcripts through `Speech.Event.emit/3`. Closing discards input.
  """

  alias Vxpipe.CallEngine.Speech.Descriptor

  @doc """
  Start a GenServer provider within the absolute startup deadline in private init.
  Providers must use bounded OTP startup (this helper or an equivalent) and bind
  their event channel before blocking work. The OTP timeout owns the child even
  before bind, including a child trapping exits during initialization.
  """
  defdelegate start_link(module, private_init), to: Vxpipe.CallEngine.Speech.ProviderProcess

  @callback models() :: [Vxpipe.CallEngine.Speech.Model.t()]
  @callback configure(keyword()) :: {:ok, Descriptor.t()} | {:error, :invalid_configuration}
  @callback start_link(keyword()) :: GenServer.on_start()
  @doc """
  Accept one bounded chunk into the provider's bounded processing/transport slot.
  `:ok` proves acceptance; processing and transcript delivery may finish later.
  Return `{:error, :busy}` only when this chunk was not accepted and existing work
  remains valid. The caller decides whether to submit again; nothing is replayed.
  Every other error or unexpected return retires the allocation with a fixed safe
  error. The API-entry command deadline bounds this operation independently of provider
  responsiveness. Never return success merely for an unbounded mailbox enqueue.
  """
  @callback push_audio(pid(), binary()) :: :ok | {:error, :busy | :session_failed}
  @doc "Accept a source frame through the same bounded input slot without altering its provider bytes."
  @callback push_frame(pid(), Vxpipe.CallEngine.Media.AudioFrame.t()) ::
              :ok | {:error, :busy | :session_failed}
  @callback close(pid()) :: :ok | {:error, atom()}

  @doc """
  Finalize a finite input stream after the caller submits its last chunk.

  A provider declaring `finite_input?: true` acknowledges the request with
  `:ok`, flushes each final `:turn_ended` and emits one fieldless
  `:input_finished` event. Repeated finalization preserves that single terminal
  event. The consumer can retire the allocation once it receives the event.
  Providers that only support conversational endpointing leave `finite_input?`
  false.
  """
  @callback finish_input(pid()) :: :ok | {:error, atom()}

  @doc """
  Conversational finalization requested by local VAD after caller silence.

  Providers declaring `turn_finalize?: true` accept `:ended` through the same
  ordered input slot as audio. They ask upstream recognition to finalize the
  audio accepted so far and then emit `:turn_ended` for the current native turn
  promptly, carrying its final text, or nothing when no turn is open. `:ok`
  proves acceptance only. This is not finite-input termination; later audio
  continues the same recognition stream.
  """
  @callback input_activity(pid(), :ended) :: :ok | {:error, atom()}

  @optional_callbacks finish_input: 1, push_frame: 2, input_activity: 2
end
