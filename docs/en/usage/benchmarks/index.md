---
title: Benchmarks
description: Choose CPU and memory limits for VxPipe and PostgreSQL using measured call loads.
sidebar:
  order: 1
  label: Sizing guide
---

For a small installation, we recommend starting with at least **1 vCPU and
1 GB RAM for VxPipe**, plus **0.5 vCPU and 512 MB RAM for PostgreSQL**.
On a Hetzner CPX32, this setup handled **29 concurrent calls** in three
trials each for WebRTC and Asterisk.

## Choosing a configuration

If you need to handle more calls, try a second vCPU first. In these tests,
adding CPU helped more than doubling VxPipe’s memory. PostgreSQL kept the
same limits throughout.

| VxPipe CPU | VxPipe RAM | WebRTC calls | Asterisk calls |
| ---: | ---: | ---: | ---: |
| 1 vCPU | 1 GB | 29 | 29 |
| 1 vCPU | 2 GB | 30 | 31 |
| 2 vCPUs | 1 GB | 50 | 50 |
| 2 vCPUs | 2 GB | 50 | 50 |

The 1 vCPU figures are the highest loads that passed three trials.
With 2 vCPUs, we tested 50 calls once per configuration. We haven’t
measured the upper limit.

Each call lasted about 14 seconds and used two turns of synthetic speech.
Test your own flows with typical call lengths, providers and recording
settings before choosing a production limit.

## Results by hosting provider

[Hetzner Cloud](./hetzner.md) — CPX32 in Falkenstein, Germany. See the
test setup, call completion rates, CPU and memory measurements, and
[all 101 trials (CSV)](../../../assets/benchmarks/hetzner-cpx32-0.8.2.csv).

[Set resource limits on Railway](../install/railway.md#first-time-setup)
