#!/usr/bin/env python3
"""合成探针：隔离 arena 机制的落盘量。

复刻 ConversationArena 的做法：在 NVMe 上建一个未链接文件、mmap MAP_SHARED、
写入 N GiB、按情况等待、再用 fallocate(PUNCH_HOLE) 释放。前后读
/sys/block/<dev>/stat 的写扇区，量出到底写了多少。

三个用例：
  immediate  写满后立刻 punch（不留驻）——检验 punch 本身是否免写
  parked_5s  写满后停留 5 秒再 punch——模拟一次换道（对路 turn 期间）
  parked_40s 写满后停留 40 秒再 punch——超过 dirty_expire_centisecs
"""
import ctypes
import mmap
import os
import sys
import time

DEV = os.environ.get("PROBE_DEV", "sdd")
DIR = os.environ.get("PROBE_DIR", "/home/cx/strata-data/conv-cache")
GIB = float(os.environ.get("PROBE_GIB", "8"))
FALLOC_FL_KEEP_SIZE = 0x01
FALLOC_FL_PUNCH_HOLE = 0x02
libc = ctypes.CDLL("libc.so.6", use_errno=True)
libc.fallocate.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.c_longlong, ctypes.c_longlong]
libc.fallocate.restype = ctypes.c_int


def dev_write_sectors():
    with open(f"/sys/block/{DEV}/stat") as fh:
        return int(fh.read().split()[7])


def mib(sectors):
    return sectors * 512 / 1048576


def punch(fd, off, length):
    rc = libc.fallocate(fd, FALLOC_FL_PUNCH_HOLE | FALLOC_FL_KEEP_SIZE, off, length)
    if rc != 0:
        raise OSError(ctypes.get_errno(), "fallocate PUNCH_HOLE")


def case(name, park_seconds):
    size = int(GIB * 1024**3)
    path = os.path.join(DIR, f"probe-{name}-{os.getpid()}")
    fd = os.open(path, os.O_RDWR | os.O_CREAT | os.O_TRUNC, 0o600)
    os.unlink(path)                     # unlinked, like the arena
    try:
        os.ftruncate(fd, size)
        before = dev_write_sectors()
        mm = mmap.mmap(fd, size, prot=mmap.PROT_READ | mmap.PROT_WRITE)
        chunk = b"\xa5" * (1 << 20)
        for off in range(0, size, len(chunk)):
            mm[off:off + len(chunk)] = chunk
        mm.flush()                      # push to page cache (does not write back)
        if park_seconds:
            time.sleep(park_seconds)
        punch(fd, 0, size)
        mm.close()
        time.sleep(1.0)
        after = dev_write_sectors()
        print(f"  {name:<12} 写入 {GIB:.1f} GiB 后停留 {park_seconds:>2}s -> 设备新增写入 "
              f"{mib(after - before):8.1f} MiB", flush=True)
    finally:
        os.close(fd)


if __name__ == "__main__":
    os.makedirs(DIR, exist_ok=True)
    print(f"设备 /dev/{DEV}  PROBE_GIB={GIB}")
    for name, secs in (("immediate", 0), ("parked_5s", 5), ("parked_40s", 40)):
        case(name, secs)
