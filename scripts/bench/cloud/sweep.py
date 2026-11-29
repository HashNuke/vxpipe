#!/usr/bin/env python3
"""Measure closed-loop room capacity in fresh containers on a dedicated Linux VM."""
import argparse
import json
import os
from pathlib import Path
import re
import secrets
import subprocess
import time

MODES = ("sts_duplex", "llm_tts", "sts_provider")


def docker(*args):
    return subprocess.check_output(["docker", *args], text=True).strip()


def trial(image, mode, rooms, result_dir):
    name = "vxpipe-bench-" + secrets.token_hex(5)
    log = result_dir / f"{mode}-{rooms}-{name}.log"
    started = time.monotonic()
    script = '''/app/bin/vxpipe eval 'Code.require_file("/app/bench/trial.exs")'
rc=$?
echo "BENCH_PEAK $(cat /sys/fs/cgroup/memory.peak)"
exit "$rc"'''
    args = ["docker", "run", "--name", name, "--network", "none",
            "-e", "APP_HOST=localhost", "-e", "SECRET_KEY_BASE",
            "-e", "VXPIPE_CALL_LOAD_PROFILE=capacity", "-e", f"VXPIPE_BENCH_MODE={mode}",
            "-e", f"VXPIPE_BENCH_ROOMS={rooms}", image, "sh", "-c", script]
    try:
        with log.open("w") as output:
            process = subprocess.run(args, stdout=output, stderr=subprocess.STDOUT,
                                     env={**os.environ, "SECRET_KEY_BASE": secrets.token_hex(32)},
                                     timeout=150)
        state = json.loads(docker("inspect", "--format", "{{json .State}}", name))
    finally:
        subprocess.run(["docker", "rm", "-f", name], stdout=subprocess.DEVNULL,
                       stderr=subprocess.DEVNULL)
    content = log.read_text()
    report = re.search(r"^CALL_LOAD_JSON (.+)$", content, re.M)
    census = re.search(r"^BENCH_VM (.+)$", content, re.M)
    peak = re.search(r"^BENCH_PEAK (\d+)$", content, re.M)
    oom = state["OOMKilled"]
    summary = re.search(r"^1 test, ([01]) failures? \(2 excluded\)$", content, re.M)
    if not census or (not oom and (not peak or not summary)):
        raise RuntimeError(f"Incomplete trial, inspect {log} (OOMKilled={oom})")
    passed = not oom and process.returncode == 0
    if not oom and passed != (summary[1] == "0"):
        raise RuntimeError(f"Inconsistent trial exit status, inspect {log}")
    record = dict(mode=mode, rooms=rooms, passed=passed, vm=json.loads(census[1]),
                  elapsed_s=round(time.monotonic() - started, 2), peak_bytes=int(peak[1]) if peak else None,
                  log=log.name)
    if passed:
        if not report:
            raise RuntimeError(f"Missing room report in {log}")
        data = json.loads(report[1])
        if len(data["calls"]) != rooms or data["mode"] != mode:
            raise RuntimeError(f"Unexpected room evidence in {log}")
        record["first_audio_p95_ms"] = data["milliseconds"]["first_audio_ms"]["p95"]
        record["ingress_drops"] = sum(call["input_drops"]["ingress_dropped"] for call in data["calls"])
    elif oom:
        record["failure"] = "container OOM kill"
    else:
        failure = re.split(r"^\s*1\) test ", content, maxsplit=1, flags=re.M)[-1]
        error = re.search(r"^\s*\*\* \([^)]+\) ([^\n]+)", failure, re.M)
        record["failure"] = error[1].split("%{")[0].strip() if error else "assertion failed"
    with (result_dir / "trials.jsonl").open("a") as output:
        print(json.dumps(record), file=output)
    print(mode, rooms, "pass" if passed else "fail", flush=True)
    return passed


def measure(image, mode, start, ceiling, result_dir):
    def qualifies(count):
        return all(trial(image, mode, count, result_dir) for _ in range(3))
    if not qualifies(2):
        raise RuntimeError(f"{mode} failed two-room qualification")
    low, high = 2, start
    while qualifies(high):
        low = high
        if high == ceiling:
            return {"passed": low, "upper": None}
        high = min(ceiling, high + max(4, high // 4))
    while high - low > 1:
        mid = (low + high) // 2
        if qualifies(mid):
            low = mid
        else:
            high = mid
    return {"passed": low, "upper": high}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("image")
    parser.add_argument("results", type=Path)
    parser.add_argument("--mode", choices=MODES, action="append")
    parser.add_argument("--ceiling", type=int, default=512, choices=range(3, 513), metavar="3..512")
    args = parser.parse_args()
    args.results.mkdir(parents=True, exist_ok=False)
    info = json.loads(docker("image", "inspect", args.image))[0]
    host = dict(image_id=info["Id"], revision=info["Config"]["Labels"]["org.opencontainers.image.revision"],
                kernel=os.uname().release, cpus=len(os.sched_getaffinity(0)),
                memory=Path("/proc/meminfo").read_text().splitlines()[0],
                os_release=Path("/etc/os-release").read_text(), docker=docker("version", "--format", "{{.Server.Version}}"))
    (args.results / "host.json").write_text(json.dumps(host, indent=2))
    summary = {}
    for mode in args.mode or MODES:
        start = min(args.ceiling, {"sts_duplex": 105, "llm_tts": 40, "sts_provider": 18}[mode])
        summary[mode] = measure(info["Id"], mode, start, args.ceiling, args.results)
        print("BOUNDARY", mode, summary[mode], flush=True)
        (args.results / "summary.json").write_text(json.dumps(summary, indent=2))


if __name__ == "__main__":
    main()
