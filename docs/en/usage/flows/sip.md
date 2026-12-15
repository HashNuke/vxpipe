---
title: Telnyx SIP trunks
description: How Telnyx SIP login selection will work for incoming calls, outbound calls and phone transfers.
---

Telnyx SIP support is in development. Keep existing numbers on Call Control.
The SIP credentials tab is available as an interactive Storybook preview.
It uses sample records and discards changes on reload.

## Choose a connection

The planned Services tab lets a tenant save several SIP logins under its
Telnyx connection. Each login is identified by its SIP username. Multiple
numbers can share one login. The Flow number picker will let you select a saved login for
a phone number. Leaving the login unset keeps the existing Call Control and
WebSocket audio path.

A Flow will store only the selected record ID in `sip_credential_id`. Keep
passwords, usernames, API keys and media encryption keys out of Flow JSON.
If the selected login becomes unavailable, the call must fail without
switching to another login or transport.

## Prepare a Telnyx number

An incoming number must be assigned to the matching credential connection
at Telnyx. Choosing a login for an outbound call or a transfer does not
change inbound routing. Use an authorized outbound caller ID.

The planned connection uses TLS for SIP registration and signaling, and
SRTP for audio. Configure [Telnyx media encryption](https://support.telnyx.com/en/articles/4404575-tls-and-srtp)
on the credential connection. A username and password alone do not enable
encryption. Public cleartext trunks are unsupported. The loopback transport
is reserved for internal tests.
