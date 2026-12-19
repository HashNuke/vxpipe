---
title: Telnyx SIP trunks
description: How Telnyx SIP login selection works for incoming calls, outbound calls and phone transfers.
---

Use **WebSocket** for the usual Call Control audio path. Choose a SIP login to
use an encrypted Telnyx credential connection. Each SIP connection needs
a trunk configured on your Vxpipe host.

## Save a SIP login

1. Open your tenant’s Telnyx connection in **Integrations**. In **General**,
   save the tenant’s own API key, public key and Voice API application.
   The platform connection cannot own a tenant login.
2. Open **SIP credentials** and choose **Add credentials**. Enter the SIP
   username and password from your active Telnyx credential connection.
3. Choose **Save credentials**. Vxpipe checks the login and SRTP setting
   with Telnyx. Your administrator must have set up the matching trunk.
   You can save several logins, each identified by its username.

To rotate a password, update it at Telnyx and then edit the saved login.
The login ID stays the same. The usage count includes the latest draft
and the published revision of each Flow. Remove the login from both
before deleting it. Deleting a saved login leaves the connection at
Telnyx intact.

## Choose a connection

In **Call settings → Connection**, select **Telnyx** from **Incoming connection**
or **Outgoing connection**. For a transfer, open the human participant’s
**Connection** tab and select **Telnyx** from **Transfer connection**.
Under **Connection type**, leave **WebSocket** selected for Call Control
or choose a saved login such as **SIP: demoSupport**. Several numbers
can share one login.

When you switch connection types or SIP logins, the editor checks your
selected number against the new connection. If you can use it, it stays
selected at the top of the list. Otherwise, choose another number or
switch back. Incoming calls require a number assigned to that connection.
For outgoing calls and transfers, the destination is separate from your
Telnyx caller ID.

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

The `telnyx_tls` profile defaults to Europe (`sip.telnyx.eu`). Set
`"region": "us"` for the United States (`sip.telnyx.com`). Omit `domain`
and `peers` to derive the TLS identity, Digest realm and both signaling
peers from the region. Explicit settings must match that region. A single
pinned peer disables failover. Select media ranges separately.

The host registers a dedicated tenant Telnyx SIP service with an API credential,
a carrier credential connection ID and a fixed authorized caller number.
Pin the service to the tenant’s primary Telnyx API credential. Save the
login in Integrations or through `Vxpipe.Calls.SIPCredentials.put/5`.
Revocation invalidates the login ID permanently. A replacement gets a
new ID. Update and republish affected Flows when switching logins.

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
    "region": "eu",
    "bind": ["192.0.2.10", 25061],
    "numbers": ["+15550001000"],
    "media_ip": "192.0.2.10",
    "media_ports": [28000, 28019],
    "remote_media_ips": ["198.51.100.0/24"],
    "remote_media_ports": [16384, 32768]
  }
]
```

The Gateway registers with the first peer. A transport failure, SIP
transaction timeout or 503 allows one attempt with the second peer.
Authentication and certificate errors do not authorize a switch.
Incoming calls must arrive on the newly verified binding. Existing calls
cannot move between connections. The listed numbers restrict incoming calls.
Use an even first media port and an odd last port for RTP and RTCP pairs.
Check the [Telnyx network ranges](https://sip.telnyx.com/) before enabling
traffic. Restart the Gateway after changing the trunk configuration.
Gateway prefers G.722 by default for Telnyx SIP and keeps SRTP and
SRTCP encryption enabled.
This setting leaves Call Control WebSocket audio unchanged. Verify
[HD Voice eligibility](https://support-v2.telnyx.com/en/articles/8394071-hd-voice-number-feature)
for the inbound number and for the outbound caller ID, including any
override. Allow G.722 followed by G711U on the inbound SIP connection.
Check the region, carrier and destination device. A PSTN segment can
remove upper frequencies even on a negotiated G.722 call.

G.722 delivers 16 kHz mono audio using an 8 kHz RTP clock. Both codecs
use 20 ms frames. The Gateway falls back to offered PCMU and rejects a
dialog with no common supported codec. For PCMU only, drain calls, set
`VXPIPE_TELNYX_SIP_G722=false` and restart Gateway. No credential change is needed.

Vxpipe requests a ten-minute registration and renews it after 90% of the
lifetime Telnyx grants. It sends a keepalive over the same TLS connection
every three minutes. A missing pong can end the registration.

If registration expires or is lost, the Gateway closes the SIP account
and retries registration. This can end active calls. It does not redial.
To move a receiving number back to Call Control, drain active calls,
restore its Telnyx application assignment, and publish the matching
Call Control Flow without a SIP login.
