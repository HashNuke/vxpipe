# Changelog

## 0.8.2 - 2026-12-25

### Changed

- The Railway template now has one setup guide covering first-account creation and key backup. The installation guide explains how to set optional CPU and memory limits and verify a restore.
- After a stable image release, GitHub Actions can refresh the published Railway overview when the template points to that release. The template owner still sets the image tag in Railway.

## 0.8.1 - 2026-12-25

### Changed

- The integrations page shows logos from VxPipe storage and uses bundled artwork or the plug icon when a logo is missing or unavailable.
- Console now fetches integrations from `https://directory.vxpipe.com`. You can remove `VXPIPE_INTEGRATIONS_DIRECTORY_ORIGIN` from existing deployments.
- On an empty installation, Console opens guided setup for a Demo tenant automatically. Creating a tenant by name opens the same guide for that tenant, with options to connect services or go straight to its dashboard.
- The first-account form now labels the **Local setup proof** field **Setup token**.

## 0.8.0 - 2026-12-25

### Added

- Use one `VXPIPE_ENCRYPTION_KEY` to protect the data keys stored in PostgreSQL.
  Use [`bin/keys`](docs/en/usage/operations.md#rotate-data-keys) in the image
  to verify stored credentials, rotate data keys and retire unused ones.
  Back up the key separately from PostgreSQL. Fresh development checkouts
  generate it once during `bin/setup`.
- Build the [VxPipe Docker image](docs/en/development/local-development.md#build-the-docker-image)
  from a clean checkout with Docker. Run it as a non-root user with a read-only
  root filesystem and writable `/tmp`. The image includes Console assets, native
  speech support and database migrations. Pull `ghcr.io/vxpipe/vxpipe:0.8.0`
  for this release or use `latest` to follow stable releases. For
  [Railway](docs/en/usage/install/railway.md) and other hosted deployments,
  you can use managed HTTPS ingress and store recordings and call details
  in a virtual-hosted S3 bucket.
- In Call Details, open the icon after the call ID to see recording exclusions,
  missing audio and gaps in call history together.
- Follow active calls in Call Details with automatic updates for messages,
  transfers and tool results. Scroll up to pause following new messages.
  Connection loss hides speaker activity and switches to periodic refresh.
- Connect a coding agent from the optional Platform MCP step in onboarding.
  Switch between Services and Platform MCP or continue without granting access.
- Install vxpipe-flow-editor from the [skills catalogue](https://vxpipe.com/docs/skills)
  or the agent skills index. Both link to [versioned downloads](https://github.com/vxpipe/skills/releases).
- Check integration submissions offline with
  [`bin/validate-integrations`](integrations/README.md).
- Connect Airtable, Intercom, Make, Notion, Slack, Stripe, Supabase and Zapier
  from the [MCP directory](docs/en/usage/integrations.md#connect-an-mcp).
  Choose United States or European Union for Intercom. Listings can also ask
  for a server URL to save as a custom connection. Zendesk Bridge and Zoho CRM
  are available as previews through this setup.
- [Run the offline suite in parallel](docs/en/development/testing.md#local-checks)
  with `bin/test-parallel`. [Profile the test suite](docs/en/development/testing.md#measuring-test-time-and-overlap) with
  `bin/profile-tests` and compare test coverage and assertions with `bin/test-overlap`.
- Define an incoming staff phone with its own ring time and one optional backup in a flow.
  The caller stays on hold while the primary ring stops and the backup connects.
  Outgoing SIP calls send a silent frame on answer to open the return audio path.
  When a staff phone answers automatically, VxPipe holds the start of the greeting until the call is ready.
  Start a phone-only flow without setting up a language model when a phone service is connected.
  A caller held until hangup no longer makes a playable recording appear incomplete.
  Call Details shows when the phone was busy, went unanswered, declined the call or failed to connect.
- Let VxPipe [retry a timed-out data request](docs/en/usage/flows/in-call-data-requests.md#choose-who-retries)
  after the agent explains the retry and the caller has a second to interrupt.
  The editor enables this for new data requests. Existing flows keep their
  current behavior. A repeated delivery of the same notice cannot restart
  a finished retry.
- Play recordings in [Call details](docs/en/usage/call-details.md#recording-and-published-details)
  at speeds from 0.75× to 2×. Select a spoken line’s timestamp to jump to
  its audio, including an opening that starts on the first recorded frame.
- Check a draft with `validate_flow` through
  [Platform MCP](docs/en/usage/platform-mcp.md#check-a-draft-before-saving)
  without saving the flow or placing a call.
- Connect [custom MCP servers](docs/en/usage/integrations.md#connect-an-mcp)
  with browser-based OAuth. Tenants can use a shared platform account or
  connect their own.

### Changed

- **Breaking** VxPipe no longer accepts `VXPIPE_CREDENTIAL_KEY_ID` or
  `VXPIPE_CREDENTIAL_KEYS`. There is no automatic migration for databases
  using the old keyring. A new `VXPIPE_ENCRYPTION_KEY` cannot recover those
  credentials. Keep the original installation, keys and a matching database
  backup until you have verified a separate migration.
- Fresh production installations require `VXPIPE_SETUP_TOKEN` to create the
  first Superadmin. Remove it after setup.
- **Breaking** Send the JSON flow definition as `flow_definition` in HTTP
  requests and read it from `flow.flow_definition` in detail responses.
  `mix vxpipe.flow.show` also returns `flow_definition`. HTTP rejects the old
  `source` field. Platform MCP already uses `flow_definition`. Flow IDs,
  revisions and the portable document schema are unchanged.
- Incoming flows now reject dialed or transfer-only staff as the first handler
  during validation. Select an agent or a human configured to receive new calls.
  Transfers to dialed staff still work.
- The [flow editor skill](https://github.com/vxpipe/skills/tree/main/skills/vxpipe-flow-editor) now explains
  how to separate lookup consent from a transfer, verify a retry and confirm
  that a call has a playable recording.
- The [flow editor](docs/en/usage/flows/telephony-and-models.md) now uses the
  same searchable connection dropdown for callers, callees and transfer
  destinations, whether or not Asterisk is configured.

### Fixed

- New VxPipe versions can browse compatible integrations without waiting for
  the directory to register each release.
- MCP clients now see the installed VxPipe version when they connect.
- A completed transfer no longer prompts the departing desk to reply.
- When a caller presses a transfer key during a greeting, the desk
  can now explain a refusal and answer the next question.
- Native transfer checks wait briefly for the current caller’s permitted
  final words when the request arrives before transcription finishes.
  A newer turn invalidates approval for the earlier request.
- After asking a caller to wait for a single blocking lookup, an LLM desk
  without guardrails can answer when the result arrives. The follow-up
  cannot call another tool.
- A speech-to-speech lookup proposed mid-sentence waits for the caller’s
  final transcript and turn end before reserving a request, including
  calls with a separate speech recognizer. If the agent has already
  started speaking, the lookup waits for that audio to finish. An
  interruption cancels the pending proposal.
- Keypad transfers wait for approval before playing hold audio. Blocked
  transfers skip the connection beep. The original desk can tell the
  caller it is still available without automatically retrying.
- Call Details restores retained caller lines from completed native speech
  turns and links native replies to their first recorded frames.
- The room recording follows the caller across reconnects and leaves out
  joining music played only to staff.
- Call Details shows “Recorded with exclusions” when recording policy
  suppressed audio. Confirmed capture failures take priority and remaining
  audio stays playable.
- Call details retain whether the remote party, agent, API or duration limit ended
  the call when the room reports that outcome.
- Speech-to-speech agents allow up to five seconds for audio already in
  progress to finish before ending a call. Callers can still hang up immediately.
- Approved greetings and hold lines can play even when the agent cannot
  read its own transcript. Blocked speech stays silent.
- A caller no longer waits alone after the last connected staff phone hangs up.
  Active transfers continue, and ending the call cancels outstanding invitations.
- SIP keypad presses now reach menu and in-call actions. Repeated packets for
  the same press trigger only one action.
- Distinguish turn checks in the flow editor, explain how to replace an invalid
  call handler and flag unsupported speech recovery on Asterisk.
- [Call recordings](docs/en/usage/call-details.md#recording-and-published-details)
  now include the last moments of speech buffered when a call ends. A goodbye
  could previously be cut off mid-word. Call Details distinguishes known
  recording exclusions from incomplete audio when coverage is available.
- Asterisk and SIP calls now start with the configured recording service.
  Saving or publishing a flow warns when new calls cannot be recorded,
  even if older recordings are still available.
- [Data requests](docs/en/usage/flows/in-call-data-requests.md) now give
  LLM agents a separate turn for the wait announcement. A spoken offer
  cannot start a lookup in the same response, and duplicate requests
  no longer prompt repeated announcements over the wait music.
- A spoken sentence after a short pause in the same agent turn now keeps
  its [playback link](docs/en/usage/call-details.md#recording-and-published-details)
  when the first recorded frame starts just after the speech event.

### Removed

- The `POST /api/onboarding/demo-tenant/samples` endpoint for installing
  sample flows has been removed. Existing flows require no changes.
