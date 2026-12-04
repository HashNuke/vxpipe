defmodule Vxpipe.CallEngine.PlanStartup.AgentDestination do
  @moduledoc false

  alias Vxpipe.CallEngine.Command.JoinParticipant
  alias Vxpipe.CallEngine.ResolvedCallPlan.Participant
  alias Vxpipe.CallEngine.{SpeechToSpeechRuntime, TextToSpeechRuntime}

  @derive {Inspect, only: [:participant]}
  @enforce_keys [:participant, :command, :agent_activation, :text_to_speech]
  defstruct @enforce_keys ++ [speech_to_speech: nil]

  @type t :: %__MODULE__{
          participant: Participant.t(),
          command: JoinParticipant.t(),
          agent_activation: nil | keyword(),
          speech_to_speech: nil | SpeechToSpeechRuntime.t(),
          text_to_speech: nil | TextToSpeechRuntime.t()
        }
end
