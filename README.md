[![VxPipe](.github/assets/vxpipe.svg)][home]

# Opensource voice agents platform

**VxPipe** lets you self-host voice agents for phone and browser calls. Choose
your models, connect your tools, and decide when a teammate should take over.

[![Install on Railway](.github/assets/railway.svg)][railway]&ensp;[![Run with Docker](.github/assets/docker.svg)][docker]

**Beta** · [Apache 2.0 license](LICENSE) · No per-minute platform fee. Hosting and provider costs are separate.

## Try the library front desk

> Hi! Do you have *Great Expectations*?

1. [Listen to the nine-second call][sample] as the agent checks the catalog.
2. [Open call details][call], expand `search_catalog`, and select **Response** to see where “shelf C02” came from.
3. [Try the flow editor][editor]. Select **Front desk** to change the greeting or inspect the **Guardrails** tab.

No account or installation needed. Edits stay in your tab and reset on reload.

## Build your first flow

After [installation][docs], connect your providers in the Console. Create a
[flow][flows] to choose who answers, which tools they can use, and who can
take over. Publish it when you’re ready to take calls.

- **[Phone and browser calls][connections]** — Take calls over WebRTC or SIP. Make and receive calls with Twilio or Telnyx.
- **[15+ AI providers][models]** — Use speech-to-speech or combine transcription, language, and voice models.
- **[MCP tools][tools]** — Let the agent keep talking while it looks up an order or checks a calendar.
- **[Call variables][variables]** — Pass a book title between agents so the caller only has to say it once.
- **[Data requests][requests]** — Ask your system to verify a membership before allowing a transfer.
- **[Keypad menus][keypad]** — Let callers press 1 for renewals or 2 for a librarian.
- **[Guardrails][guardrails]** — Stop an agent from promising a renewal it hasn’t confirmed.
- **[Transfers][transfers]** — Switch agents or brief a teammate privately before they accept the call.
- **[Call details][details]** — Review multitrack recordings alongside transcripts, tool results, and response times.

## For developers

- Start calls and manage flows through the [HTTP API][api] or [Platform MCP][mcp].
- Embed call details in your app with [`@vxpipe/react`](packages/react) and [`@vxpipe/core`](packages/core).
- [Run VxPipe locally][development] or [explore the Elixir architecture][architecture].

---

Copyright 2026 Akash Manohar John · [Third-party notices](NOTICE)

[home]: https://vxpipe-web.akash-98c.workers.dev/
[railway]: https://vxpipe-web.akash-98c.workers.dev/en/docs/usage/install/railway/
[docker]: https://vxpipe-web.akash-98c.workers.dev/en/docs/usage/install/docker/
[docs]: https://vxpipe-web.akash-98c.workers.dev/en/docs/
[sample]: https://vxpipe-web.akash-98c.workers.dev/#demo
[call]: https://vxpipe-web.akash-98c.workers.dev/en/demo/call-details/
[editor]: https://vxpipe-web.akash-98c.workers.dev/en/demo/flow-editor/
[flows]: https://vxpipe-web.akash-98c.workers.dev/en/docs/usage/flows/
[connections]: https://vxpipe-web.akash-98c.workers.dev/en/docs/usage/flows/telephony-and-models/
[models]: https://vxpipe-web.akash-98c.workers.dev/en/docs/usage/flows/telephony-and-models/#models-and-speech
[tools]: https://vxpipe-web.akash-98c.workers.dev/en/docs/usage/flows/calling-tools/
[variables]: https://vxpipe-web.akash-98c.workers.dev/en/docs/usage/flows/variables/
[requests]: https://vxpipe-web.akash-98c.workers.dev/en/docs/usage/flows/in-call-data-requests/
[keypad]: https://vxpipe-web.akash-98c.workers.dev/en/docs/usage/flows/keypad-menus/
[guardrails]: https://vxpipe-web.akash-98c.workers.dev/en/docs/usage/flows/guardrails/
[transfers]: https://vxpipe-web.akash-98c.workers.dev/en/docs/usage/flows/transfers/
[details]: https://vxpipe-web.akash-98c.workers.dev/en/docs/usage/call-details/
[api]: https://vxpipe-web.akash-98c.workers.dev/en/docs/usage/platform-api/
[mcp]: https://vxpipe-web.akash-98c.workers.dev/en/docs/usage/platform-mcp/
[development]: https://vxpipe-web.akash-98c.workers.dev/en/docs/development/local-development/
[architecture]: https://vxpipe-web.akash-98c.workers.dev/en/docs/development/architecture/
