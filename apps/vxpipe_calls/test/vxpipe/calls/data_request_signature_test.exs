defmodule Vxpipe.Calls.DataRequestSignatureTest do
  use ExUnit.Case, async: true
  alias Vxpipe.Calls.DataDestinations

  @id "84c6848e-dab5-4807-92e2-d38fb3b41cdb"
  @timestamp 1_780_924_201
  @body "{ \"text\": \"Données\" }\n"
  @pin %{id: "destination", tenant: "tenant", revision: 3}
  # Independent Python Ed25519 vectors over the exact endpoint, ID, time and UTF-8 bytes.
  @first "v2a,5rqLvYWPI8+/FVM6y730OyQBLXgWbq/s3DepBu/bcJaiGlKSCsF4AJdYbKHf/tesYrsITQD9dVQy4BtNS3BNAQ=="
  @second "v2a,GyOXW8nro/7EAHWOlZkymtZjtwLnICs6nCItDM4Y7fHxi8kIG7Du7TQDJoK3MqTX0F3nZKxV347n2mYI38LZDw=="

  def sign_delivery(keys, @pin, id, body, timestamp) when is_list(keys),
    do: Vxpipe.Calls.DataRequestSignature.headers(@pin.id, id, body, keys, timestamp)

  def sign_delivery(:offline, _, _, _, _), do: {:error, :unavailable}
  def sign_delivery(_, _, _, _, _), do: {:error, :not_found}

  defp key(start) do
    for n <- start..(start + 31), into: <<>>, do: <<n>>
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
             "webhook-endpoint-id" => @pin.id,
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

    for keys <- [[], ["invalid"], [key(0), "invalid"], [key(0), key(1), key(2)]] do
      assert {:error, :unavailable} = sign(keys)
    end
  end
end
