defmodule Vxpipe.Persistence.InstallationKey do
  @moduledoc """
  Wraps a complete credential ring under the installation's external key.
  The authenticated context binds the ring to its database, revision and writer.
  """

  alias Vxpipe.Persistence.CredentialKeyring

  @derive {Inspect, only: []}
  @enforce_keys [:bytes]
  defstruct @enforce_keys

  @version 1
  @invalid {:error, :invalid_installation_key}
  @unreadable {:error, :unreadable_keyring}

  def parse(hex) when is_binary(hex) and byte_size(hex) == 64 do
    case Base.decode16(hex, case: :mixed) do
      {:ok, bytes} when bytes != <<0::256>> -> {:ok, %__MODULE__{bytes: bytes}}
      _ -> @invalid
    end
  end

  def parse(_), do: @invalid

  def wrap(
        %__MODULE__{bytes: root},
        {_, _, id} = context,
        %CredentialKeyring{current_key_id: id} = ring
      ) do
    with {:ok, _} <- CredentialKeyring.managed(id, ring.keys),
         false <- root in Map.values(ring.keys) do
      nonce = :crypto.strong_rand_bytes(12)
      payload = JSON.encode!(Map.new(ring.keys, fn {id, key} -> {id, Base.encode64(key)} end))

      {ciphertext, tag} =
        :crypto.crypto_one_time_aead(:aes_256_gcm, root, nonce, payload, aad(context), 16, true)

      {:ok, <<@version, nonce::binary, tag::binary, ciphertext::binary>>}
    else
      _ -> {:error, :invalid_credential_keyring}
    end
  end

  def wrap(_, _, _), do: {:error, :invalid_credential_keyring}

  def unwrap(
        %__MODULE__{bytes: root},
        {_, _, id} = context,
        <<@version, nonce::binary-size(12), tag::binary-size(16), ciphertext::binary>>
      )
      when byte_size(ciphertext) <= 16_384 do
    with payload when is_binary(payload) <-
           :crypto.crypto_one_time_aead(
             :aes_256_gcm,
             root,
             nonce,
             ciphertext,
             aad(context),
             tag,
             false
           ),
         {:ok, ring} <- CredentialKeyring.from_envelope(id, payload) do
      {:ok, ring}
    else
      _ -> @unreadable
    end
  end

  def unwrap(_, _, _), do: @unreadable

  defp aad({installation, revision, id}) do
    JSON.encode!(["vxpipe/credential-keyring", @version, installation, revision, id])
  end
end
