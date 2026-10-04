#!/usr/bin/env python3
"""Wire --conversation-cache-file into the Strata server.

Every edit is anchored on exact source text and asserts its anchor, so a tree
that has moved on fails loudly instead of getting a half-applied patch. Running
it twice is a no-op.
"""
import sys

PATH = sys.argv[1] if len(sys.argv) > 1 else "src/program/generate.cpp"
source = open(PATH, encoding="utf-8").read()
original = source


def swap(anchor, replacement, what, count=1):
    """Replace `anchor` (exactly, `count` times) and report what it did."""
    global source
    found = source.count(anchor)
    if found != count:
        sys.exit(f"anchor for {what}: expected {count} occurrence(s), found {found}")
    source = source.replace(anchor, replacement, count)
    print(f"  ok  {what}")


# --- 1. options: the arena directory -----------------------------------------
swap(
    """    int64_t conversation_cache_mib = 0; // opt-in host RAM for independent conversations
    int conversation_cache_slots = 4;
    int64_t conversation_cache_min_free_mib = 2560;
""",
    """    int64_t conversation_cache_mib = 0; // opt-in host RAM for independent conversations
    int conversation_cache_slots = 4;
    int64_t conversation_cache_min_free_mib = 2560;
    /// --serve: park conversations in one sparse file arena in this directory instead of host RAM. The images
    /// become page cache on fast NVMe, so parking one never evicts a resident expert (see ConversationArena).
    std::string conversation_cache_file;
""",
    "options field",
)

# --- 2. the include ----------------------------------------------------------
swap(
    """#include "strata/core/conversation_memory.hpp"
""",
    """#include "strata/core/conversation_memory.hpp"
#include "strata/core/conversation_arena.hpp"
""",
    "include",
)

# --- 3. --help ---------------------------------------------------------------
swap(
    """                 "  --conversation-cache-min-free-mib N  --serve: physical RAM floor when parking (default 2560)\\n"
""",
    """                 "  --conversation-cache-min-free-mib N  --serve: physical RAM floor when parking (default 2560)\\n"
                 "  --conversation-cache-file DIR  --serve: park conversations in one sparse file arena in DIR\\n"
                 "                       (fast NVMe) instead of host RAM, so expert weights stay resident; needs\\n"
                 "                       --conversation-cache-mib, and the floor then applies to free disk\\n"
""",
    "help text",
)

# --- 4. the flag -------------------------------------------------------------
swap(
    """        else if (a == "--conversation-cache-mib" || a == "--conversation-cache-slots" ||
""",
    """        else if (a == "--conversation-cache-file") o.conversation_cache_file = next("--conversation-cache-file");
        else if (a == "--conversation-cache-mib" || a == "--conversation-cache-slots" ||
""",
    "flag parsing",
)

# --- 5. the flag only means something when the cache is on -------------------
swap(
    """    if (o.conversation_cache_mib > 0 && o.conversation_cache_slots > 0 && o.prompt_cache > 0 && !o.layer_split.empty()) {
""",
    """    if (!o.conversation_cache_file.empty() && (!o.serve || o.conversation_cache_mib == 0))
        std::fprintf(stderr, "strata serve: warning: --conversation-cache-file has no effect without --serve and "
                     "--conversation-cache-mib > 0\\n");
    if (o.conversation_cache_mib > 0 && o.conversation_cache_slots > 0 && o.prompt_cache > 0 && !o.layer_split.empty()) {
""",
    "flag validation",
)

# --- 6. open the arena before the cache that carves from it ------------------
swap(
    """        strata::core::ConversationCache conversations(
            o.prompt_cache > 0 ? (size_t) o.conversation_cache_mib * 1024 * 1024 : 0,
            (size_t) o.conversation_cache_slots);
        // Save only on a switch/rewind, not on each continuing request. No graph
        // addresses change: all parked images live in ordinary host vectors.
""",
    """        // Where a parked image's bytes come from. Host RAM by default; with --conversation-cache-file they are
        // carved from one sparse file arena on fast NVMe instead, which is what lets parking a 256K conversation
        // leave the resident experts alone. The capacity is the parked budget plus the one image that is in
        // flight while it is captured or restored, so a capture never has to spill back into RAM.
        strata::core::ConversationArena conv_arena;
        if (!o.conversation_cache_file.empty() && o.prompt_cache > 0 && o.conversation_cache_mib > 0) {
            const size_t budget = (size_t) o.conversation_cache_mib * 1024 * 1024;
            const size_t capacity = budget + std::max<size_t>(1ull << 30, budget / 4);
            std::string arena_error;
            if (!conv_arena.open_file(o.conversation_cache_file, capacity, arena_error)) {
                std::fprintf(stderr, "strata serve: conversation cache: %s\\n"
                             "strata serve: conversation cache: parking stays on host RAM\\n",
                             arena_error.c_str());
            } else {
                strata::core::conversation_arena_set_default(&conv_arena);
                std::fprintf(stderr, "strata serve: conversation cache: file arena in %s, capacity=%zu MiB "
                             "(parked budget %lld MiB plus one in-flight image); snapshots park on disk\\n",
                             o.conversation_cache_file.c_str(), capacity >> 20,
                             (long long) o.conversation_cache_mib);
            }
        }
        strata::core::ConversationCache conversations(
            o.prompt_cache > 0 ? (size_t) o.conversation_cache_mib * 1024 * 1024 : 0,
            (size_t) o.conversation_cache_slots);
        // Save only on a switch/rewind, not on each continuing request. No graph
        // addresses change: a parked image owns its bytes outright - ordinary host
        // vectors, or carves of the file arena when --conversation-cache-file is in.
""",
    "arena open",
)

# --- 7. admission: whichever resource the images will land in ----------------
swap(
    """                const uint64_t floor = (uint64_t) o.conversation_cache_min_free_mib * 1024 * 1024;
                const size_t additional = estimate - reuse.bytes();
                if (!strata::core::conversation_memory_admit(strata::core::conversation_available_memory(),
                        additional, floor)) {
                    std::fprintf(stderr, "strata serve: conversation cache: skip parking (physical RAM admission; need %zu MiB plus %lld MiB floor, or telemetry unavailable)\\n",
                                 additional >> 20, (long long) o.conversation_cache_min_free_mib);
                    return true;
                }
""",
    """                const uint64_t floor = (uint64_t) o.conversation_cache_min_free_mib * 1024 * 1024;
                const size_t additional = estimate - reuse.bytes();
                // Where the bytes are about to land decides what has to have room. On the default path that is
                // free physical RAM; in the file arena it is free disk, and the RAM probe is skipped outright -
                // the entire point of the arena is that parking one conversation asks RAM for nothing at all.
                const auto room = conv_arena.enabled()
                    ? strata::core::free_disk_bytes(o.conversation_cache_file)
                    : strata::core::conversation_available_memory();
                if (!strata::core::conversation_memory_admit(room, additional, floor)) {
                    std::fprintf(stderr, "strata serve: conversation cache: skip parking (%s; need %zu MiB plus %lld MiB floor, or telemetry unavailable)\\n",
                                 conv_arena.enabled() ? "free disk below the arena floor" : "physical RAM admission",
                                 additional >> 20, (long long) o.conversation_cache_min_free_mib);
                    return true;
                }
""",
    "admission (pre-capture)",
)

swap(
    """                if (!strata::core::conversation_memory_admit(strata::core::conversation_available_memory(), 0, floor)) {
                    std::fprintf(stderr, "strata serve: conversation cache: skip parking (physical RAM floor after capture, or telemetry unavailable)\\n");
                    return true;
                }
""",
    """                if (!strata::core::conversation_memory_admit(
                        conv_arena.enabled() ? strata::core::free_disk_bytes(o.conversation_cache_file)
                                             : strata::core::conversation_available_memory(), 0, floor)) {
                    std::fprintf(stderr, "strata serve: conversation cache: skip parking (%s after capture, or telemetry unavailable)\\n",
                                 conv_arena.enabled() ? "free disk floor" : "physical RAM floor");
                    return true;
                }
""",
    "admission (post-capture)",
)

# --- 8. the startup banner ---------------------------------------------------
swap(
    """                        "conversation_cache_min_free_mib=%lld engine=" STRATA_VERSION "\\n",
""",
    """                        "conversation_cache_min_free_mib=%lld conversation_cache_file=%s engine=" STRATA_VERSION "\\n",
""",
    "banner format",
)
swap(
    """                        o.spec_min_p, (long long) o.conversation_cache_mib, o.conversation_cache_slots,
                        (long long) o.conversation_cache_min_free_mib);
""",
    """                        o.spec_min_p, (long long) o.conversation_cache_mib, o.conversation_cache_slots,
                        (long long) o.conversation_cache_min_free_mib,
                        o.conversation_cache_file.empty() ? "(host RAM)" : o.conversation_cache_file.c_str());
""",
    "banner argument",
)

if source != original:
    open(PATH, "w", encoding="utf-8").write(source)
    print(f"wrote {PATH}")
else:
    print("nothing to do (already applied)")
