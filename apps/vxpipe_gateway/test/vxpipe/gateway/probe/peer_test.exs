defmodule Vxpipe.Gateway.Probe.PeerTest do
  use ExUnit.Case, async: true
  alias Vxpipe.Gateway.Probe.Peer
  alias Vxpipe.Gateway.Sideband.Codec

  test "only the pending acceptance error rejects a staff transfer" do
    state = %{
      owner: self(),
      role: :staff,
      acceptance: :sent,
      pc: self(),
      channel: make_ref(),
      ready: false
    }

    reject = fn id ->
      Peer.handle_info(
        {:ex_webrtc, self(), {:data, state.channel, Codec.encode_error(id)}},
        state
      )
    end

    assert {:noreply, ^state} = reject.("unrelated")
    assert {:noreply, %{acceptance: :rejected, ready: false}} = reject.("staff-accept")
    assert_received {:probe_peer, _, :acceptance_rejected}
  end
end
