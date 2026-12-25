# Deploy and Host VxPipe with Railway

[VxPipe](https://vxpipe.com) is an open-source voice agent platform for building and running AI-powered phone and browser conversations.

## About Hosting VxPipe

Railway connects VxPipe to its database and storage, sets up HTTPS and generates installation secrets.

## Common Use Cases

- AI receptionists and customer support
- Automating handling and making phone calls
- Website voice assistants

## Why Deploy VxPipe on Railway?

You can deploy from the official VxPipe image without building it or managing a server.

## Dependencies for VxPipe

The template includes PostgreSQL for application data and a private bucket for recordings. Start with one VxPipe replica.

### Deployment Dependencies

You can create your account without provider credentials. Add [provider credentials](https://vxpipe.com/en/docs/usage/integrations/) when you’re ready to make calls.

## After Deployment

1. Open **VxPipe → Variables** in Railway.
2. Back up `VXPIPE_ENCRYPTION_KEY` and `SECRET_KEY_BASE` securely.
3. Copy `VXPIPE_SETUP_TOKEN`.
4. Open your VxPipe domain and complete the initial account setup using this token.
5. Remove only `VXPIPE_SETUP_TOKEN` and deploy the staged changes.

**Keep your encryption key safe.** Losing it makes stored credentials unreadable.

## Documentation

- [Railway installation and configuration](https://vxpipe.com/en/docs/usage/install/railway/)
- [Backups and recovery](https://vxpipe.com/en/docs/usage/operations/#backup-restart-and-retention)
