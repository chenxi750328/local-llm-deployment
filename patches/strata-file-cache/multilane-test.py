#!/usr/bin/env python3
"""Alternate several long conversations against the running Strata server.

Each lane keeps its own message history, so turn N of a lane repeats turn N-1
plus a small delta: the engine should serve it from the conversation cache and
read only the delta. Parking and restoring a lane's image is what the file arena
carries, so this is also what proves a switch no longer costs a full prefill.

Reports, per request: how much the conversation cache reused (cache_n), how much
was actually read (prompt_n), prefill rate, wall clock, plus where the image a
switch displaced went.
"""
import argparse
import json
import os
import random
import re
import time
import urllib.request

WORDS = ("alpine basin cascade delta ember fathom granite hollow inlet juniper kestrel lagoon "
         "marble nimbus orchard plummet quarry ripple summit tundra upland vertex willow zenith "
         "amber birch cedar dune elm fern grove heath isle jetty knoll larch meadow north oak").split()

ROOT = ("You are a careful assistant. Answer every question with the single word that is asked for, "
        "and nothing else. Never explain, never apologise, never add punctuation.")


def filler(rng, chars):
    """Deterministic prose of about `chars` characters, distinct per lane."""
    out = []
    total = 0
    while total < chars:
        line = " ".join(rng.choice(WORDS) for _ in range(40))
        out.append(f"{line}.")
        total += len(line) + 2
    return " ".join(out)


def post(body, timeout=3600):
    data = json.dumps(body).encode()
    req = urllib.request.Request("http://127.0.0.1:8080/v1/chat/completions", data=data,
                                 headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=timeout) as response:
        return json.loads(response.read())


def engine_pid():
    for name in os.listdir("/proc"):
        if not name.isdigit():
            continue
        try:
            with open(f"/proc/{name}/cmdline", "rb") as handle:
                cmd = handle.read().decode(errors="replace")
        except OSError:
            continue
        if "engine/strata\x00" in cmd and "strata-vision" not in cmd:
            return name
    return None


def arena_rss(pid):
    """Resident KiB and reserved KiB of the conversation arena mapping."""
    if not pid:
        return None, None
    try:
        with open(f"/proc/{pid}/smaps", encoding="utf-8", errors="replace") as handle:
            in_block = False
            rss = size = 0
            for line in handle:
                if re.match(r"^[0-9a-f]+-", line):
                    in_block = "strata-conv" in line
                elif in_block and line.startswith("Size:"):
                    size += int(line.split()[1])
                elif in_block and line.startswith("Rss:"):
                    rss += int(line.split()[1])
            return rss, size
    except OSError:
        return None, None


def mem_available_gib():
    with open("/proc/meminfo") as handle:
        for line in handle:
            if line.startswith("MemAvailable:"):
                return int(line.split()[1]) / 1048576
    return None


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--tokens", type=int, default=32768, help="target prompt tokens per lane")
    parser.add_argument("--lanes", type=int, default=2)
    parser.add_argument("--rounds", type=int, default=3, help="turns per lane")
    parser.add_argument("--model", default="qwen3.8-flash-next-q2_0")
    parser.add_argument("--seed", type=int, default=7)
    parser.add_argument("--dump-first", action="store_true", help="print the first response and stop")
    parser.add_argument("--stop-after", type=int, default=0, help="stop after this many requests (0 = all)")
    args = parser.parse_args()

    rng = random.Random(args.seed)
    pid = engine_pid()
    print(f"engine pid={pid}  靶标 {args.tokens} tokens/lane  {args.lanes} 路  {args.rounds} 轮", flush=True)
    print(f"起始 MemAvailable={mem_available_gib():.2f} GiB  "
          f"arena rss={arena_rss(pid)[0]} KiB / size={arena_rss(pid)[1]} KiB", flush=True)

    # Calibrate characters per token with one short probe, so the long prompts
    # land near the target instead of needing several slow attempts.
    probe = " ".join(rng.choice(WORDS) for _ in range(4000))
    reply = post({"model": args.model, "max_tokens": 1, "temperature": 0,
                  "messages": [{"role": "user", "content": probe}]})
    used = reply["usage"]["prompt_tokens"]
    cpt = len(probe) / max(used, 1)
    print(f"标定：{len(probe)} 字符 = {used} tokens  => {cpt:.3f} 字符/token", flush=True)
    chars = int(args.tokens * cpt)
    print(f"每路填充 {chars} 字符 ≈ {args.tokens} tokens\n", flush=True)

    lanes = []
    for lane in range(args.lanes):
        lanes.append({
            "name": f"lane{lane}",
            "messages": [{"role": "system", "content": ROOT},
                         {"role": "user", "content": filler(rng, chars) + "\n\nQuestion: say OK"}],
        })

    results = []
    stopping = False
    for turn in range(args.rounds):
        for lane in lanes:
            if args.stop_after and len(results) >= args.stop_after:
                stopping = True
                break
            body = {"model": args.model, "max_tokens": 8, "temperature": 0,
                    "messages": lane["messages"]}
            if args.dump_first:
                print("--- 首个响应原文")
                print(json.dumps(post(body), ensure_ascii=False)[:2000])
                return
            before_mem, before_rss = mem_available_gib(), arena_rss(pid)[0]
            t0 = time.time()
            reply = post(body)
            elapsed = time.time() - t0
            after_mem, after_rss = mem_available_gib(), arena_rss(pid)[0]
            timings = reply.get("timings") or {}
            usage = reply.get("usage") or {}
            message = reply["choices"][0]["message"]
            text = (message.get("content") or message.get("reasoning_content") or "").strip()
            row = {
                "lane": lane["name"], "turn": turn,
                "cache_n": timings.get("cache_n"), "prompt_n": timings.get("prompt_n"),
                "prompt_ms": timings.get("prompt_ms"), "prefill_tok_s": timings.get("prompt_per_second"),
                "decode_tok_s": timings.get("predicted_per_second"),
                "elapsed_s": round(elapsed, 1),
                "prompt_tokens": usage.get("prompt_tokens"),
                "mem_gib": round(after_mem, 2) if after_mem is not None else None,
                "arena_rss_delta_mib": (round((after_rss - before_rss) / 1024) if (after_rss is not None and before_rss is not None) else None),
                "reply": text[:20],
            }
            results.append(row)
            print(f"{row['lane']} turn{turn}: cache_n={row['cache_n']} read={row['prompt_n']} "
                  f"prefill={row['prefill_tok_s']} tok/s ({row['prompt_ms']} ms) "
                  f"wall={row['elapsed_s']}s mem={row['mem_gib']}G arenaΔ={row['arena_rss_delta_mib']}MiB "
                  f"reply={row['reply']!r}", flush=True)
            # Continue this lane: the next turn repeats every token sent so far.
            lane["messages"].append({"role": "assistant", "content": text or "OK"})
            lane["messages"].append({"role": "user", "content": f"Question {turn+1}: say OK"})
        if stopping:
            break

    out_path = os.environ.get("MULTILANE_OUT", f"/tmp/multilane-results-{os.getpid()}.json")
    with open(out_path, "w") as handle:
        json.dump(results, handle, indent=1)
    print(f"\n明细写入 {out_path}")


if __name__ == "__main__":
    main()
