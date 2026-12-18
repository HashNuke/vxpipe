defmodule Vxpipe.Gateway.Telephony.SIP.WidebandPolicyTest do
  use ExUnit.Case, async: false

  alias Vxpipe.Gateway.Telephony.SIP.G722

  @asterisk "VXPIPE_ASTERISK_G722"
  @telnyx "VXPIPE_TELNYX_SIP_G722"

  setup do
    previous = Map.new([@asterisk, @telnyx], &{&1, System.get_env(&1)})
    on_exit(fn -> System.put_env(previous) end)
    :ok
  end

  test "SIP prefers G.722 unless that provider opts out" do
    for {asterisk, telnyx, expected} <- [
          {nil, nil, [:asterisk, :telnyx]},
          {"false", nil, [:telnyx]},
          {nil, "false", [:asterisk]},
          {"false", "false", []},
          {"true", "true", [:asterisk, :telnyx]}
        ] do
      System.put_env(%{@asterisk => asterisk, @telnyx => telnyx})

      enabled =
        Path.expand("../../../../../../../config/runtime.exs", __DIR__)
        |> Config.Reader.read!(env: :test, target: :host)
        |> Keyword.fetch!(:vxpipe_gateway)
        |> Keyword.fetch!(:sip_wideband)

      assert enabled == expected

      for provider <- [:asterisk, :telnyx] do
        codecs = if provider in expected, do: [:g722, :pcmu], else: [:pcmu]
        assert G722.capabilities(%{provider: provider}, enabled) == codecs
      end
    end
  end
end
