"""Three KV lanes in RAM. Switching restores a saved llama state and prefills only the new suffix."""

from __future__ import annotations

import ctypes
from dataclasses import dataclass, field


class LaneError(Exception):
    pass


@dataclass
class Lane:
    state: bytes | None = None
    tokens: list[int] = field(default_factory=list)

    @property
    def n_tokens(self) -> int:
        return len(self.tokens)


@dataclass(frozen=True)
class SwitchPlan:
    """What the engine must do. A restore never recomputes the saved prefix."""

    lane: int
    action: str  # "prefill" | "restore" | "extend"
    state: bytes | None
    new_tokens: list[int]
    reused: int

    @property
    def recomputes_prefix(self) -> bool:
        return self.action == "prefill" and self.reused == 0 and self.state is None


class LaneSwitcher:
    """Keep up to `n` conversation KV images in host RAM.

    The GPU holds one active context. `plan` decides the bytes to copy back and
    the tokens that still have to be prefilled. Identical prefixes are not
    prefilled again.
    """

    def __init__(self, n: int = 3):
        if n < 1:
            raise LaneError("need at least one lane")
        self.lanes = [Lane() for _ in range(n)]
        self.active: int | None = None

    def plan(self, lane_id: int, prompt: list[int]) -> SwitchPlan:
        self._check(lane_id)
        lane = self.lanes[lane_id]
        reused = common_prefix(lane.tokens, prompt)
        # Stored KV matches the whole saved token list. Use it only when that
        # list is a prefix of the new prompt. A shorter match still holds
        # tokens the prompt no longer wants, so the context is prefilled again.
        if lane.state is not None and reused == lane.n_tokens:
            suffix = list(prompt[reused:])
            if lane_id == self.active:
                return SwitchPlan(lane_id, "extend", None, suffix, reused)
            return SwitchPlan(lane_id, "restore", lane.state, suffix, reused)
        return SwitchPlan(lane_id, "prefill", None, list(prompt), 0)

    def commit(self, lane_id: int, prompt: list[int], state: bytes) -> None:
        """Record the KV image after the engine has prefilled `prompt`."""
        self._check(lane_id)
        if not state:
            raise LaneError("empty state")
        self.lanes[lane_id].tokens = list(prompt)
        self.lanes[lane_id].state = bytes(state)
        self.active = lane_id

    def park_active(self, state: bytes) -> None:
        """Write the GPU context back into the active lane before leaving it."""
        if self.active is None:
            raise LaneError("no active lane")
        if not state:
            raise LaneError("empty state")
        self.lanes[self.active].state = bytes(state)

    def bytes_resident(self) -> int:
        return sum(len(lane.state) for lane in self.lanes if lane.state is not None)

    def _check(self, lane_id: int) -> None:
        if not 0 <= lane_id < len(self.lanes):
            raise LaneError(f"lane {lane_id} outside 0..{len(self.lanes) - 1}")


def common_prefix(saved: list[int], prompt: list[int]) -> int:
    n = min(len(saved), len(prompt))
    i = 0
    while i < n and saved[i] == prompt[i]:
        i += 1
    return i


class LlamaStateIO:
    """Host copies of one llama.cpp context. set_data installs KV; it does not prefill."""

    def __init__(self, libpath: str = "/usr/local/lib/ollama/libllama.so"):
        self.lib = ctypes.CDLL(libpath)
        self.lib.llama_state_get_size.argtypes = [ctypes.c_void_p]
        self.lib.llama_state_get_size.restype = ctypes.c_size_t
        self.lib.llama_state_get_data.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_size_t]
        self.lib.llama_state_get_data.restype = ctypes.c_size_t
        self.lib.llama_state_set_data.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_size_t]
        self.lib.llama_state_set_data.restype = ctypes.c_size_t

    def capture(self, ctx: int) -> bytes:
        size = self.lib.llama_state_get_size(ctx)
        if size == 0:
            raise LaneError("context has no state")
        buf = ctypes.create_string_buffer(size)
        got = self.lib.llama_state_get_data(ctx, buf, size)
        if got == 0:
            raise LaneError("llama_state_get_data failed")
        return buf.raw[:got]

    def install(self, ctx: int, state: bytes) -> int:
        buf = ctypes.create_string_buffer(state)
        got = self.lib.llama_state_set_data(ctx, buf, len(state))
        if got == 0:
            raise LaneError("llama_state_set_data failed")
        return got


def symbols_present(libpath: str = "/usr/local/lib/ollama/libllama.so") -> list[str]:
    lib = ctypes.CDLL(libpath)
    names = ["llama_state_get_size", "llama_state_get_data", "llama_state_set_data"]
    missing = [name for name in names if not hasattr(lib, name)]
    if missing:
        raise LaneError("missing " + ", ".join(missing))
    return names
