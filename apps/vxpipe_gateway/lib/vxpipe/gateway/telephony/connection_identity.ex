defmodule Vxpipe.Gateway.Telephony.ConnectionIdentity do
  @moduledoc false

  def matches?(%{transport: :web}, identity),
    do: same?(nil, nil, identity.connection_type, identity.remote_attempt_id)

  def matches?(%{transport: :direct} = service, identity) do
    identity.connection_type == Atom.to_string(service.identity.connection_type) and
      is_binary(identity.remote_attempt_id) and byte_size(identity.remote_attempt_id) in 1..128
  end

  def same?(expected, attempt, type, actual), do: expected === type and attempt === actual
end
