defmodule Vxpipe.Gateway.Telephony.SIP.SecureMedia do
  @moduledoc "Per-leg SRTP and SRTCP contexts with independent SDES keys for each direction."
  alias ExLibSRTP.Policy

  @derive {Inspect, only: []}
  @enforce_keys [:send, :receive]
  defstruct @enforce_keys

  def key, do: :crypto.strong_rand_bytes(30)

  def open(nil, nil), do: {:ok, :loopback}

  def open(<<_::240>> = local, <<_::240>> = remote) when local != remote do
    {:ok, %__MODULE__{send: stream(:any_outbound, local), receive: stream(:any_inbound, remote)}}
  rescue
    _ -> {:error, :invalid_srtp}
  end

  def open(_, _), do: {:error, :invalid_srtp}

  defp stream(direction, key) do
    context = ExLibSRTP.new()

    policy = %Policy{
      ssrc: direction,
      key: key,
      rtp: :aes_cm_128_hmac_sha1_80,
      rtcp: :aes_cm_128_hmac_sha1_80
    }

    :ok = ExLibSRTP.add_stream(context, policy)
    context
  end

  def protect(:loopback, _, raw), do: {:ok, raw}
  def protect(session, :rtp, raw), do: ExLibSRTP.protect(session.send, raw)
  def protect(session, :rtcp, raw), do: ExLibSRTP.protect_rtcp(session.send, raw)

  def unprotect(:loopback, _, raw), do: {:ok, raw}
  def unprotect(session, :rtp, raw), do: ExLibSRTP.unprotect(session.receive, raw)
  def unprotect(session, :rtcp, raw), do: ExLibSRTP.unprotect_rtcp(session.receive, raw)
end
