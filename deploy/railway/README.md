# Deploy and Host VxPipe with Railway

[VxPipe](https://vxpipe.com) is an open-source voice agent platform for building and running AI-powered phone and browser conversations.

## About Hosting VxPipe

This template provisions VxPipe, PostgreSQL and a private storage bucket for call details and recordings. Railway automatically configures networking, database connections and installation secrets.

Start with a single VxPipe replica.

## Common Use Cases

- AI receptionists and customer support
- Automating handling and making phone calls
- Website voice assistants

## After Deployment

1. Open **VxPipe → Variables** in Railway.
2. Back up `VXPIPE_ENCRYPTION_KEY` and `SECRET_KEY_BASE` securely.
3. Copy `VXPIPE_SETUP_TOKEN`.
4. Open your VxPipe domain and complete the initial account setup using this token.
5. Remove only `VXPIPE_SETUP_TOKEN` and deploy the staged changes.

**Keep your encryption key safe.** Losing it makes stored credentials unreadable.

## Documentation

- [Railway installation and configuration](https://vxpipe.com/en/docs/usage/install/railway/)
- [Integrations and credentials](https://vxpipe.com/en/docs/usage/integrations/)
- [Backups and recovery](https://vxpipe.com/en/docs/usage/operations/#backup-restart-and-retention)
