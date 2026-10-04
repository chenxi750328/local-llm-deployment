#!/usr/bin/env python3
"""Strata 多路 256K 压测：每路独立的 ~230K token 前缀，交替请求，
   验证 conversation parking 在满上下文下是否仍然命中，并量出真实快照字节。
"""
import json, random, time, urllib.request, subprocess, sys, os

BASE = "http://127.0.0.1:8080"
LOG = "/home/cx/src/Strata/strata-q2_0.log"
MODEL = "qwen3.8-flash-next-q2_0"


def filler(chars, seed):
    rnd = random.Random(seed)
    pool = ["alpha", "beta", "gamma", "delta", "epsilon", "zeta", "eta", "theta",
            "iota", "kappa", "lambda", "mu", "nu", "xi", "omicron", "pi", "rho",
            "sigma", "tau", "upsilon", "phi", "chi", "psi", "omega"]
    out, n = [], 0
    while n < chars:
        w = rnd.choice(pool)
        out.append(w)
        n += len(w) + 1
    return " ".join(out)


def mem():
    try:
        with open("/proc/meminfo") as f:
            mi = {l.split(":")[0]: int(l.split()[1]) for l in f if ":" in l}
        with open("/proc/swaps") as f:
            sw = [l.split() for l in f.read().splitlines()[1:]]
        used = sum(int(s[3]) for s in sw) // 1024
        return (mi["MemAvailable"] // 1024, mi["Shmem"] // 1024, used)
    except Exception:                                        # noqa: BLE001
        return (None, None, None)


def logmark():
    try:
        return os.path.getsize(LOG)
    except OSError:
        return 0


def logsince(mark):
    try:
        with open(LOG, "rb") as f:
            f.seek(mark)
            txt = f.read().decode("utf-8", "replace")
    except OSError:
        return []
    return [l for l in txt.splitlines() if "conversation cache" in l or "KV streaming" in l]


def chat(messages, label):
    body = {"model": MODEL, "messages": messages, "max_tokens": 4,
            "temperature": 0.0, "stream": False}
    req = urllib.request.Request(BASE + "/v1/chat/completions",
                                data=json.dumps(body).encode(),
                                headers={"Content-Type": "application/json"})
    mark = logmark()
    t = time.time()
    err, pn = None, None
    try:
        r = json.load(urllib.request.urlopen(req, timeout=2400))
        u = r.get("usage", {})
        pn = u.get("prompt_tokens")
    except Exception as e:                                   # noqa: BLE001
        err = repr(e)
    wall = time.time() - t
    try:
        st = json.load(urllib.request.urlopen(BASE + "/v1/status", timeout=30))
        lt = st.get("last_timings", {}) or {}
        pn = lt.get("prompt_n", pn)
        cn = lt.get("cache_n")
        pms = lt.get("prompt_ms")
    except Exception:                                        # noqa: BLE001
        cn = pms = None
    avail, shmem, swused = mem()
    print(f"\n[{label}] wall={wall:7.1f}s prompt_n={pn} reused={cn} prompt_ms={pms} "
          f"| MemAvail={avail}MiB Shmem={shmem}MiB SwapUsed={swused}MiB err={err}", flush=True)
    for ln in logsince(mark):
        if "conversation cache" in ln:
            print("    " + ln.strip(), flush=True)
    return cn


def main():
    lanes = int(sys.argv[1]) if len(sys.argv) > 1 else 2
    chars = int(sys.argv[2]) if len(sys.argv) > 2 else 1020000
    turns = int(sys.argv[3]) if len(sys.argv) > 3 else 3
    names = [chr(ord("A") + i) for i in range(lanes)]
    print(f"=== 多路 {lanes} x ~256K 压测：每路 system prompt {chars} 字符，交替 {turns} 轮 ===", flush=True)
    print(f"=== 起始内存：MemAvail={mem()[0]}MiB Shmem={mem()[1]}MiB SwapUsed={mem()[2]}MiB ===", flush=True)
    hist = {}
    for i, nm in enumerate(names):
        role = "the MAIN CONTROLLER agent" if i == 0 else f"WORKER SUBAGENT-{nm}"
        sysp = (f"You are {role} in a large project. Read the following long reference "
                f"material carefully and remember it.\n\n") + filler(chars, 100 + i)
        hist[nm] = [{"role": "system", "content": sysp}]
    for turn in range(1, turns + 1):
        for nm in names:
            hist[nm].append({"role": "user", "content": f"[{nm} turn {turn}] answer with one word."})
            cn = chat(hist[nm], f"{nm}{turn}")
            hist[nm].append({"role": "assistant", "content": "ok."})
    print(f"\n=== 结束内存：MemAvail={mem()[0]}MiB Shmem={mem()[1]}MiB SwapUsed={mem()[2]}MiB ===", flush=True)
    print("=== 全部 parking 事件（末尾 40 行）===", flush=True)
    with open(LOG, "rb") as f:
        lines = f.read().decode("utf-8", "replace").splitlines()
    for ln in lines[-40:]:
        if "conversation cache" in ln:
            print(ln, flush=True)
    print("TEST_DONE", flush=True)


if __name__ == "__main__":
    main()
