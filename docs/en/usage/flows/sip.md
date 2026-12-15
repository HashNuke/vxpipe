---
title: Telnyx SIP trunks
description: How Telnyx SIP login selection works for incoming calls, outbound calls and phone transfers.
---

Telnyx SIP requires a host-configured trunk. The Flow editor picker is still in development.
The SIP credentials tab is available as an interactive Storybook preview.
It uses sample records and discards changes on reload.

## Choose a connection

The planned Services tab lets a tenant save several SIP logins under its
Telnyx connection. Each login is identified by its SIP username. Multiple
numbers can share one login. The Flow number picker will let you select a saved login for
a phone number. Leaving the login unset keeps the existing Call Control and
WebSocket audio path.

For example, an outgoing connection in Flow JSON can select a saved login.

```json
{
  "service": "support",
  "mode": "dial",
  "number": "+15550001001",
  "sip_credential_id": "62ca306d-8a57-472f-a9f9-0919166f9c4a"
}
```

The login ID must belong to this tenant and the selected Telnyx service.
A platform connection cannot use a tenant login. Use the same field on
a receiving participant or a phone transfer destination. Keep
passwords, usernames, API keys and media encryption keys out of Flow JSON.
If the selected login becomes unavailable, the call must fail without
switching to another login or transport.

## Prepare a Telnyx number

An incoming number must be assigned to the matching credential connection
at Telnyx. Choosing a login for an outbound call or a transfer does not
change inbound routing. Use an authorized outbound caller ID.

The connection uses TLS for SIP registration and signaling, and
SRTP for audio. Configure [Telnyx media encryption](https://support.telnyx.com/en/articles/4404575-tls-and-srtp)
on the credential connection. A username and password alone do not enable
encryption. Public cleartext trunks are unsupported. The loopback transport
is reserved for internal tests.

## Host setup

The tested profile uses the European Telnyx service `sip.telnyx.eu`. The
host registers a dedicated tenant Telnyx SIP service with an API credential,
a carrier credential connection ID and a fixed authorized caller number.
Save the login through `Vxpipe.Calls.SIPCredentials.put/5`. Use the returned
ID in the Flow. Rotating a password preserves the ID. Revoking the login
invalidates that ID permanently. Update and republish affected Flows after
adding a replacement.

Set `VXPIPE_SIP_TRUNKS` to a JSON array on the Gateway. The example uses
documentation addresses. Replace them with your own host addresses,
assigned numbers, service identifiers and the current provider media ranges.
This setting contains routing information only.

```json
[
  {
    "profile": "telnyx_tls",
    "tenant": "tenantkey1234567",
    "service": "support",
    "trunk": "123456789012345678",
    "domain": "sip.telnyx.eu",
    "bind": ["192.0.2.10", 25061],
    "peers": [["185.246.41.140", 5061], ["185.246.41.141", 5061]],
    "numbers": ["+15550001000"],
    "media_ip": "192.0.2.10",
    "media_ports": [28000, 28019],
    "remote_media_ips": ["198.51.100.0/24"],
    "remote_media_ports": [16384, 32768]
  }
]
```

The first peer receives the TLS registration. Incoming calls must arrive
on that verified connection. The listed numbers restrict incoming calls.
Use an even first media port and an odd last port for RTP and RTCP pairs.
Check the [Telnyx network ranges](https://sip.telnyx.com/) before enabling
traffic. Restart the Gateway after changing the trunk configuration.
The tested media profile uses PCMU with encrypted SRTP and SRTCP.

If registration expires or is lost, the Gateway closes the SIP account
and retries registration. This can end active calls. It does not redial.
To move a receiving number back to Call Control, drain active calls,
restore its Telnyx application assignment, and publish the matching
Call Control Flow without a SIP login.
