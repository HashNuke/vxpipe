# Deploy VxPipe on Railway

The template provisions VxPipe, PostgreSQL with persistent storage, and a
private bucket for call details and recordings. Only VxPipe needs a public
domain. Railway supplies its hostname, database connection and bucket
credentials. Start with one replica.

## Before saving credentials

1. Open the VxPipe service variables after deployment. Copy
   `VXPIPE_ENCRYPTION_KEY` to a protected password manager. Preserve
   `SECRET_KEY_BASE` separately. Keep both values stable across redeployments.
2. Open the generated HTTPS domain at `/auth/setup`. Confirm the public URL.
   Select **Continue**. On **Setup SuperAdmin Account**, paste
   `VXPIPE_SETUP_TOKEN` into **Setup token** below **Confirm password**.
   Version 0.8.0 calls this field **Local setup proof**. Create the first
   Superadmin. If setup fails, recheck the token and re-enter your password.
3. Remove `VXPIPE_SETUP_TOKEN`, redeploy, and sign in again. The token cannot
   recover a lost account. A populated installation awaiting initial setup
   uses a local operator proof issued with `mix vxpipe.login` from a separate
   trusted source checkout. The release image contains no Mix tooling.
4. Save a credential and verify it after redeployment. Test call details
   and, if enabled, recording playback.

## Backups and recovery

Back up PostgreSQL and bucket contents separately. Restore the database
into an isolated environment with the original encryption key. Run
`/app/bin/keys verify` in the VxPipe service, then check a saved credential
and an artifact. Verify the backup before optionally sealing the encryption
key. Do not rely on being able to reveal it later. Check the original key is
present when cloning an environment, before starting against restored data.
A newly generated key cannot decrypt an old database.

Keep secrets out of support requests. If verification fails, stop and check
the database and matching key. Do not reset the keyring.
