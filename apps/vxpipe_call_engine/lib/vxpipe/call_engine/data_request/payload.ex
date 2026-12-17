defmodule Vxpipe.CallEngine.DataRequest.Payload do
  @moduledoc """
  Encodes the authorized view once, before the first network send.
  Only the frozen bytes are used for signing and redelivery.
  """
  alias Vxpipe.CallEngine.DataRequest.{Attempt, Webhook}
  alias Vxpipe.CallEngine.Telephony.CallerIdentity

  def encode(
        %Attempt{caller_messages: messages, variables: variables, binding: %{flow: flow}} =
          attempt,
        %{response_token: token} = facts
      )
      when is_list(messages) and is_map(variables) and is_map(facts) do
    caller =
      %{participant_id: attempt.caller_id, messages: messages}
      |> reported(:phone_number, CallerIdentity.phone_number(Map.get(facts, :caller_id_number)))
      |> reported(:name, display_name(Map.get(facts, :caller_id_name)))

    body =
      JSON.encode_to_iodata!(%{
        request_id: attempt.id,
        response_token: token,
        tenant: attempt.tenant_id,
        call_id: attempt.call_id,
        agent: %{participant_id: attempt.participant_id},
        expires_at: DateTime.to_iso8601(attempt.expires_at),
        flow: %{flow_id: flow.flow_id, name: flow.name, published_version: flow.published_version},
        caller: caller,
        variables: variables
      })

    if Webhook.fits?(IO.iodata_length(body)),
      do: {:ok, IO.iodata_to_binary(body)},
      else: {:error, :payload_too_large}
  rescue
    _ -> {:error, :incomplete_context}
  end

  def encode(_, _), do: {:error, :incomplete_context}

  # Providers sometimes put a complete SIP address in the display name.
  defp display_name(value) do
    with name when is_binary(name) <- CallerIdentity.display_name(value),
         false <- Regex.match?(~r/@|sips?:/i, name) do
      String.trim(name)
    else
      _ -> nil
    end
  end

  defp reported(caller, key, value) when is_binary(value) and value != "",
    do: Map.put(caller, key, value)

  defp reported(caller, _, _), do: caller
end
