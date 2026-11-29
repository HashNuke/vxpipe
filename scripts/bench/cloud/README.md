# Dedicated cloud room benchmark

Build on a prepared Linux checkout with the same CPU architecture and compatible userspace as the target. Run `bin/setup` once to prepare the project's toolchains, patched dependencies and model. The image includes a production release, its native libraries, matching ExUnit and only the test helpers needed for the three local-provider room scenarios. The controller needs Docker, SSH, curl, gzip and tar. The Hetzner launcher also uses hcloud, jq and OpenSSL.

```sh
scripts/bench/cloud/build-image vxpipe-room-bench:local
scripts/bench/cloud/run-hetzner vxpipe-room-bench:local ./cpx22-results
```

The launcher defaults to CPX22 in Falkenstein and the registered public key corresponding to `~/.ssh/hetzner-23-apr-2026`. Optional positional arguments after the output directory select the SSH private key, location and server type. It looks up Canonical's latest LTS, creates a fresh VM and copies the image over SSH. On exit it requests shutdown and deletes the server matching the run's unique name and label. The controller needs valid Hetzner Cloud credentials through its usual CLI configuration.

For another cloud provider, provision a dedicated VM with the current Ubuntu LTS, root SSH access and a compatible architecture. Run:

```sh
scripts/bench/cloud/run-on-host root@HOST ~/.ssh/cloud-key vxpipe-room-bench:local ./cloud-results
```

This command checks the OS version, installs Docker and Python from Ubuntu packages, transfers the image, runs the sweep and downloads results. The provider-specific caller owns shutdown and destruction. Each trial starts a fresh network-isolated container, with no Docker CPU or memory cap or BEAM scheduler override. The existing room acceptance deadlines, resource guard and four-turn protocol apply. The local pseudo-VPS workflow keeps its own resource limits.

The sweep runs duplex STS, LLM + TTS with caller STT/Silero, and turn-based STS. Both STS scenarios use provider-native transcripts. It qualifies each scenario at two rooms, searches up to 512 and records the highest count passing three consecutive trials and the adjacent count that missed qualification. Scheduling jitter can produce mixed outcomes. These short trials measure local provider simulation and application processing, without a public network call or long-duration soak.

Each new output directory contains host and image metadata, per-trial logs, a JSONL record with latency and per-container cgroup memory peak, and `summary.json`. To run an individual lane directly on a prepared host:

```sh
python3 sweep.py vxpipe-room-bench:local results --mode llm_tts --ceiling 128
```
