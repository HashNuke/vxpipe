defmodule Vxpipe.Calls.DataRequestSignatureTest do
  use ExUnit.Case, async: true
  alias Vxpipe.Calls.DataDestinations

  @id "84c6848e-dab5-4807-92e2-d38fb3b41cdb"
  @timestamp 1_780_924_201
  @body "{ \"text\": \"Données\" }\n"
  @pin %{id: "destination", tenant: "tenant", revision: 3}
  # Independent HMAC-SHA256 vectors over the literal UTF-8 bytes, including whitespace.
  @first "v1,GXhkgGr1NvnuQDT63XU7do0uiVXs8aqkrDSUPunE4Zg="
  @second "v1,yuXmp4H2kGNfprFDdu/gzkVRtNjogwNDEzVtKk9F4L8="

  def signing_keys(keys, @pin) when is_list(keys), do: {:ok, keys}
  def signing_keys(:offline, _), do: {:error, :unavailable}
  def signing_keys(_, _), do: {:error, :not_found}

  defp key(start) do
    bytes = for n <- start..(start + 31), into: <<>>, do: <<n>>
    "whsec_" <> Base.encode64(bytes)
  end

  defp sign(keys, overrides \\ []) do
    options = [data_destination_repository: {__MODULE__, keys}]

    DataDestinations.sign(
      options,
      Keyword.get(overrides, :pin, @pin),
      @id,
      Keyword.get(overrides, :body, @body),
      Keyword.get(overrides, :timestamp, @timestamp)
    )
  end

  test "signs the exact bytes with current and overlapping keys from the pinned destination" do
    assert {:ok, headers} = sign([key(0)])

    assert Map.new(headers) == %{
             "content-type" => "application/json",
             "webhook-id" => @id,
             "webhook-timestamp" => Integer.to_string(@timestamp),
             "webhook-signature" => @first
           }

    assert {:ok, overlap} = sign([key(1), key(0)])
    assert Map.new(overlap)["webhook-signature"] == @second <> " " <> @first
    assert {:ok, current} = sign([key(1)])
    assert Map.new(current)["webhook-signature"] == @second

    for changes <- [[timestamp: @timestamp + 1], [body: String.trim(@body)]] do
      assert {:ok, updated} = sign([key(0)], changes)
      refute Map.new(updated)["webhook-signature"] == @first
    end
  end

  test "refuse an inactive pin and never downgrade to partial or unsigned delivery" do
    assert {:error, :revoked} = sign([key(0)], pin: %{@pin | revision: 4})
    assert {:error, :unavailable} = sign(:offline)

    for keys <- [[], ["invalid"], [key(0), "whsec_bad"], [key(0), key(1), key(2)]] do
      assert {:error, :invalid_signing_key} = sign(keys)
    end
  end
end
