# Install VxPipe on Railway

This template deploys VxPipe, PostgreSQL and a private bucket for call details
and recordings. Railway generates the setup token and encryption keys.

## Common Use Cases

- AI receptionists and customer support
- Automating handling and making phone calls
- Website voice assistants

## Installation

1. Choose a bucket region close to your services and click **Deploy**.
2. Once deployment finishes, open **VxPipe → Variables** in Railway.
   Save `VXPIPE_ENCRYPTION_KEY` and `SECRET_KEY_BASE` in a password manager.
   **Losing the encryption key makes saved credentials unreadable.**
3. Copy `VXPIPE_SETUP_TOKEN`. Open `/auth/setup` on your VxPipe public domain,
   confirm the URL and select **Continue**.
4. Enter your email and password, paste the token into **Setup token** and
   create your Superadmin account.
5. Remove only `VXPIPE_SETUP_TOKEN` from Railway, redeploy VxPipe and sign in.

[Railway installation guide](https://vxpipe.com/en/docs/usage/install/railway/) · [Backups and recovery](https://vxpipe.com/en/docs/usage/operations/#backup-restart-and-retention)
