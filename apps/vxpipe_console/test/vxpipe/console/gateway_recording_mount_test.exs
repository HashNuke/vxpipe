defmodule Vxpipe.Console.GatewayRecordingMountTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Gateway.{CallAdmission, FlowAuthoring}
  alias Vxpipe.Gateway.Telephony.CallIngress

  test "Console mounts the shared recording policy for web, incoming telephony and authoring" do
    writer = [
      enabled: true,
      targets: [:room_track, :individual_tracks],
      writer: {TestWriter, []}
    ]

    for recording <- [writer, [enabled: false]] do
      gateway = [
        managed_cleanup: [enabled: true],
        http: [
          call_admission: [enabled: true, backend: {CallAdmission, recording: recording}],
          telephony: [enabled: true, public_base_url: "https://voice.example.test"],
          flow_authoring: [enabled: true]
        ]
      ]

      mount = Vxpipe.Console.Application.gateway_mount(gateway, true)
      router = mount.endpoint.router
      assert {CallAdmission, ordinary} = router.call_admission.backend
      assert Keyword.fetch!(ordinary, :recording) == recording
      assert {CallIngress, ingress} = router.telephony.handler
      assert {CallAdmission, incoming} = Keyword.fetch!(ingress, :backend)
      assert Keyword.fetch!(incoming, :recording) == recording

      assert {FlowAuthoring, authoring} = router.flow_authoring.backend

      assert Keyword.fetch!(authoring, :recording_available) ==
               Keyword.fetch!(recording, :enabled)
    end
  end

  test "Console rejects recording with an incompatible admission backend" do
    gateway = [
      http: [
        call_admission: [enabled: true, backend: {CustomAdmission, []}],
        flow_authoring: [enabled: true]
      ]
    ]

    assert_raise ArgumentError, "recording requires the configured call-admission backend", fn ->
      Vxpipe.Console.Application.gateway_mount(gateway, true)
    end

    mount = Vxpipe.Console.Application.gateway_mount(gateway, false)
    assert mount.endpoint.router.call_admission.backend == {CustomAdmission, []}
  end
end
