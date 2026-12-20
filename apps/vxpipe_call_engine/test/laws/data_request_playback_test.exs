defmodule Vxpipe.CallEngine.DataRequest.PlaybackLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.CallEngine.RoomAuthority.{AgentOutput, CallerIdle, DataPlayback, NativeCue}
  alias Vxpipe.CallEngine.Capability.SpeechToSpeech.DataOutput
  @moduletag :laws

  # The room serializes announcement settlement, player start and player
  # termination. A replacement attachment does not inherit the old sink.
  laws "speech cannot contend with an announced wait or a retiring player" do
    law(cue(), expects: DataPlayback.output_allowed?(%{connection: :a, audible?: false}, nil, :a))
    law(terminal_cue(), expects: not DataPlayback.action_allowed?(%{connection: :a}, nil, :a))

    law(terminal_drain(),
      expects: not DataPlayback.action_allowed?(nil, %{wait: %{connection: :a}}, :a)
    )

    law(terminal_released(), expects: DataPlayback.action_allowed?(nil, nil, :a))

    law(starting(),
      expects: not DataPlayback.output_allowed?(%{connection: :a, audible?: true}, nil, :a)
    )

    law(player_stopping(),
      expects: not DataPlayback.output_allowed?(nil, %{wait: %{connection: :a}}, :a)
    )

    law(replaced(),
      expects:
        DataPlayback.output_allowed?(
          %{connection: :a, audible?: true},
          %{wait: %{connection: :a}},
          :b
        )
    )

    law(released(), expects: DataPlayback.output_allowed?(nil, nil, :a))
  end

  # Bursts can end before the provider has produced its full announcement.
  # A non-idle provider must establish a new quiet interval after each burst.
  laws "a queued burst prevents confirmation even after a quiet interval" do
    law(busy(), expects: DataOutput.assessment(:busy, true) == :recheck)
    law(unknown(), expects: DataOutput.assessment(:unavailable, false) == :recheck)
    law(first_gap(), expects: DataOutput.assessment({:quiet, 800}, false) == {:quiet, 800})
    law(second_gap(), expects: DataOutput.assessment({:quiet, 800}, true) == :confirm)
    law(idle(), expects: DataOutput.assessment(:idle, false) == :confirm)
  end

  # The owner matches capability, activation, result and output sequence
  # before this final test. An interruption contributes zero played time.
  laws "only confirmed native audio starts the loop" do
    law(interrupted(), expects: NativeCue.spoken?(0) == false)
    law(invalid(), expects: NativeCue.spoken?(-1) == false)
    law(played(), expects: NativeCue.spoken?(1) == true)
  end

  # Each key identifies the exact connection, correlation and command.
  # The initiating turn might already have left the room's active set.
  laws "coordinator loss retires the source even before the continuation starts" do
    law(early(), expects: DataPlayback.lost_turns(:source, nil) == [:source])
    law(announcing(), expects: DataPlayback.lost_turns(:source, :cue) == [:source, :cue])
  end

  # The room tests cover exact command retirement and one continuation.
  # Refusal while a lookup is queued is a failure of the caller turn only.
  laws "a refused start never fabricates a model timeout or invalid reply" do
    law(restarting(), expects: AgentOutput.failure_reason(:unavailable) == :provider_unavailable)
    law(full(), expects: AgentOutput.failure_reason(:queue_full) == :provider_unavailable)
    law(coordinator_busy(), expects: AgentOutput.failure_reason(:busy) == :provider_unavailable)
    law(timeout(), expects: AgentOutput.failure_reason(:provider_timeout) == :provider_timeout)
  end

  # Other idle eligibility conditions, including active speech, are
  # checked by the room before the lifecycle arms its timer.
  laws "a refused caller turn cannot arm the idle timer over a lookup" do
    law(no_lookup(), expects: CallerIdle.data_idle?(nil, nil, []) == true)
    law(in_wait(), expects: CallerIdle.data_idle?(:wait, nil, []) == false)
    law(stopping(), expects: CallerIdle.data_idle?(nil, :playing, []) == false)
    law(queued(), expects: CallerIdle.data_idle?(nil, nil, [:event]) == false)
  end

  # The room serializes turn settlement with transfer and response.
  laws "only a current unexpired wait can begin playing after a spoken cue" do
    law(waiting(), expects: DataPlayback.eligible?(true, true, true) == true)
    law(settled(), expects: DataPlayback.eligible?(false, true, true) == false)
    law(expired(), expects: DataPlayback.eligible?(true, false, true) == false)
    law(transfer(), expects: DataPlayback.eligible?(true, true, false) == false)
  end
end
