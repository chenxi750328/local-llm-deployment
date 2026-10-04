#!/usr/bin/env python3
"""Strata 双路交替 A/B：验证 conversation parking 是否生效（读 /v1/status + 引擎日志）"""
import json, random, time, urllib.request, subprocess, sys

BASE = "http://127.0.0.1:8080"
LOG = "/home/cx/src/Strata/strata-q2_0.log"


def filler(chars, seed):
    rnd = random.Random(seed)
    pool = ["alpha", "beta", "gamma", "delta", "epsilon", "zeta", "eta", "theta",
            "iota", "kappa", "lambda", "mu", "nu", "xi", "omicron", "pi"]
    out = []
    n = 0
    while n < chars:
        w = rnd.choice(pool)
        out.append(w)
        n += len(w) + 1
    return " ".join(out)


def status():
    d = json.load(urllib.request.urlopen(BASE + "/v1/status", timeout=20))
    lt = d.get("last_timings", {}) or {}
    return lt.get("prompt_n"), lt.get("cache_n"), lt.get("prompt_ms"), d.get("activity", {})


def chat(messages, label):
    body = {"model": "qwen3.8-flash-next-q2_0", "messages": messages,
            "max_tokens": 8, "temperature": 0.0, "stream": False}
    req = urllib.request.Request(BASE + "/v1/chat/completions",
                                 data=json.dumps(body).encode(),
                                 headers={"Content-Type": "application/json"})
    t = time.time()
    try:
        r = json.load(urllib.request.urlopen(req, timeout=900))
        err = None
    except Exception as e:                                  # noqa: BLE001
        r, err = {}, repr(e)
    wall = time.time() - t
    pn, cn, pms, act = status()
    print(f"[{label}] wall={wall:6.1f}s prompt_n={pn} cache_n(reused)={cn} prompt_ms={pms} "
          f"in_flight={act.get('in_flight')} err={err}", flush=True)
    return pn, cn


def log_tail(n=25):
    with open(LOG, "rb") as f:
        data = f.read()
    lines = data.decode("utf-8", "replace").splitlines()
    return lines[-n:]


def main():
    size = int(sys.argv[1]) if len(sys.argv) > 1 else 12000
    sysA = "You are CONTROLLER-A, the main agent. " + filler(size, 1)
    sysB = "You are WORKER-B, a subagent. " + filler(size, 2)
    hist = {"A": [{"role": "system", "content": sysA}],
            "B": [{"role": "system", "content": sysB}]}
    print(f"=== 双路交替 A/B，每路 system prompt 约 {size} 字符 ===", flush=True)
    for turn in (1, 2, 3):
        for lane in ("A", "B"):
            hist[lane].append({"role": "user", "content": f"[{lane} turn {turn}] reply with one word."})
            pn, cn = chat(hist[lane], f"{lane}{turn}")
            hist[lane].append({"role": "assistant", "content": "ok."})
    print("\n=== 引擎日志尾部（看 parking 决策）===", flush=True)
    for ln in log_tail(30):
        print(ln, flush=True)


if __name__ == "__main__":
    main()
