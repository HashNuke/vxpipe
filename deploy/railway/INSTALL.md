# Deploy and Host VxPipe with Railway

[VxPipe](https://vxpipe.com/) is an open-source platform for building voice agents
that answer phone calls or talk to visitors in a browser. Design a conversation
visually, choose your speech and language models, connect tools, and decide when
to transfer a caller to a person.

[Try the flow editor](https://vxpipe.com/en/demo/flow-editor/) · [View the source](https://github.com/vxpipe/vxpipe)

## About Hosting VxPipe

Railway gives VxPipe a public HTTPS address, generates the installation secrets
and connects the database and private storage. You can create your account
before adding provider credentials.

### Create your first account

1. After deployment, open **VxPipe → Variables** in Railway. Back up
   `VXPIPE_ENCRYPTION_KEY` and `SECRET_KEY_BASE` in a password manager.
   **Losing the encryption key makes saved credentials unreadable.**
2. Copy `VXPIPE_SETUP_TOKEN`. Open the VxPipe public domain at `/auth/setup`,
   confirm the installation URL and select **Continue**.
3. Enter your email and password. Paste the token into **Setup token**
   (**Local setup proof** in 0.8.0) and create your Superadmin account.
4. Remove only `VXPIPE_SETUP_TOKEN` from Railway, redeploy VxPipe and sign in.

[Railway setup guide](https://vxpipe.com/en/docs/usage/install/railway/#create-the-first-superadmin) · [Backups and recovery](https://vxpipe.com/en/docs/usage/operations/#backup-restart-and-retention)

## Common Use Cases

- Answer incoming calls, look up bookings and transfer callers to staff.
- Call customers to confirm appointments and collect keypad responses.
- Add a voice assistant to a website that can use your existing tools.

## Dependencies for VxPipe Hosting

The template includes PostgreSQL with a persistent volume and a private
Railway bucket for call details and recordings.

### Deployment Dependencies

Bring your own [AI provider credentials](https://vxpipe.com/en/docs/usage/integrations/).
For phone calls, connect a [telephony provider](https://vxpipe.com/en/docs/usage/flows/telephony-and-models/)
such as Telnyx or Twilio. Railway and provider usage are billed separately.

### Why Deploy VxPipe on Railway?

Railway manages HTTPS and private networking. Start with one VxPipe replica.
You can adjust resources as your call volume grows.

### Optional resource limits

After deployment, open **Settings → Deploy → Replica Limits** on each service.
For a small installation, try 1 vCPU for VxPipe, 0.5 vCPU for PostgreSQL and
1 GB of RAM each. Monitor usage during calls before reducing these limits.
