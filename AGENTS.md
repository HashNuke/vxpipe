# Vxpipe

Run `bin/setup` in each checkout/worktree for dependencies, assets, local secrets
and isolated databases/ports. Safe to rerun; optional `--with-lynx`.

## Related repositories

This checkout and its supporting repositories share the same parent directory.
The integration directory definitions live in this repository's `integrations/`.
Resolve supporting checkouts relative to this repository: `../vxpipe-integrations-web`
contains the directory publisher/API. The `../vxpipe-docs` checkout contains the
website and documentation from `HashNuke/vxpipe-web` (its local directory retains
the previous name).
Look for other supporting repositories alongside these under `../`.

## Project hygiene

Work in small, coherent checkpoints that leave the umbrella usable. Keep the
implementation, focused tests, and relevant documentation for a checkpoint
together.

Use red-green-refactor for behavior changes:

1. Write the smallest focused test that describes the desired externally
   observable behavior, then run it and confirm it fails for the expected reason.
2. Implement the smallest coherent change that makes the test pass.
3. Refactor only after the test is green, while keeping the focused test and the
   broader relevant umbrella suite green.

Do not write the implementation first and backfill tests. Documentation-only,
comment-only, configuration-only, and mechanical changes with no runtime behavior
may skip the initial red test, but still require proportionate verification.

Do not add tests for behavior guaranteed and tested by Elixir, OTP, or another
dependency. Test project-owned contracts, integration boundaries, supervision
decisions, failure handling, and protocols.

For substantial research or architecture changes, add a focused document under
`~/notes/vxpipe/docs/` that records the decision, rejected alternatives,
implications, and verification evidence. Do not create decision documents for simple status checks
or routine mechanical edits.

Never read or modify `~/.config/vxpipe/live_providers.env` file

### Labnotes

- For research and implementation tasks, create a labnotes file with
  `bin/create-labnotes` and a two-to-four-word hyphenated task name.
- Use the resulting file under `~/notes/vxpipe/labnotes/` as checkpoint labnotes.
  Update it as work progresses with what worked, what did not, barriers encountered,
  workarounds, decisions and their rationale, and relevant test evidence.
- Keep labnotes factual and useful to the next person resuming the task. They do
  not replace internal documentation under `~/notes/vxpipe/docs/` or user-facing
  documentation under the project repository’s `docs/`.
- Do not create labnotes for simple status checks, read-only inspection, or a
  request that only runs an existing command or script.
- When commits are requested, commit labnotes in the notes repository and code
  in the project repository; reference the implementation commit when useful.
- `~/notes/vxpipe/` also holds planning records that are not user-facing documentation:
  implementation milestones in `~/notes/vxpipe/milestones/` and deferred issues in
  `~/notes/vxpipe/issues/`. `bin/create-labnotes` files stay at the top level of
  `~/notes/vxpipe/labnotes/`.

Internal design, architecture, and research documents belong in
`~/notes/vxpipe/docs/`. Reserve this repository’s `docs/` for user-facing
documentation. Design documents live in `~/notes/vxpipe/docs/design/`. Project
records are shared across worktrees through `~/notes/vxpipe`, not copied into
each checkout.

### Implementation milestones

- Implementation specifications and progress checklists live in
  `~/notes/vxpipe/milestones/`. Start with
  [the milestones index](https://github.com/HashNuke/notes/blob/main/vxpipe/milestones/index.md), whose Markdown checklist
  gives the intended implementation order.
- Milestone filenames and titles are descriptive and unnumbered. Only the index
  owns implementation order; reordering or inserting a milestone must not require
  renaming files or changing their identities.
- Each milestone describes a runnable vertical slice, its prerequisites,
  approved contracts, implementation tasks, and automated/manual acceptance checks.
  Read its linked design sources and prerequisite milestones before implementation.
- Use Markdown task lists (`- [ ]` and `- [x]`) to track actual implementation and
  verification. A written or reviewed specification is not an implemented milestone;
  leave the index entry unchecked until the milestone's acceptance gates pass.
- Keep the milestone checklist, evidence, and index synchronized with implementation
  work across the notes and project repositories. Record blockers or approved
  scope changes rather than checking off partial work. Deferred issues in `~/notes/vxpipe/issues/` do not become requirements merely
  by being linked.
- Review each new or materially changed milestone for missing contracts and dependency
  order. Record that design review separately from implementation progress.

### Changelog

- Record every new feature in the root `CHANGELOG.md` under `## Unreleased`
  and `### Added`. Use `### Changed`, `### Fixed` or `### Removed` for other
  user-facing changes. Create a heading only when it has an entry.
- Describe what users can now do or what they need to change. When refining
  an unreleased feature, update its existing bullet to describe the result.
- When a commit is requested, stage the changelog with the implementation,
  tests and docs. Review `git diff --cached -- CHANGELOG.md` and include the
  entry in the same commit.
- When preparing a release, rename `## Unreleased` to `## X.Y.Z - YYYY-MM-DD`
  using the root `VERSION` file and the release date. Include the dated notes
  with the version change before tagging. Start a new `## Unreleased` above
  the latest release with the first user-facing change after the tag.

### Git and commit hygiene

- Inspect `git status --short` and the relevant diffs before and after changes.
  Preserve user changes and unrelated work already in the worktree.
- Do not create commits unless the user asks. When asked, make each commit one
  coherent, usable checkpoint and include its implementation, tests,
  documentation, and relevant lockfile changes together.
- Avoid WIP, fixup, and vague commits. Use a concise imperative subject. Use the
  body to record motivation, architectural decisions, migration concerns, and
  verification when those details are not obvious from the diff.
- Stage exact paths and inspect `git diff --cached` before committing. Do not use
  broad staging such as `git add -A` in a dirty worktree.
- Commit `mix.lock` with dependency changes and the frontend package-manager
  lockfile with JavaScript dependency changes.
- Never commit credentials, secrets, personally identifiable data, local absolute
  paths, `_build`, `deps`, `node_modules`, coverage output, or release artifacts.
- Do not amend, rebase, reset, force-push, delete branches, or undo existing
  commits unless the user explicitly requests that exact operation.

## Elixir and OTP guidelines

- Never access lists using bracket/index syntax. Use pattern matching,
  `Enum.at/2`, or `List` functions.
- Do not use map access syntax on structs. Access struct fields directly or use
  the struct's public API.
- Bind the result of `case`, `cond`, `if`, and `with` expressions when the
  resulting value is needed; rebinding only inside a branch does not update the
  outer binding.
- Keep one top-level module per file. Do not nest multiple modules in one file.
- Never call `String.to_atom/1` on external input. Prefer fixed mappings or
  `String.to_existing_atom/1` only when the set is already controlled.
- Predicate functions should end in `?`; reserve `is_*` names for guards.
- Use standard `Date`, `Time`, `DateTime`, and `Calendar` functionality unless a
  genuinely unsupported parsing requirement exists.
- Give OTP supervisors and registries explicit names in child specs.
- Start dynamic children through their owning `DynamicSupervisor`, not by calling
  worker `start_link/1` functions directly from arbitrary processes.
- Use `Task.async_stream/3` for bounded concurrent enumeration and choose an
  explicit timeout, commonly `:infinity` for work whose caller owns the full
  lifecycle.
- Keep GenServer calls bounded and avoid cyclic synchronous calls between
  processes.
- Use `terminate/2` only for best-effort cleanup. Correctness must come from
  links, monitors, supervision, and explicit lifecycle operations.

## Single Responsibility Principle

- Give every umbrella application, module, process, and supervisor one cohesive
  reason to change.
- Application modules should compose and supervise rather than implement
  unrelated domain, transport, persistence, and presentation concerns.
- Avoid generic `Utils`, `Helpers`, `Manager`, or `Service` dumping grounds. Name
  modules after the responsibility they own.
- Split a module when it accumulates unrelated collaborators, unrelated state,
  separate callback families, or multiple independent reasons to test or deploy
  it. SRP does not require one function per module; keep a cohesive concept
  together.
- Test behavior at the boundary that owns it. Do not reach across umbrella
  applications to test another application's private implementation.
- Enforce dependency direction in `mix.exs`; architectural boundaries that exist
  only by convention will eventually be crossed.

## Dependency and Mix guidelines

- Read task documentation with `mix help TASK` before using unfamiliar Mix tasks
  or options.
- Add dependencies to the umbrella child that directly owns their use.
- Prefer the standard library and existing dependencies. Add a dependency only
  when it owns meaningful behavior the project should not implement itself.
- Do not use `mix deps.clean --all` as a routine troubleshooting step.
- Keep runtime environment reads in `config/runtime.exs`; do not bake secrets or
  deployment-specific addresses into compile-time configuration.
- Never commit or log API keys, secrets, access tokens, signed URLs, raw
  authorization headers, or environment-file contents.

## Testing guidelines

- `vxpipe-call-probe` (`call_probe`) uses paid speech models on every live call.
  Use it only for a few targeted diagnostic or verification calls, one at a time.
  Never use it for benchmarks, load tests, concurrent calls, or repeated test
  matrices. Use offline audio replay, recorded fixtures, or provider doubles for
  those workloads.
- Use `start_supervised!/1` for processes started by tests so ExUnit reliably
  cleans them up.
- Do not synchronize tests with `Process.sleep/1` or assert liveness with
  `Process.alive?/1`.
- Use `Process.monitor/1` and assert the corresponding `:DOWN` message when
  testing termination.
- Use `_ = :sys.get_state(pid)` or a project-owned acknowledgement when a test
  must wait until a process has handled earlier messages.
- Keep external-service and network interoperability tests in an explicitly
  tagged integration lane that is excluded from the default suite.
- Run telephony and AI provider live tests with `bin/livetests run`. Copy
  `config/live_providers.env.example` to
  `~/.config/vxpipe/live_providers.env` and fill only the credentials needed.
  The runner loads that file only for its child `mix test` process. No arguments
  run all live provider tests; pass Mix arguments such as
  `--only live_deepgram apps/vxpipe_gateway/test/integration` to select a
  provider. Selected Deepgram tests generate missing speech samples with one
  Deepgram TTS request, then reuse the files for later runs. Review generated
  samples before committing them.
  Configured-service live room tests belong to Console; select the ElevenLabs
  case with `--only live_elevenlabs
  apps/vxpipe_console/test/integration/elevenlabs_configured_room_test.exs`.
- Keep tests in the umbrella application that owns the behavior. Run focused
  tests from that child application's directory when iterating.

## Storybook organization and page composition

- Treat the root Storybook as the UI source of truth across milestones. Keep
  the design system, feature components and assembled pages in one catalogue.
  Keep React SDK stories under `Vxpipe/React`. For Console, use
  `Vxpipe/Console/shared/<Component>` for shared controls and patterns,
  `Vxpipe/Console/<Domain>/components/<Component>` for feature compositions
  and `Vxpipe/Console/<Domain>/<Page>` for assembled pages.
- Maintain one canonical `*.stories.tsx` file per component or page. Update
  existing stories in place, preserve story IDs and reuse typed fixtures.
  Add stories for distinct states. Never fork a page by milestone, theme
  or viewport.
- Grow the design system as features need it. Extend existing components
  with reusable variants first. When promoting shared behavior out of a
  feature, migrate consumers in the same change. Review shared stories
  alongside all affected pages and user flows.

### Presentational views and containers

- Build the presentational view first. Compose pages from shared and feature
  views. Define typed display props and callbacks for user actions. Keep
  markup, styling and local interaction state such as focus or tooltip
  visibility in the view.
- Keep page and feature containers separate from reusable views. Containers
  fetch data, handle navigation, apply permission and business rules, and
  translate results into display props. Keep the app shell independent of
  feature workflows by passing it translated navigation and authorized actions.
- Render the actual production UI components and page views in Storybook.
  Never create Storybook-only UI components, duplicate page implementations
  or recreate production markup and styling in stories. Limit stories to
  typed fixtures, callbacks, decorators and interaction checks.

## Storybook approval for every milestone

- Read the milestone and audit the catalogue before implementation. Map each
  affected page, component and user flow to existing stories and identify
  gaps. Design the full milestone in Storybook before wiring production
  containers, backend logic, database changes or integrations.
- Build or update the views and interaction checks for applicable loading,
  empty, success, error, validation, disabled and permission states. Show
  intermediate states during refreshes, filtering, pagination and submissions.
  Use shared skeletons matching the affected layout, preserve entered values
  and unaffected controls, prevent duplicate submissions and clear pending
  states on success, failure or cancellation.
- Use the same localization and formatting as production. Announce loading
  status, mark busy regions, hide decorative placeholders from assistive
  technology and respect reduced motion.
- Support light and dark themes for every page and component. Default to
  light regardless of operating system settings. Review both themes with
  the Storybook toolbar on phone and desktop, including keyboard focus,
  contrast, long text and overlays.
- Run `npm run storybook` and `npm run build-storybook` from the umbrella
  root. Present links to every affected story and wait for explicit user
  design approval before integration. Record the approved scope and revision
  in Vxpipe labnotes. Return material UI changes for approval.
- For milestones with no visible changes, document that finding and confirm
  scope with the user at the same checkpoint. Keep design approval separate
  from implementation acceptance and rendered production UI verification.

## UI and browser verification

- Inspect every UI or web application change in a rendered browser. Source
  review and automated tests do not replace checking the interface itself.
- Use `agent-browser` for browser inspection. Choose headless Chrome when visual
  fidelity, layout, CSS, responsive behavior, accessibility, interactions, or
  browser APIs matter. Choose Lightpanda for faster DOM, content, navigation, or
  basic interaction checks that do not require Chromium rendering fidelity.
- Cover the relevant viewport sizes and important states in a bounded inspection
  pass. If the application cannot run or browser inspection is blocked, record
  that limitation explicitly instead of implying the UI was verified.

## Completion checks

For code or dependency changes, run these from the umbrella root and fix
project-owned failures before finishing:

```shell
mix format --check-formatted
mix compile --warnings-as-errors
mix credo --strict
mix test
mix deps.unlock --check-unused
```

Every behavior change must be verified with Lynx. Add or update the relevant
laws under the owning app’s `test/laws/`, demonstrate failure on a mutation
or an unsafe counterexample, and run `bin/verify-lynx` from the umbrella root.
Keep runtime tests for integration boundaries and document any model assumptions.
See [formal verification](docs/en/development/testing.md#formal-verification).

For documentation-only changes, verify the changed documentation and use
proportionate checks when it changes generated configuration.

## Documentation references

### Model Context Protocol

- [MCP House client and server](https://github.com/HashNuke/mcp_house)
- [Approved protocol profile](https://modelcontextprotocol.io/specification/2025-11-25)
- [MCP lifecycle](https://modelcontextprotocol.io/specification/2025-11-25/basic/lifecycle)
- [Streamable HTTP transport](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports)
- [Official client/server conformance framework](https://github.com/modelcontextprotocol/conformance)
- [Conformance integration guide](https://github.com/modelcontextprotocol/conformance/blob/main/SDK_INTEGRATION.md)
- [Everything reference server](https://github.com/modelcontextprotocol/servers/tree/main/src/everything)

### Jido

- [Jido AI documentation](https://hexdocs.pm/jido_ai/)
- [Jido AI Agent](https://hexdocs.pm/jido_ai/Jido.AI.Agent.html)
- [Jido request lifecycle and concurrency](https://hexdocs.pm/jido_ai/request_lifecycle_and_concurrency.html)
- [Standalone ReAct runtime](https://hexdocs.pm/jido_ai/standalone_react_runtime.html)
- [Jido Action documentation](https://hexdocs.pm/jido_action/)

### ReqLLM

- [ReqLLM documentation](https://hexdocs.pm/req_llm/)
- [ReqLLM tools](https://hexdocs.pm/req_llm/ReqLLM.Tool.html)
- [ReqLLM context](https://hexdocs.pm/req_llm/ReqLLM.Context.html)
- [ReqLLM streaming responses](https://hexdocs.pm/req_llm/ReqLLM.StreamResponse.html)

### Pipecat

- [React SDK overview](https://docs.pipecat.ai/api-reference/client/react/overview.md)
- [React SDK components](https://docs.pipecat.ai/api-reference/client/react/components.md)
- [React SDK hooks](https://docs.pipecat.ai/api-reference/client/react/hooks.md)
- [Voice UI Kit](https://voiceuikit.pipecat.ai/)
- [Small WebRTC transport](https://docs.pipecat.ai/api-reference/client/js/transports/small-webrtc)
- [RTVI standard](https://docs.pipecat.ai/client/rtvi-standard)

### Elixir WebRTC

- [ExWebRTC](https://hexdocs.pm/ex_webrtc/ExWebRTC.PeerConnection.html)

### Caddy and Tailscale

- [Caddyfile concepts](https://caddyserver.com/docs/caddyfile/concepts)
- [Caddy reverse proxy](https://caddyserver.com/docs/caddyfile/directives/reverse_proxy)
- [Caddy certificates on Tailscale](https://tailscale.com/docs/integrations/web-servers/caddy/caddy-certificates)
