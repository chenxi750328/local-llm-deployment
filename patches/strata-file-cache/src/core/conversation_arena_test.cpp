// The conversation arena and the ConversationBuffer carve backend.
//
// Proves the two things the file-backed conversation cache rests on: that a
// segment taken from the arena keeps every ConversationBuffer invariant the
// heap path has, and that the arena hands the same carve back (never growing
// outside its bound, never quietly falling back to the heap).
#include "strata/core/conversation_arena.hpp"
#include "strata/core/conversation_cache.hpp"

#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

#include <stdlib.h>
#include <sys/stat.h>

using namespace strata::core;

namespace {

int checks = 0;

void check(bool value, const char* description) {
    ++checks;
    if (!value) { std::fprintf(stderr, "FAIL: %s\n", description); std::exit(1); }
}

// The buffer contract conversation_cache_test pins down, run against whichever
// backing the process arena currently installs.
void buffer_contract(const char* backing) {
    ConversationBuffer bytes;
    const size_t first = ConversationBuffer::segment_bytes + 17;
    const size_t peak = bytes.allocation_peak(first);
    bytes.resize(first, 7);
    check(bytes.bytes() <= peak, "segmented payload and directory fit admitted bytes");
    uint8_t* original = nullptr;
    bytes.visit(0, 1, [&](uint8_t* p, size_t, size_t) { original = p; return true; });
    bytes.resize(first + 99, 9);
    bytes.visit(0, 1, [&](uint8_t* p, size_t, size_t) {
        check(p == original, "appending preserves existing payload addresses");
        return true;
    });
    std::vector<uint8_t> tail(116);
    check(bytes.read(tail.data(), ConversationBuffer::segment_bytes, tail.size()),
          "read spans segment boundaries");
    check(std::all_of(tail.begin(), tail.begin() + 17, [](auto v) { return v == 7; }) &&
          std::all_of(tail.begin() + 17, tail.end(), [](auto v) { return v == 9; }),
          "growth preserves prefix and initializes only suffix");

    auto copy = bytes;
    check(copy == bytes, "a deep copy compares equal");
    bytes.resize(ConversationBuffer::segment_bytes + 10);
    bytes.resize(first, 7);
    bytes.resize(first + 99, 9);
    check(bytes == copy, "equality ignores differing segmentation after rewind and regrowth");

    // A copy must own its own storage: writing through one cannot be visible in
    // the other. On the heap this is free; over a carve it is the whole reason
    // the copy is not a shared mapping.
    bytes.visit(0, 1, [&](uint8_t* p, size_t, size_t) { *p = 42; return true; });
    uint8_t seen = 0;
    copy.visit(0, 1, [&](const uint8_t* p, size_t, size_t) { seen = *p; return true; });
    check(seen == 7, "a copy does not alias the storage it was copied from");

    // Rewind then regrow, thousands of small turns: segment count stays bounded.
    ConversationBuffer turns;
    for (size_t n = 1; n <= 2048; ++n) {
        const size_t p = turns.allocation_peak(n * 17);
        turns.resize(n * 17, 7);
        check(turns.bytes() <= p, "small append stays within the predicted allocation peak");
    }
    size_t segments = 0;
    turns.visit(0, turns.size(), [&](const uint8_t*, size_t, size_t) { ++segments; return true; });
    check(segments <= 4, "thousands of small turns do not create thousands of restore transfers");
    std::fprintf(stderr, "  [%s] buffer contract OK (checks so far: %d)\n", backing, checks);
}

void arena_policy() {
    ConversationArena arena;
    std::string err;
    check(arena.open_memory(32u << 20, err), "open the arena");
    check(arena.enabled() && arena.capacity() == 32u << 20, "capacity is the admitted size");
    check(arena.used() == 0, "a fresh arena holds nothing");

    void* a = arena.allocate(1u << 20);
    void* b = arena.allocate(1u << 20);
    check(a != nullptr && b != nullptr && a != b, "distinct carves");
    check(arena.used() == (2u << 20), "used tracks the rounded carves");
    check((char*) b - (char*) a == (1u << 20), "carves are bump-allocated upward");
    check(arena.peak() == (2u << 20), "the peak records the high-water mark");

    // Release then re-allocate: the carve comes back rather than growing the
    // arena, which is what bounds a long session's footprint.
    arena.release(a, 1u << 20);
    check(arena.used() == (1u << 20), "release returns the carve");
    void* c = arena.allocate(1u << 20);
    check(c == a, "the released carve is reused, not appended");

    // Coalescing: two adjacent releases must satisfy one larger request.
    arena.release(b, 1u << 20);
    arena.release(c, 1u << 20);
    check(arena.used() == 0, "everything returned");
    void* big = arena.allocate(2u << 20);
    check(big != nullptr, "adjacent released carves coalesce into one larger carve");
    arena.release(big, 2u << 20);

    // The bound is hard: a request over capacity is refused, never spilled.
    check(arena.allocate(32u << 20) == nullptr, "a carve equal to capacity after other carves is refused");
    check(arena.allocate(64u << 20) == nullptr, "a carve past the bound is refused");
}

// Exhaustion needs its own arena: the policy arena above always has a released
// carve lying around, and first-fit would hand that back instead of failing.
void arena_exhaustion() {
    ConversationArena arena;
    std::string err;
    check(arena.open_memory(8u << 20, err), "open a small arena");
    void* p = arena.allocate(8u << 20);
    check(p != nullptr, "the arena can be filled to its bound");
    check(arena.allocate(4096) == nullptr, "an exhausted arena refuses rather than overruns");
    check(arena.allocate(8u << 20) == nullptr, "an oversized carve is refused");
    arena.release(p, 8u << 20);
    check(arena.used() == 0, "used returns to zero");
    check(arena.allocate(8u << 20) == p, "the whole arena comes back as one carve");
}

// The file path, end to end: carve, write through the buffer, read it back,
// return it. The backing file is unlinked, so this also proves nothing depends
// on a path still existing.
void file_backing(const std::string& dir) {
    ConversationArena arena;
    std::string err;
    check(arena.open_file(dir, 64u << 20, err), "open a file-backed arena");
    check(arena.enabled(), "a file-backed arena is enabled");

    // Two arenas must not share the file's pages: the second open is a separate
    // unlinked file, not a re-open of the first.
    ConversationArena second;
    check(second.open_file(dir, 16u << 20, err), "a second file-backed arena opens alongside");
    void* p1 = arena.allocate(1u << 20);
    void* p2 = second.allocate(1u << 20);
    check(p1 != nullptr && p2 != nullptr && p1 != p2, "separate arenas hand out separate carves");
    second.release(p2, 1u << 20);
    arena.release(p1, 1u << 20);

    check(second.open_file("/nonexistent-strata-dir-xyz", 4096, err) == false,
          "an unusable directory is refused, not silently substituted");
    check(!err.empty(), "the refusal carries an error");
    check(second.open_file(dir, (size_t) 1 << 60, err) == false,
          "an arena larger than the free space is refused");
    check(err.find("free") != std::string::npos, "the refusal names the free-space shortfall");
    check(second.enabled(), "a refused open leaves the previous mapping intact");

    conversation_arena_set_default(&arena);
    buffer_contract("file");
    check(arena.peak() >= ConversationBuffer::segment_bytes,
          "the buffer carved from the file-backed arena");
    conversation_arena_set_default(nullptr);
    arena.close();
    check(!arena.enabled(), "close releases the mapping");
}

// A full arena must not become a failed capture. The overflow segment gets an
// ordinary heap carve, so an image that does not fit the arena still parks - the
// same behaviour as an installation that never passed --conversation-cache-file.
void arena_overflow_falls_back() {
    const size_t segment = ConversationBuffer::segment_bytes;
    ConversationArena arena;
    std::string err;
    check(free_disk_bytes("/") .has_value(), "the disk probe reads a real filesystem");
    check(!free_disk_bytes("/nonexistent-strata-dir-xyz").has_value(),
          "an unreadable path reports unknown, not zero");
    check(arena.open_memory(segment + (4u << 20), err), "open an arena smaller than the buffer");
    conversation_arena_set_default(&arena);
    {
        ConversationBuffer bytes;
        bytes.resize(2 * segment, 5);
        check(bytes.size() == 2 * segment, "a buffer larger than the arena still allocates");
        std::vector<uint8_t> all(2 * segment);
        check(bytes.read(all.data(), 0, all.size()), "the overflow buffer is readable");
        check(std::all_of(all.begin(), all.end(), [](auto v) { return v == 5; }),
              "a segment that did not fit the arena still holds its data");
        check(arena.used() == segment, "the segment that fit was carved from the arena");
        check(arena.peak() == segment, "the overflow did not quietly overrun the carve");
    }
    check(arena.used() == 0, "the overflow returns the arena carve");
    conversation_arena_set_default(nullptr);
}

} // namespace

int main() {
    // The heap path stays the default: without an installed arena the buffer
    // must behave exactly as it always has.
    check(conversation_arena_default() == nullptr, "no arena is installed by default");
    buffer_contract("heap");
    arena_policy();
    arena_exhaustion();
    arena_overflow_falls_back();

    // The same contract over carved anonymous memory.
    {
        ConversationArena arena;
        std::string err;
        check(arena.open_memory(256u << 20, err), "open a memory arena for the buffer");
        conversation_arena_set_default(&arena);
        buffer_contract("arena");
        // The contract's buffers are local and already destroyed, so used() is
        // legitimately back to zero; the high-water mark is what proves the
        // storage really came from the arena rather than the heap.
        check(arena.peak() >= ConversationBuffer::segment_bytes,
              "the buffer really carved from the arena");
        check(arena.peak() > arena.used(), "the peak records storage already returned");
        // Dropping a buffer must return its carve: a leak would shrink the arena
        // for the rest of the process's life.
        {
            ConversationBuffer scratch;
            scratch.resize(4u << 20, 3);
        }
        const size_t after = arena.used();
        {
            ConversationBuffer scratch;
            scratch.resize(4u << 20, 3);
        }
        check(arena.used() == after, "a destroyed buffer returns its carve exactly");
        conversation_arena_set_default(nullptr);
    }

    // And over a file on the same fast storage the server will use.
    const char* base = std::getenv("STRATA_ARENA_TEST_DIR");
    std::string dir;
    if (base && *base) {
        dir = base;
    } else {
        char tmpl[] = "/tmp/strata-arena-test-XXXXXX";
        if (char* made = ::mkdtemp(tmpl)) dir = made;
    }
    if (dir.empty()) {
        std::fprintf(stderr, "SKIP: no temporary directory\n");
        return 77;
    }
    file_backing(dir);
    std::fprintf(stderr, "  file backing OK in %s\n", dir.c_str());

    std::printf("conversation_arena_test: %d checks passed\n", checks);
    return 0;
}
