#pragma once

#include <cstddef>
#include <cstdint>
#include <mutex>
#include <optional>
#include <string>
#include <vector>

namespace strata::core {

// Free bytes on the filesystem holding `directory`, or unknown when it cannot be
// inspected. Unknown is deliberately distinct from zero: a path that cannot be
// stat'ed must never read as "full" and silently disable parking.
std::optional<uint64_t> free_disk_bytes(const std::string& directory);

// A bounded carve on a fast SSD for parked conversation snapshots.
//
// Parked images are dead weight between switches, and while they sit in ordinary
// heap memory they cannot be evicted: that is what forces the resident expert
// arena to give up RAM (STRATA_RESIDENT_HEADROOM_GIB) before a 256K conversation
// can be parked at all. Backed by a file mapping instead, a parked image is page
// cache: the kernel can write it back and then drop the (now clean) pages, which
// is what returns the RAM to the experts. A release punches the range out, so
// the part that is still dirty - the part superseded inside the flusher's window
// - never reaches the drive.
//
// Cost, measured: parking spends drive writes. Under full expert residency the
// RAM cannot hold the images dirty, so a 2-lane cycle over a 254K-token pair
// wrote 7.4-8.3 GiB. That is the price of the RAM, not a bug: without the file
// arena the same switch recomputes the whole 255K prefix instead.
//
// The backing file is created and immediately unlinked: a crash or a restart
// reclaims the space with no cleanup step and no persisted state to validate.
class ConversationArena {
public:
    // Every carve is a multiple of this; it bounds the internal fragmentation.
    static constexpr size_t granularity = 4096;

    ConversationArena() = default;
    ~ConversationArena();
    ConversationArena(const ConversationArena&) = delete;
    ConversationArena& operator=(const ConversationArena&) = delete;

    // Backs the arena with an unlinked file in `directory`. The file is sparse,
    // so it costs nothing up front, but `capacity` must fit in the free space
    // that is there: a mapping whose pages cannot be written back would fault
    // once the snapshot is read again, which is far worse than refusing to park.
    bool open_file(const std::string& directory, size_t capacity, std::string& error);
    // Anonymous memory with the same carving policy and no drive behind it.
    bool open_memory(size_t capacity, std::string& error);
    void close();

    bool enabled() const { return base_ != nullptr; }
    size_t capacity() const { return capacity_; }
    size_t used() const { return used_; }
    // High-water mark since the last open: `used()` is zero between requests,
    // so this is what tells an operator the arena is actually being used.
    size_t peak() const {
        std::lock_guard<std::mutex> lock(mu_);
        return peak_;
    }

    // At least `bytes`, or nullptr when the arena is exhausted. The result never
    // moves: nothing relocates a carve, which is what lets a snapshot be updated
    // in place (only its changed pages get dirty, and only those are written).
    void* allocate(size_t bytes);
    // Returns a carve. Its contents are dead, so a file arena punches the range
    // out: whatever has not been written back yet is dropped instead of being
    // written. Measured on a 35 GiB box with the experts all resident, most of a
    // parked 5 GiB image has already been written by the time it is superseded -
    // the kernel cannot hold the images as dirty pages when the pinned experts
    // have taken the RAM, so a high dirty threshold does not avoid the writes
    // (raising it to 16/24 GiB moved 8.26 GiB to 7.44 GiB per park cycle).
    // The writes are what buys the RAM back; the punch only avoids writing the
    // pages that were superseded inside the flusher's window.
    void release(void* p, size_t bytes);

private:
    struct Block {
        size_t offset = 0, size = 0;
    };

    void discard(size_t offset, size_t size);

    int fd_ = -1;
    uint8_t* base_ = nullptr;
    size_t capacity_ = 0;   // bytes the arena owns
    size_t bump_ = 0;       // first never-used offset
    size_t used_ = 0;       // live carves, for reporting
    size_t peak_ = 0;       // high-water mark of used_, for reporting
    std::vector<Block> free_;   // sorted by offset, coalesced
    mutable std::mutex mu_;
};

// The process-wide arena ConversationBuffer carves from. Null (the default)
// keeps the ordinary heap path, so an installation that does not pass
// --conversation-cache-file behaves exactly as before.
ConversationArena* conversation_arena_default();
void conversation_arena_set_default(ConversationArena* arena);
// A process-lifetime arena, for a server that installs one at startup.
ConversationArena& conversation_arena_instance();

} // namespace strata::core
