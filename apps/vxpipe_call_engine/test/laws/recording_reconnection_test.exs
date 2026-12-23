defmodule Vxpipe.CallEngine.RoomRecording.ReconnectionLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  @moduletag :laws

  alias Vxpipe.CallEngine.RoomRecording.SubscriptionState

  # Attachment and mixer authorization are verified at runtime. These are
  # two admitted connections and one later recording interval in the same room.
  laws "an exact selection replaces the grant only on its own connection" do
    law(unknown_track(),
      expects: SubscriptionState.needs_input?([{:individual_track, 1, 2, 4}], 1, 3) == true
    )

    law(exact_track(),
      expects:
        SubscriptionState.needs_input?(
          [{:individual_track, 1, 2, 4}, {:individual_track, 1, 3, 5}],
          1,
          3
        ) == false
    )

    law(unselected(),
      expects:
        SubscriptionState.needs_input?([:room_track, {:individual_track, 2, 3, 4}], 1, 3) == false
    )
  end

  laws "only the first permitted frame can bind a new microphone" do
    law(rejoin(),
      expects:
        SubscriptionState.take_input(
          %{{1, 2} => 7, {1, 3} => 7},
          {:individual_track, 1, 2, 4},
          7
        ) == {:ok, %{{1, 3} => 7}}
    )

    law(unattached(),
      expects:
        SubscriptionState.take_input(%{{1, 2} => 7}, {:individual_track, 1, 3, 4}, 7) ==
          :unprepared
    )

    law(other_speaker(),
      expects:
        SubscriptionState.take_input(%{{1, 2} => 7}, {:individual_track, 3, 2, 4}, 7) ==
          :unprepared
    )

    law(new_interval(),
      expects:
        SubscriptionState.take_input(%{{1, 2} => 7}, {:individual_track, 1, 2, 4}, 8) ==
          :unprepared
    )

    law(already_bound(),
      expects: SubscriptionState.take_input(%{}, {:individual_track, 1, 2, 5}, 7) == :unprepared
    )

    law(room(),
      expects: SubscriptionState.take_input(%{{1, 2} => 7}, :room_track, 7) == :unprepared
    )
  end
end
