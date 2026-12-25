[![VxPipe](.github/assets/vxpipe.svg)][home]

# Opensource voice agents platform

[![Apache License 2.0](https://img.shields.io/badge/License-Apache_2.0-376c94)](LICENSE)
[![Changelog](https://img.shields.io/badge/Changelog-50535a?logo=keepachangelog&logoColor=white)](CHANGELOG.md)
[![CI on main](https://github.com/HashNuke/vxpipe/actions/workflows/ci.yml/badge.svg?branch=main)][ci]
<br>
[![Elixir 1.20](https://img.shields.io/badge/Elixir-1.20-67458a?logo=elixir&logoColor=white)](.tool-versions)
[![Phoenix 1.8](https://img.shields.io/badge/Phoenix-1.8-67458a?logo=phoenixframework&logoColor=white)](apps/vxpipe_console/mix.exs)
[![React 19](https://img.shields.io/badge/React-19-087a9a?logo=react&logoColor=61dafb)](apps/vxpipe_console/assets/package.json)
[![MCP Client 2025-11-25](https://img.shields.io/badge/MCP_Client-2025--11--25-6552a5?logo=modelcontextprotocol&logoColor=white)][mcp-client]
[![MCP Server 2025-11-25](https://img.shields.io/badge/MCP_Server-2025--11--25-6552a5?logo=modelcontextprotocol&logoColor=white)][mcp-server]

**VxPipe** lets you self-host voice agents for phone and browser calls. Choose
your models, connect your tools, and decide when a teammate should take over.

[![Install on Railway](.github/assets/railway.svg)][railway]&ensp;[![Run with Docker](.github/assets/docker.svg)][docker]

> Created by [@HashNuke](https://github.com/HashNuke)

No per-minute platform fee. Bring your own servers.

[Docs][docs] · [Flow editor demo][editor] · [Call details demo][call]

## Features

- 🧠 [15+ AI providers][models]
- 🎙️ [Native speech-to-speech][speech]
- 📞 [Inbound and outbound phone calls][connections]
- 🌐 [WebRTC][web], [SIP][sip] and [Asterisk][asterisk]
- 🎛️ [Visual flow editor][flows]
- 🔌 [MCP integrations][tools]
- 🧩 [Call variables][variables] and [data requests][requests]
- 🔢 [Keypad menus][keypad]
- 🛡️ [Guardrails][guardrails]
- 🤝 [AI and human handoffs][transfers]
- 🔒 [Private briefings][briefings]
- 🎧 [Multitrack call recording][recording]
- 💬 [Transcripts and tool history][details]
- 📊 [Latency and audio diagnostics][diagnostics]

## For developers

- Start calls and manage flows through the [HTTP API][api] or [Platform MCP][mcp].
- Embed call details in your app with [`@vxpipe/react`](packages/react) and [`@vxpipe/core`](packages/core).
- [Run VxPipe locally][development] or [explore the Elixir architecture][architecture].

## License

Copyright 2026 Akash Manohar John

VxPipe is licensed under the [Apache License, Version 2.0](LICENSE).
See [NOTICE](NOTICE) for third-party notices.

[home]: https://vxpipe-web.akash-98c.workers.dev/
[ci]: https://github.com/HashNuke/vxpipe/actions/workflows/ci.yml
[mcp-client]: https://vxpipe-web.akash-98c.workers.dev/en/docs/usage/flows/calling-tools/#select-mcp-tools
[mcp-server]: https://vxpipe-web.akash-98c.workers.dev/en/docs/development/platform-mcp-clients/#protocol-negotiation
[railway]: https://vxpipe-web.akash-98c.workers.dev/en/docs/usage/install/railway/
[docker]: https://vxpipe-web.akash-98c.workers.dev/en/docs/usage/install/docker/
[docs]: https://vxpipe-web.akash-98c.workers.dev/en/docs/
[editor]: https://vxpipe-web.akash-98c.workers.dev/en/demo/flow-editor/
[call]: https://vxpipe-web.akash-98c.workers.dev/en/demo/call-details/
[models]: https://vxpipe-web.akash-98c.workers.dev/en/docs/usage/flows/telephony-and-models/#models-and-speech
[speech]: https://vxpipe-web.akash-98c.workers.dev/en/docs/#two-voice-pipelines
[connections]: https://vxpipe-web.akash-98c.workers.dev/en/docs/usage/flows/telephony-and-models/
[web]: https://vxpipe-web.akash-98c.workers.dev/en/docs/usage/flows/#direction-and-entry-participant
[sip]: https://vxpipe-web.akash-98c.workers.dev/en/docs/usage/flows/sip/
[asterisk]: https://vxpipe-web.akash-98c.workers.dev/en/docs/usage/flows/asterisk/
[flows]: https://vxpipe-web.akash-98c.workers.dev/en/docs/usage/flows/
[tools]: https://vxpipe-web.akash-98c.workers.dev/en/docs/usage/flows/calling-tools/
[variables]: https://vxpipe-web.akash-98c.workers.dev/en/docs/usage/flows/variables/
[requests]: https://vxpipe-web.akash-98c.workers.dev/en/docs/usage/flows/in-call-data-requests/
[keypad]: https://vxpipe-web.akash-98c.workers.dev/en/docs/usage/flows/keypad-menus/
[guardrails]: https://vxpipe-web.akash-98c.workers.dev/en/docs/usage/flows/guardrails/
[transfers]: https://vxpipe-web.akash-98c.workers.dev/en/docs/usage/flows/transfers/
[briefings]: https://vxpipe-web.akash-98c.workers.dev/en/docs/usage/flows/transfers/#private-briefings
[recording]: https://vxpipe-web.akash-98c.workers.dev/en/docs/usage/flows/recording/
[details]: https://vxpipe-web.akash-98c.workers.dev/en/docs/usage/call-details/
[diagnostics]: https://vxpipe-web.akash-98c.workers.dev/en/docs/usage/call-details/#passive-latency-diagnostics
[api]: https://vxpipe-web.akash-98c.workers.dev/en/docs/usage/platform-api/
[mcp]: https://vxpipe-web.akash-98c.workers.dev/en/docs/usage/platform-mcp/
[development]: https://vxpipe-web.akash-98c.workers.dev/en/docs/development/local-development/
[architecture]: https://vxpipe-web.akash-98c.workers.dev/en/docs/development/architecture/
