# VxPipe Railway template

`template.json` is the reference configuration for the Railway template
composer. Railway hosts the deployable template. Checking out this repository
does not register the template or provision any resources.

Run `bin/build-image --verify vxpipe:railway` from the repository root.
The Docker smoke test uses Python 3 to simulate two sets of generated
values, starts VxPipe against disposable PostgreSQL, completes protected
setup and checks credential decryption in a replacement container.

## Prepare a draft

Use [the installer guide](INSTALL.md) as the hosted template README.

1. Confirm anonymous pulls work for the pinned VxPipe image and that the
   release includes installation encryption, protected setup and virtual bucket support.
2. Follow the [Railway guide](../../docs/en/usage/install/railway.md) in a
   private test project. Give only VxPipe a public domain.
3. [Generate a template from that project](https://docs.railway.com/templates/create).
   In the composer, check the bucket, volume, domain, migration command,
   health check and variable references against `template.json`. Replace
   any copied credentials with the generator expressions in the file
   before sharing the template.
   Keep the generated encryption key readable until the owner backs it up.
   Keep the setup token available until the first Superadmin exists.
4. Verify a fresh install has unique secrets and its own private bucket.
   Test setup, save a credential, write call details and a recording, then
   redeploy and check login, credential access, call details and playback.
   Check the source project's credentials and resources are never reused.

Keep the template private until hosted verification is complete.
