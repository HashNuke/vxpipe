defmodule Vxpipe.Console.DataRequestReceiverTest do
  use ExUnit.Case, async: true
  alias Vxpipe.Examples.DataRequestReceiver, as: Receiver

  @id "84c6848e-dab5-4807-92e2-d38fb3b41cdb"
  @now ~U[2026-01-02 12:00:00Z]
  @deadline ~U[2026-01-02 12:02:00Z]
  @body JSON.encode!(%{
          "tenant" => "demo",
          "request_id" => @id,
          "expires_at" => DateTime.to_iso8601(@deadline)
        })

  test "the local receiver verifies the raw bytes, signed ID, tenant, deadline and either rotating key" do
    a = :crypto.strong_rand_bytes(32)
    b = :crypto.strong_rand_bytes(32)
    overlap = signed([a, b])

    for key <- [a, b] do
      assert {:ok, @id, @deadline} = Receiver.verify(receiver(key), overlap, @body, @now)
    end

    ctx = receiver(b)
    assert :invalid = Receiver.verify(ctx, signed([a]), @body, @now)
    assert :invalid = Receiver.verify(ctx, overlap, @body <> " ", @now)
    assert :invalid = Receiver.verify(ctx, overlap ++ [{"webhook-id", @id}], @body, @now)
    assert :invalid = Receiver.verify(ctx, signed([b], -301), @body, @now)
    assert :invalid = Receiver.verify(ctx, signed([b], 301), @body, @now)
    assert :invalid = Receiver.verify(ctx, overlap, @body, @deadline)

    for invalid <- [
          String.replace(@body, "demo", "elsewhere"),
          String.replace(@body, @id, "different")
        ] do
      assert :invalid = Receiver.verify(ctx, signed([b], 0, invalid), invalid, @now)
    end

    refute inspect(ctx) =~ Base.encode64(b)
    {_, token} = ctx.credentials.()
    refute inspect(ctx) =~ token
  end

  test "the Bandit child receives a redacted configuration even in supervision reports" do
    key = :crypto.strong_rand_bytes(32)
    config = receiver(key)
    assert Receiver.init(config) === config
    spec = Bandit.child_spec(plug: {Receiver, config})
    {_, token} = config.credentials.()
    refute inspect(spec) =~ token
    refute inspect(spec, structs: false, limit: :infinity) =~ token
    refute inspect(spec) =~ Base.encode64(key)
  end

  test "retries after an ambiguous acknowledgement must keep the original digest" do
    assert :send = Receiver.admit(nil, :original)
    assert :busy = Receiver.admit({:original, :sending, 123}, :original)
    assert :replay = Receiver.admit({:original, :done, 123}, :original)
    assert :send = Receiver.admit({:original, :retry, 123}, :original)

    for phase <- [:sending, :done, :retry] do
      assert :conflict = Receiver.admit({:original, phase, 123}, :changed)
    end
  end

  defp receiver(key) do
    Receiver.init(
      tenant: "demo",
      signing_keys: ["whsec_" <> Base.encode64(key)],
      callback_token: "vxd_" <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false),
      origin: "http://127.0.0.1:4010",
      seen: self()
    )
  end

  defp signed(keys, offset \\ 0, body \\ @body) do
    time = Integer.to_string(DateTime.to_unix(@now) + offset)

    values =
      Enum.map_join(keys, " ", fn key ->
        "v1," <>
          Base.encode64(:crypto.mac(:hmac, :sha256, key, @id <> "." <> time <> "." <> body))
      end)

    [{"webhook-id", @id}, {"webhook-timestamp", time}, {"webhook-signature", values}]
  end
end
