# Vxpipe

![Beta](https://img.shields.io/badge/status-beta-yellow)
[![Apache 2.0 license](https://img.shields.io/badge/license-Apache%202.0-blue)](LICENSE)

**Build AI voice agents that answer calls, use your tools, and bring in your team.**

With Vxpipe, customers can call from their browser or by phone. Give your agent
access to an order lookup tool, for example, and it can check a delivery date.
If the caller needs more help, the agent can privately brief a teammate before
handing over the call.

## Features

- [Inbound and outbound call flows](docs/en/usage/flows/index.md)
- [Choice of voices and speech models](docs/en/usage/flows/telephony-and-models.md)
- [Phone keypad menus for call routing](docs/en/usage/flows/keypad-menus.md)
- [In-call access to your tools via MCP](docs/en/usage/flows/calling-tools.md)
- [Transfers to AI agents or teammates](docs/en/usage/flows/transfers.md)
- [Guardrails for caller input, replies, and transfers](docs/en/usage/flows/guardrails.md)
- [Call recordings, transcripts, and tool results](docs/en/usage/call-details.md)

## Get started

[Deploy on Railway](docs/en/usage/install/railway.md) or
[install with Docker on your own server](docs/en/usage/install/docker.md).

Follow the [getting started guide](docs/en/index.md) to connect your providers
and build your first call flow.

## For developers

- **[Development workflow](docs/en/development/local-development.md)** — source setup, local tools and contributing.
- **[Architecture](docs/en/development/architecture.md)** — application boundaries and reusable Elixir components.

## License

```
Copyright 2026 Akash Manohar John

Licensed under the Apache License, Version 2.0 (the "License");
you may not use this file except in compliance with the License.
You may obtain a copy of the License at

    http://www.apache.org/licenses/LICENSE-2.0

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS,
WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
See the License for the specific language governing permissions and
limitations under the License.
```
