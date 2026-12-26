---
title: Benchmarks
description: Compare concurrent WebRTC and Asterisk calls by hosting provider, CPU and memory.
sidebar:
  order: 11
---

Use these results as a starting point for sizing VxPipe. Test your own call
flows before deciding how much traffic to accept.

## Hetzner Cloud CPX32

**VxPipe 0.8.2 · Falkenstein, Germany · 26 December 2026**

On this host, **1 vCPU handled 29–31 concurrent calls** across three successful
trials per configuration. With **2 vCPUs**, all four configurations completed
50 calls in a single trial each. We didn't test higher loads with 2 vCPUs.

### Concurrent calls

With VxPipe limited to 1 vCPU, we looked for the highest load where every
call passed in three trials. The last column shows how many calls passed in
each trial when we added one more caller.

| Call type | VxPipe RAM | Passed all 3 trials | Next load and results |
| --- | ---: | ---: | --- |
| WebRTC | 1 GB | 29 | 30 calls → 29, 30, 28 |
| WebRTC | 2 GB | 30 | 31 calls → 19, 31 |
| Asterisk | 1 GB | 29 | 30 calls → 25, 30, 30 |
| Asterisk | 2 GB | 31 | 32 calls → 32, 24 |

### What changed with a second vCPU?

We kept RAM and PostgreSQL limits fixed and repeated the next load in the
table above. All calls passed in three trials for each configuration.
We also compared both CPU limits at **50 simultaneous calls**.

| Call type | VxPipe RAM | Passed at 1 vCPU | Passed at 2 vCPUs |
| --- | ---: | ---: | ---: |
| WebRTC | 1 GB | 3/50 | 50/50 |
| WebRTC | 2 GB | 3/50 | 50/50 |
| Asterisk | 1 GB | 11/50 | 50/50 |
| Asterisk | 2 GB | 23/50 | 50/50 |

CPU was the main constraint in this workload. VxPipe regularly reached its
1 vCPU limit when calls began missing turns. Across all trials, VxPipe
memory peaked at **537 MB**.

PostgreSQL ran with **0.5 vCPU and 512 MB RAM** throughout. It briefly
reached its CPU limit and peaked at **303 MB** including file cache, or
**193 MB** excluding inactive file cache. We sampled each container every
200 ms and measured peak CPU over roughly one second.

[Download all 101 trials with CPU and memory measurements (CSV)](../../assets/benchmarks/hetzner-cpx32-0.8.2.csv)

### Test setup

- **Host** — Hetzner CPX32 with 4 shared vCPUs and 8 GB RAM. The VM reported
  an AMD EPYC-Genoa processor. Docker limited VxPipe to the resources shown
  above. PostgreSQL 18.7, Asterisk 22.5 and MorseCode Audio ran in separate
  containers on the same host, outside VxPipe’s limits.
- **Calls** — We ran 2,428 calls over WebRTC or a private Asterisk SIP
  connection. Each caller sent two Morse signals over 14 seconds. A local
  MorseCode Audio API handled speech recognition and synthesis, and a
  simulated language model returned a fixed reply.
- **Success criteria** — VxPipe had to transcribe both inputs, deliver both
  replies, hang up as expected and close the database archive without losing
  events.

These short calls exclude external provider latency, public phone networks
and recording uploads. Longer calls and more complex flows can change capacity.

[View Railway sizing recommendations](./install/railway.md#first-time-setup)
