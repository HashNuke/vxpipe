# VxPipe Railway template

`template.json` is the reference configuration for the Railway template
composer. Railway hosts the deployable template. Checking out this repository
does not register the template or provision any resources.

The reference limits VxPipe to 1 vCPU and Postgres to 0.5 vCPU. Each service
has a 1 GB memory limit (1,000,000,000 bytes). Check the hosted configuration
in Railway before publishing.

Run `test/shell/railway-overview` to test the overview policy offline.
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

## Release workflow

The [Docker image workflow](../../.github/workflows/docker.yml) in
`vxpipe/vxpipe` checks Railway after it publishes the latest stable image
to GHCR. Pull requests run the offline tests. They never receive Railway
credentials. The Railway job runs separately, so a failed overview update
leaves the published image intact.

Set the Actions secret `RAILWAY_API_TOKEN` to a token with access to the
template owner's workspace. Only the Railway step receives it.
[`bin/railway-overview`](../../bin/railway-overview) looks up VxPipe template
`4BJW0k` and checks owner access, the exact versioned image and both services'
resource limits. It refreshes the overview from [INSTALL.md](INSTALL.md) only
when the template is already published, the settings match and the text has
changed. The update preserves the existing category, description, image and
demo project.

The workflow cannot change the hosted service configuration. The owner
must set the image and limits in the Railway template editor and handle
first publication. Drafts and hidden templates stay private. The workflow
does not deploy services or upgrade existing installations.

## Check or retry an overview update

1. Open **Actions → Docker image → Run workflow** and select `main`. Leave
   **Update the published Railway overview** unchecked for a read-only check.
   Manual runs skip the Docker build and publish jobs.
2. Review the Railway job log. A different image or missing limit produces
   a warning and skips the update. In Railway, open template `4BJW0k`, set
   the VxPipe image to the exact release tag without the leading `v` and
   copy both services' limits from [template.json](template.json). Save and
   run the check again. For access errors, verify the Actions secret and
   workspace permissions. Keep template variables and tokens out of logs.
3. Once the check passes, run the workflow on `main` again with the update
   option selected. Check the published overview in Railway. If the job
   timed out after sending an update, start with a read-only run to see
   whether Railway already saved it.

Both modes skip Railway if `VERSION` differs from GitHub's latest stable
release. A release rerun must also match that release's tag. If `main` has
moved ahead, wait for the next stable release or edit the hosted overview
manually. To correct published text, update `INSTALL.md` on `main` and run
the check and update again.
