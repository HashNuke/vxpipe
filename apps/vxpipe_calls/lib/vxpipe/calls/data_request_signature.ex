defmodule Vxpipe.Calls.DataRequestSignature do
  @moduledoc """
  Standard Webhooks v2a. A tenant can sign for multiple endpoints, so the
  trusted destination ID is part of the digest and never taken from a header.
  """

  def headers(endpoint_id, id, body, keys, timestamp)
      when is_binary(endpoint_id) and endpoint_id != "" and is_binary(id) and is_binary(body) and
             is_integer(timestamp) and timestamp > 0 and is_list(keys) do
    time = Integer.to_string(timestamp)

    if not String.contains?(endpoint_id, ".") and supported?(length(keys)) and
         Enum.all?(keys, &match?(<<_::binary-size(32)>>, &1)) do
      digest = :crypto.hash(:sha256, [endpoint_id, ".", id, ".", time, ".", body])
      signatures = Enum.map_join(keys, " ", &sign(&1, digest))

      {:ok,
       [
         {"content-type", "application/json"},
         {"webhook-endpoint-id", endpoint_id},
         {"webhook-id", id},
         {"webhook-timestamp", time},
         {"webhook-signature", signatures}
       ]}
    else
      {:error, :invalid_signing_key}
    end
  end

  def headers(_, _, _, _, _), do: {:error, :invalid_signing_key}

  @doc false
  def supported?(1), do: true
  def supported?(2), do: true
  def supported?(_), do: false

  defp sign(seed, digest) do
    "v2a," <> Base.encode64(:crypto.sign(:eddsa, :none, digest, [seed, :ed25519]))
  end
end
