defmodule Vxpipe.CallEngine.Telephony.AsteriskAccount do
  @moduledoc "Private PBX addresses are distinct from public carrier numbers."

  @id ~r/\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z/
  @extension ~r/\A[0-9]{1,32}\z/

  def valid_id?(id), do: is_binary(id) and Regex.match?(@id, id)
  def extension?(value), do: is_binary(value) and Regex.match?(@extension, value)

  def service(id), do: "asterisk_" <> id

  def id("asterisk_" <> candidate), do: if(valid_id?(candidate), do: candidate)
  def id(_), do: nil

  def matches?("asterisk_" <> id, id), do: valid_id?(id)
  def matches?(_, _), do: false

  def bound?("sip", id, id), do: true
  def bound?(_, _, _), do: false

  def destination?(input, id, mode, outgoing?) do
    bound?(Map.get(input, :connection_type), Map.get(input, :sip_credential_id), id) and
      not Map.has_key?(input, :number_from_variable) and
      not Map.has_key?(input, :caller_id) and
      not outgoing? and permitted?(mode, input)
  end

  defp permitted?(:receive, input),
    do: Map.get(input, :admission) == "start_call" and not Map.has_key?(input, :number)

  defp permitted?(:dial, input), do: extension?(Map.get(input, :number))
end
