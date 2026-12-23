---
title: Asterisk SIP accounts
description: Route incoming calls and human transfers through a private Asterisk server.
---

A SIP account is a login on your PBX. An extension is a destination in its dialplan. Asterisk can route calls between local accounts without a carrier or public telephone number. Reaching the public telephone network requires a separate route on the PBX.

## Connect an account

1. Ask the host administrator to approve your Asterisk server and configure TLS and SRTP.
2. In tenant **Integrations** choose **Connect SIP**. Enter a connection name, server, TLS port, SIP username and password. Add the extension for display. If the PBX uses a different username for authentication, enter that as well.
3. Wait for **Registered**. If registration is rejected, check the login and authentication realm. If unreachable, check private routing, port, certificate and server availability.
4. Choose **Manage** to review the saved details. The password stays masked. Use **Edit** to replace it. Leave it empty to retain the current password for an unchanged login. Remove flow references before deleting the account or changing the server or login identity.

## Route calls

In **Call settings**, search **Incoming connection** for your account and publish the flow. Assign one published incoming flow to a registration. Choose a separate account for each additional incoming route.

To transfer a call to a person, add them to the agent’s transfer destinations. Under the human participant’s **Transfer connection** choose an account and enter the destination extension. The PBX controls caller ID. The Telnyx and Twilio options use their own number pickers.

In **Calls**, the first line identifies the remote party. **To** or **From** identifies the local account. A withheld caller may have no displayed number.

To [ring a person first](index.md#ring-a-staff-phone-first), choose a fixed
staff extension distinct from the incoming account’s extension. For example,
route the incoming extension 2001 to staff extension 1002 with 1003 as the
only backup. Check that the PBX permits both outbound destinations and that
neither routes back to 2001.

## Host configuration

Enable the registration directory on a single Gateway for each PBX. Two independent Gateways registering the same login may displace each other. Use one canonical server name per private address and port.

Configure the Asterisk endpoints with TLS, SDES SRTP, PCMU, direct media disabled and contact rewriting for connection reuse. Restrict signaling and RTP to private peers. Give Vxpipe a dedicated dialplan context that cannot dial public numbers. For example, with registered PJSIP endpoints 2001 and 1002, these two contexts allow incoming calls to the flow and a transfer to the desk.

```ini
[local-callers]
exten => 2001,1,Dial(PJSIP/2001,30)
[flow-transfer]
exten => 1002,1,Dial(PJSIP/1002,30)
```

Set VXPIPE_WRITE_TELEPHONY_CONNECTION_TYPES=true and configure VXPIPE_ASTERISK_SERVERS as a JSON array. Replace the sample addresses with the private PBX and local interface. The server name must match the certificate. Use the actual PBX realm and media port ranges. Mount only the public CA certificate in the runtime.

```json
[{"server":"pbx.example.test","port":5061,"realm":"pbx.example.test","ip":"172.20.0.2","bind":"172.20.0.1","ca_file":"/run/vxpipe/pbx-ca/ca.crt","media_ports":[28020,28121],"remote_media_ports":[18000,18100]}]
```

Allow a registration lifetime of 120 seconds. Vxpipe requests a refresh halfway through the lease. Asterisk does not need to answer CRLF keepalive probes.

If a transfer rings and disconnects about 30 seconds after answer, check the PBX Contact in the successful INVITE response. For a numeric TLS Contact, advertise the approved private IPv4 address and TLS port. The gateway continues to verify the configured server name against the certificate.

If calls connect with one-way audio, verify the addresses in the SDP, the allowed media ranges on both hosts and the selected codec. Check each direction in **Call details → Audio Quality** before attributing missing speech to the network.

## Wideband audio

Gateway prefers G.722 by default. Allow `g722,ulaw` on both Asterisk
endpoints and check the PBX's translation capabilities.
Registration tests credentials. Each dialog independently negotiates
audio, including a new staff leg.
Check the read and write formats on both PBX channels. A narrowband
endpoint can limit the whole call even if Gateway reports G722.

The build needs Rust and Cargo. Gateway checks its packaged encoder and
decoder before offering G.722. It can fall back to offered PCMU when
wideband is unavailable. A failed active codec ends the call. To roll
back to PCMU only, drain calls, set `VXPIPE_ASTERISK_G722=false` and
restart Gateway. Keep the updated report readers because older
versions can reject mixed call histories.
