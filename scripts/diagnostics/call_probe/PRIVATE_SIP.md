# Private Asterisk comparison

Use an isolated PBX with **no carrier routes**. This fixture uses TLS 1.3, a verified private CA and SDES SRTP with PCMU audio. The private IPv4 addresses are fixed by the lab configuration. The caller does not resolve a destination supplied by an agent. The authenticated endpoint 1001 can reach echo at 600 or a diagnostic route at 2001. Endpoint 1002 is the human transfer destination. Vxpipe registers endpoint 2001 separately.

## Check the isolated fixture

Run the following commands from this package directory. The private directory contains a CA certificate named `ca.crt` and per-endpoint password files named `1001.password` and `1002.password`. Keep access to these files restricted to the test operator. Keep secrets and SIP traces out of commands and reports.

```sh
uv sync --frozen
VXPIPE_PRIVATE_ECHO="$HOME/.local/state/vxpipe/qa-pbx" \
  uv run --frozen pytest -q tests/test_sip.py -k real_private_echo
VXPIPE_PRIVATE_TRANSFER="$HOME/.local/state/vxpipe/qa-pbx" \
  uv run --frozen pytest -q tests/test_answer.py -k real_private_transfer
```

The first test calls 600 and checks microphone and listener audio through the PBX echo service. The second test registers a temporary 1002 receiver, then calls it directly from 1001. It checks audio in both directions, hangup and removal of the registration. Both tests are skipped unless the corresponding variable is set. Do not run these checks while another phone owns the same account.

## Answer a transfer

After checking the selected QA revision and both private routes, start the receiver just before beginning the diagnostic call.

```sh
uv run --frozen python -m call_probe.answer
```

Wait for the registration confirmation. This command handles a single transfer from 2001 to 1002. For the isolated QA transfer test, append `--accept` to schedule one keypad 1 after 1.5 seconds of quiet following the briefing if the witness negotiated telephone events. Without that flag the transfer should time out and return to the original agent. It sends a half-second tone on answer, counts incoming audio frames in memory and closes after hangup. It times out after four minutes. It has no speech provider and writes no audio files. Check the final registration removal confirmation before starting another receiver. A failed or interrupted cleanup requires checking the PBX contact list.

## Verify the PBX identity mapping

This lab binds to `172.20.0.1` and contacts `pbx.vxpipe.test` at `172.20.0.2:5061`. Its media range is 18000 through 18100. Register the server in Gateway's operator policy with `diagnostic_caller` set to `"1001"`. Use a separate username and password per endpoint. Require authorization on every endpoint, TLS for signaling and encrypted media. Disable direct media. Load the Asterisk channel, PJSIP header, caller ID, string, Echo and Dial functions. Keep SIP logging and verbose dialplan tracing disabled. This route carries a short-lived diagnostic nonce.

The probe gets a server-issued extension and nonce before calling. It checks the configured extension against the grant and sends the nonce to the PBX in `X-Vxpipe-Diagnostic`. The PBX uses the authenticated endpoint to set the caller number and replaces the display name. Only endpoint 1001 may set a diagnostic marker. The Gateway matches the incoming registration, leg and marker with a reserved grant. Calls from 1002 follow ordinary admission to 2001.

The following private dialplan requires the same authenticated endpoint identifiers as the fixture.

```ini
[internal]
exten => 600,1,Answer()
 same => n,Echo()
 same => n,Hangup()

exten => 1002,1,Set(TRANSFER_ORIGIN=${CHANNEL(endpoint)})
 same => n,GotoIf($["${TRANSFER_ORIGIN}" = "1001"]?local)
 same => n,GotoIf($["${TRANSFER_ORIGIN}" = "2001"]?local:deny)
 same => n(local),Set(CALLERID(num)=${TRANSFER_ORIGIN})
 same => n,Set(CALLERID(name)=Private PBX)
 same => n,Dial(PJSIP/1002,30)
 same => n(deny),Hangup()

exten => 2001,1,Set(VD_ORIGIN=${CHANNEL(endpoint)})
 same => n,Set(CALLERID(num)=${VD_ORIGIN})
 same => n,Set(CALLERID(name)=Private PBX)
 same => n,GotoIf($["${VD_ORIGIN}" = "1001"]?probe:ordinary)
 same => n(ordinary),GotoIf($["${VD_ORIGIN}" = "1002"]?ring:deny)
 same => n(probe),Set(VD_NONCE=${FILTER(0-9a-f,${PJSIP_HEADER(read,X-Vxpipe-Diagnostic)})})
 same => n,GotoIf($[${LEN(${VD_NONCE})} = 32]?mark:deny)
 same => n(mark),Set(CALLERID(name)=vxdiag-${VD_NONCE})
 same => n(ring),Dial(PJSIP/2001,30)
 same => n(deny),Hangup()
```

## Test G.722

Enable G.722 on the isolated endpoints and check both Asterisk channel
formats during the call. Keep PCMU available for rollback. Set the private
profile's `[sip]` field `codec` to `"g722"` to require G.722, `"prefer"` to
offer G.722 before PCMU, or `"pcmu"` for the default control. Set the
staff witness independently with `--codec g722`, `--codec prefer` or
`--codec pcmu`. The two local fixture commands above also accept
`VXPIPE_PRIVATE_CODEC=g722`. Echo terminates on the PBX. Only a call to
the Library tests Gateway media. Restore the endpoint codec lists and
verify the temporary contact has cleared after testing.

## Automatic staff pickup

Use only the separately authorized, isolated staff fixture. Its private caller
1001 reaches 2125. The primary phone is 1002. If a separate test receiver
keeps 1002 ringing until CANCEL and the approved flow has a single backup
1003, add `--backup` to register that backup instead. Verify the published
revision and exact QA grant before each call. Check for idle channels and
unused registrations before and after the test. Each invocation places
one live call and starts the paid speech runner.

```sh
uv run python -m call_probe.staff /path/to/authorized-profile.toml
```

The receiver sends its signature immediately after answering without a key
press. The caller replies with a different signature after 1.5 seconds.
Each direction reports matching 20 ms frames out of 50. At least 30 must
match in sequence with at most one missing frame between matches. The opening must match within the first two frames.
Missing prefix duration is a frame estimate relative to the best alignment.
It includes any transport and playout losses. It does not measure speech
intelligibility. A missing opening, unconfirmed call end or incomplete
deregistration makes the command fail. Inspect the result before any retry.
