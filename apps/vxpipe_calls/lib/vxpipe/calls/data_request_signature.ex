defmodule Vxpipe.Calls.DataRequestSignature do
  @moduledoc """
  Standard Webhooks v1 signing for one delivery. The current credential
  and at most one overlapping credential sign the same immutable bytes.
  """

  def headers(id, body, keys, timestamp)
      when is_binary(id) and is_binary(body) and is_integer(timestamp) and timestamp > 0 and
             is_list(keys) do
    time = Integer.to_string(timestamp)
    input = [id, ".", time, ".", body]

    with true <- supported?(length(keys)),
         {:ok, signatures} <- signatures(keys, input) do
      {:ok,
       [
         {"content-type", "application/json"},
         {"webhook-id", id},
         {"webhook-timestamp", time},
         {"webhook-signature", Enum.join(signatures, " ")}
       ]}
    else
      _ -> {:error, :invalid_signing_key}
    end
  end

  def headers(_, _, _, _), do: {:error, :invalid_signing_key}

  @doc false
  def supported?(1), do: true
  def supported?(2), do: true
  def supported?(_), do: false

  defp signatures(keys, input) do
    Enum.reduce_while(keys, {:ok, []}, fn key, {:ok, signatures} ->
      with "whsec_" <> encoded <- key,
           {:ok, <<secret::binary-size(32)>>} <- Base.decode64(encoded) do
        digest = :crypto.mac(:hmac, :sha256, secret, input)
        {:cont, {:ok, signatures ++ ["v1," <> Base.encode64(digest)]}}
      else
        _ -> {:halt, :invalid}
      end
    end)
  end
end
