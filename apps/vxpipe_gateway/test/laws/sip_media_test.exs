defmodule Vxpipe.Gateway.Telephony.SIP.MediaLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  alias Vxpipe.Gateway.Telephony.SIP.{
    Configuration,
    Jitter,
    MediaNetwork,
    Owner,
    Registration,
    RTP,
    SDP,
    Trunk
  }

  @moduletag :laws

  laws "SIP pickup cannot release packets older than the reorder window" do
    law(last_frame(), expects: Jitter.fresh?(160_000))
    law(stale_frame(), expects: not Jitter.fresh?(160_001))
    law(future_frame(), expects: not Jitter.fresh?(-1))
    law(ordinary_cadence(), expects: Jitter.next_deadline(0, 7) == 20)
    law(pickup_catchup(), expects: Jitter.next_deadline(0, 8) == 19)
  end

  # connect/2 has already validated the answer and admitted the media stream.
  laws "only a fresh outgoing SIP stream needs return audio" do
    law(fresh_outbound(), expects: Owner.prime?(:outgoing, false))
    law(inbound_stream(), expects: not Owner.prime?(:incoming, false))
    law(existing_stream(), expects: not Owner.prime?(:outgoing, true))
  end

  # Vxpipe selects the profile. Sipper owns the registrar grant and wire timers.
  laws "Telnyx registration" do
    law(no_auth_failover(),
      expects: not Vxpipe.Gateway.Telephony.SIP.TelnyxRegistrar.advance?(:rejected)
    )

    law(no_identity_failover(),
      expects: not Vxpipe.Gateway.Telephony.SIP.TelnyxRegistrar.advance?(:unreachable)
    )

    law(network_failover(),
      expects: Vxpipe.Gateway.Telephony.SIP.TelnyxRegistrar.advance?(:network)
    )

    law(direct_tls_registration(),
      expects:
        Registration.options() == [
          expires: 600,
          refresh: {:percent, 90},
          keepalive: {:crlf, 180},
          contact_profile: :explicit_tls_transport
        ]
    )
  end

  # Model the accepted sequence before string encoding. The UDP test checks
  # the stream prefix and exact sequence on the emitted event.
  def press_key(sequence, repeated) do
    if RTP.permitted_digit?(true, repeated), do: sequence
  end

  laws "only distinct negotiated presses supply an event sequence" do
    law(first(), expects: press_key(4, false) == 4)
    law(repeated(), expects: press_key(5, true) == nil)
    law(next(), expects: press_key(6, false) == 6)
  end

  laws "SIP negotiated keypad" do
    law(restricted(), expects: not RTP.permitted_digit?(false, false))
    law(duplicate(), expects: not RTP.permitted_digit?(true, true))
    law(first_allowed(), expects: RTP.permitted_digit?(true, false))
  end

  # Booleans denote the intersection of offered and usable codecs.
  # Native codec correctness and pacing are verified outside the model.
  laws "SIP negotiated speech" do
    law(prefer_wideband(), expects: SDP.choose(true, true) == :g722)
    law(wideband_only(), expects: SDP.choose(true, false) == :g722)
    law(fallback(), expects: SDP.choose(false, true) == :pcmu)
    law(no_speech(), expects: SDP.choose(false, false) == nil)
    law(standard_g722(), expects: SDP.payload(:g722) == 9)
    law(standard_pcmu(), expects: SDP.payload(:pcmu) == 0)
  end

  # SDP parsing and deployment allowlists are integration boundaries.
  laws "SIP media admission" do
    law(no_clear_login(), expects: not Trunk.profile_allowed?(:udp, :loopback, true))
    law(no_tls_without_login(), expects: not Trunk.profile_allowed?(:tls, :srtp, false))
    law(no_clear_telnyx_audio(), expects: not Trunk.profile_allowed?(:tls, :loopback, true))
    law(allow_encrypted_login(), expects: Trunk.profile_allowed?(:tls, :srtp, true))
    law(deny_multiple_answers(), expects: not SDP.crypto_count_allowed?(:answer, 2))
    law(allow_carrier_offer(), expects: SDP.crypto_count_allowed?(:offer, 11))
    law(deny_clear_offer(), expects: not SDP.transport_allowed?(:srtp, "RTP/AVP"))
    law(require_secure_media(), expects: SDP.transport_allowed?(:srtp, "RTP/SAVP"))

    law(reject_clear_public_signaling(media),
      expects: not Configuration.local_transport?(false, media)
    )

    law(reject_clear_public_media(signaling),
      expects: not Configuration.local_transport?(signaling, false),
      proof: ~LEAN"""
      simp [«reject_clear_public_media:ensures/1», Elixir.Vxpipe.Gateway.Telephony.SIP.Configuration.«local_transport?/2»]
      rfl
      """
    )

    law(allow_clear_loopback(), expects: Configuration.local_transport?(true, true))

    law(wrong_rtcp_endpoint(port),
      expects: not SDP.rtcp_allowed?(port, false),
      proof: ~LEAN"""
      simp [«wrong_rtcp_endpoint:ensures/1», Elixir.Vxpipe.Gateway.Telephony.SIP.SDP.«rtcp_allowed?/2»]
      rfl
      """
    )

    law(rtcp_outside_range(matching), expects: not SDP.rtcp_allowed?(false, matching))
    law(allow_explicit_rtcp(), expects: SDP.rtcp_allowed?(true, true))

    law(outside_media_prefix(), expects: not MediaNetwork.inside?(128, 0, 127))
    law(last_media_address(), expects: MediaNetwork.inside?(127, 0, 127))
    law(before_media_prefix(), expects: not MediaNetwork.inside?(127, 128, 255))

    law(no_service(id), expects: not Trunk.authorized?(nil, id, nil))
    law(no_call_control(id), expects: not Trunk.authorized?(:call_control, id, id))
    law(no_wrong_trunk(), expects: not Trunk.authorized?(:sip, "one", "other"))

    law(matching_trunk(id),
      expects: Trunk.authorized?(:sip, id, id),
      proof: ~LEAN"""
      simp [«matching_trunk:ensures/1», Elixir.Vxpipe.Gateway.Telephony.SIP.Trunk.«authorized?/3»]
      try rfl
      """
    )

    law(reject_stale_attempt(leg),
      expects: not Owner.authorized_end?(leg, "current", leg, "retired"),
      proof: ~LEAN"""
      simp [«reject_stale_attempt:ensures/1», Elixir.Vxpipe.Gateway.Telephony.SIP.Owner.«authorized_end?/4»]
      try rfl
      """
    )

    law(reject_different_leg(attempt),
      expects: not Owner.authorized_end?(:current, attempt, :retired, attempt),
      proof: ~LEAN"""
      simp [«reject_different_leg:ensures/1», Elixir.Vxpipe.Gateway.Telephony.SIP.Owner.«authorized_end?/4»]
      try rfl
      """
    )

    law(allow_matching_owner(leg, attempt),
      expects: Owner.authorized_end?(leg, attempt, leg, attempt),
      proof: ~LEAN"""
      simp [«allow_matching_owner:ensures/2», Elixir.Vxpipe.Gateway.Telephony.SIP.Owner.«authorized_end?/4»]
      try rfl
      """
    )

    law(reject_changed_source(stream),
      expects: not RTP.source_allowed?(false, stream),
      proof: ~LEAN"""
      simp [«reject_changed_source:ensures/1», Elixir.Vxpipe.Gateway.Telephony.SIP.RTP.«source_allowed?/2»]
      rfl
      """
    )

    law(reject_outside_network(port),
      expects: not SDP.admit?(false, port, true),
      proof: ~LEAN"""
      simp [«reject_outside_network:ensures/1», Elixir.Vxpipe.Gateway.Telephony.SIP.SDP.«admit?/3»]
      rfl
      """
    )

    law(reject_incompatible_audio(address),
      expects: not SDP.admit?(address, true, false),
      proof: ~LEAN"""
      simp [«reject_incompatible_audio:ensures/1», Elixir.Vxpipe.Gateway.Telephony.SIP.SDP.«admit?/3»]
      rfl
      """
    )
  end
end
