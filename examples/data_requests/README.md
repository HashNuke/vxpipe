# Local data request receiver

This example accepts signed requests at `POST /crm` on loopback. It returns synthetic CRM data to the dedicated Vxpipe endpoint before acknowledging delivery. Use synthetic calls only.

From the project root, run the focused integration test to see an HTTP exchange without configuring any secrets.

```sh
mix test --include integration apps/vxpipe_console/test/integration/data_request_receiver_test.exs
```

Prepare a private JSON file outside the repository. Restrict its permissions
to your account. Copy the verification values from **Manage credentials** in
the [agent tool](../../docs/en/usage/integrations.md#register-the-receiver).

| Field | Value |
| --- | --- |
| `tenant` | Expected tenant key |
| `origin` | Vxpipe HTTPS origin |
| `endpoint_id` | Endpoint ID for this URL |
| `public_keys` | Array of tenant public keys, current first and optionally the previous key during rotation |
| `callback_token` | Current callback token for this URL |
| `port` | Optional local port, defaults to 4100 |

Keep credentials out of the URL and command line.

```sh
mix run --no-start examples/data_requests/run.exs < "$HOME/.config/vxpipe/receiver.json"
```

Use a dedicated public HTTPS destination that forwards only `POST /crm` to the local listener. Vxpipe rejects loopback destinations. The example accepts a loopback HTTP origin only for a local Vxpipe test server. It never uses a callback address from a webhook.

Declare `crm_info.acquired`, `crm_info.customer_id`, `customer.name`, `customer.tier` and `customer.marketing_opt_in`. Give the requesting agent read access to both sections. Keep `crm_info` read-only for all agents. In the agent's [data_request tool](../../docs/en/usage/flows/calling-tools.md#request-data-during-a-call), enter your HTTPS webhook URL and select the nullable boolean `crm_info.acquired` as the success field. Approve sharing, save the tool and save the callback token before dismissing the one-time view. The receiver can update the declared fields in these sections. The marketing opt-in is deliberately false even when the lookup succeeds.

Use one receiver per tenant and destination. The example verifies the signature over the exact request bytes, allows five minutes of clock skew and rejects expired requests. A bounded in-memory ledger coalesces duplicate deliveries until expiry. An uncertain callback may be retried with the same ID and body. A real integration should durably record its job before acknowledging delivery and preserve deduplication across restarts. A 2xx callback can include a terminal missing-participant receipt. Inspect the receipt before assuming any value changed.
