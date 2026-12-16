defmodule Vxpipe.CallEngine.DataRequest.WebhookTest do
  use ExUnit.Case, async: true
  alias Vxpipe.CallEngine.DataRequest.Webhook

  @url "https://crm.example.com/lookup?format=json"
  @ip {93, 184, 216, 34}

  test "resolves each attempt and sends only to a checked IP while retaining TLS identity" do
    transport = fn address, uri, path, headers, body, _timeout ->
      send(self(), {:sent, address, uri.host, path, headers, body})
      {:ok, 202}
    end

    opts = [transport: transport, resolver: fn "crm.example.com" -> {:ok, [@ip]} end]
    assert :accepted = Webhook.post(@url, [], "{}", opts)
    assert_received {:sent, @ip, "crm.example.com", "/lookup?format=json", [], "{}"}

    for address <- [
          {127, 0, 0, 1},
          {169, 254, 169, 254},
          {100, 64, 0, 1},
          {192, 88, 99, 1},
          {0, 0, 0, 0, 0, 0, 0, 1},
          {0x3FFF, 0, 0, 0, 0, 0, 0, 1}
        ] do
      rebound = Keyword.put(opts, :resolver, fn _ -> {:ok, [@ip, address]} end)
      assert {:error, :unsafe_destination} = Webhook.post(@url, [], "{}", rebound)
    end

    for url <- [
          "https://127.0.0.1/",
          "http://crm.example.com",
          "https://user@crm.example.com",
          "https://crm.example.com/#fragment"
        ] do
      assert {:error, :unsafe_destination} = Webhook.post(url, [], "{}", opts)
    end

    refute_received {:sent, _, _, _, _, _}
  end

  test "never follows redirects, separates transient failures and bounds payload" do
    for {status, expected} <- [
          {301, :rejected},
          {404, :rejected},
          {429, :retry},
          {500, :retry},
          {204, :accepted}
        ] do
      assert ^expected =
               Webhook.post(@url, [], "{}",
                 resolver: fn _ -> {:ok, [@ip]} end,
                 transport: fn _, _, _, _, _, _ -> {:ok, status} end
               )
    end

    assert {:error, :payload_too_large} = Webhook.post(@url, [], :binary.copy("a", 262_145), [])
  end

  test "rejects unfrozen payloads and spent budgets before connecting" do
    opts = [
      resolver: fn _ -> {:ok, [@ip]} end,
      transport: fn _, _, _, _, _, _ -> flunk("connected") end
    ]

    assert {:error, :invalid_payload} = Webhook.post(@url, [], ["{}"], opts)

    assert :retry =
             Webhook.post("https://93.184.216.34/", [], "{}", Keyword.put(opts, :timeout, 0))
  end

  test "a successful status cannot override an oversized streamed body" do
    ref = make_ref()

    first =
      Webhook.consume(
        [{:status, ref, 202}, {:data, ref, :binary.copy("a", 65536)}],
        ref,
        {0, nil}
      )

    assert {:ok, 202} = Webhook.consume([{:done, ref}], ref, first)

    assert {:error, :response_too_large} =
             Webhook.consume([{:data, ref, "x"}, {:done, ref}], ref, first)
  end
end
