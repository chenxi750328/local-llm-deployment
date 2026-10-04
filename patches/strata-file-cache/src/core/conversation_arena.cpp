#include "strata/core/conversation_arena.hpp"

#include <cerrno>
#include <cstring>

#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <unistd.h>

#ifndef MAP_NORESERVE
#define MAP_NORESERVE 0
#endif

namespace strata::core {
namespace {

size_t round_up(size_t n) {
    const size_t g = ConversationArena::granularity;
    if (n == 0 || n > SIZE_MAX - (g - 1)) return 0;
    return (n + (g - 1)) / g * g;
}

std::string errno_text(const char* what) {
    return std::string(what) + ": " + std::strerror(errno);
}

} // namespace

std::optional<uint64_t> free_disk_bytes(const std::string& directory) {
    struct statvfs info {};
    if (::statvfs(directory.c_str(), &info) != 0) return std::nullopt;
    // f_bavail is what an unprivileged process may actually use; the sparse
    // arena's unwritten pages are not counted anywhere, which is correct - only
    // the pages a snapshot really touches consume the drive.
    const uint64_t unit = info.f_frsize != 0 ? (uint64_t) info.f_frsize : (uint64_t) info.f_bsize;
    if (unit == 0) return std::nullopt;
    return (uint64_t) info.f_bavail * unit;
}

ConversationArena::~ConversationArena() { close(); }

void ConversationArena::close() {
    std::lock_guard<std::mutex> lock(mu_);
    if (base_) {
        // Drop the whole reservation. For a file arena this also drops any
        // pending writeback, so shutting down never flushes parked images.
        ::munmap(base_, capacity_);
        base_ = nullptr;
    }
    if (fd_ >= 0) {
        ::close(fd_);
        fd_ = -1;
    }
    capacity_ = bump_ = used_ = peak_ = 0;
    free_.clear();
}

bool ConversationArena::open_file(const std::string& directory, size_t capacity, std::string& error) {
    if (capacity == 0) {
        error = "conversation arena: zero capacity";
        return false;
    }
    // Fail closed here rather than at the first write: a mapping that cannot be
    // written back faults much later, in the middle of a capture, and by then the
    // process has already committed to parking on it.
    constexpr uint64_t margin = 256ull << 20;
    if (const auto free_bytes = free_disk_bytes(directory)) {
        if ((uint64_t) capacity + margin > *free_bytes) {
            error = "conversation arena: needs " + std::to_string(capacity >> 20) + " MiB but only " +
                    std::to_string(*free_bytes >> 20) + " MiB is free in " + directory;
            return false;
        }
    } else {
        error = "conversation arena: cannot inspect free space in " + directory;
        return false;
    }
    std::string tmpl = directory;
    if (!tmpl.empty() && tmpl.back() != '/') tmpl.push_back('/');
    tmpl += "strata-conv-XXXXXX";
    std::vector<char> path(tmpl.begin(), tmpl.end());
    path.push_back('\0');
    const int fd = ::mkstemp(path.data());
    if (fd < 0) {
        error = errno_text("conversation arena: mkstemp");
        return false;
    }
    // Anonymous from here on: the kernel reclaims the space whether we exit
    // cleanly or die, and nothing on the drive can go stale between restarts.
    ::unlink(path.data());
    if (::ftruncate(fd, (off_t) capacity) != 0) {
        error = errno_text("conversation arena: ftruncate");
        ::close(fd);
        return false;
    }
    void* mapped = ::mmap(nullptr, capacity, PROT_READ | PROT_WRITE,
                          MAP_SHARED | MAP_NORESERVE, fd, 0);
    if (mapped == MAP_FAILED) {
        error = errno_text("conversation arena: mmap");
        ::close(fd);
        return false;
    }
    std::lock_guard<std::mutex> lock(mu_);
    // Not `close()`: that would take mu_ again. An arena is opened once, but
    // re-opening must not leak the previous reservation.
    if (base_) ::munmap(base_, capacity_);
    if (fd_ >= 0) ::close(fd_);
    fd_ = fd;
    base_ = static_cast<uint8_t*>(mapped);
    capacity_ = capacity;
    bump_ = used_ = peak_ = 0;
    free_.clear();
    return true;
}

bool ConversationArena::open_memory(size_t capacity, std::string& error) {
    if (capacity == 0) {
        error = "conversation arena: zero capacity";
        return false;
    }
    void* mapped = ::mmap(nullptr, capacity, PROT_READ | PROT_WRITE,
                          MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE, -1, 0);
    if (mapped == MAP_FAILED) {
        error = errno_text("conversation arena: anonymous mmap");
        return false;
    }
    std::lock_guard<std::mutex> lock(mu_);
    if (base_) ::munmap(base_, capacity_);
    if (fd_ >= 0) {
        ::close(fd_);
        fd_ = -1;
    }
    base_ = static_cast<uint8_t*>(mapped);
    capacity_ = capacity;
    bump_ = used_ = peak_ = 0;
    free_.clear();
    return true;
}

void ConversationArena::discard(size_t offset, size_t size) {
    if (size == 0) return;
#ifdef __linux__
    if (fd_ >= 0) {
        // Punch the range out: its pages and their pending writeback disappear,
        // so a snapshot superseded before it was ever read back costs no write.
        if (::fallocate(fd_, FALLOC_FL_PUNCH_HOLE | FALLOC_FL_KEEP_SIZE,
                        (off_t) offset, (off_t) size) == 0) return;
    }
#endif
    // Anonymous, or a punch the filesystem refused: dropping the mapping keeps
    // the pages from lingering, but a dirty file page is already lost to the
    // writeback queue at that point.
    ::madvise(base_ + offset, size, MADV_DONTNEED);
}

void* ConversationArena::allocate(size_t bytes) {
    const size_t want = round_up(bytes);
    if (want == 0) return nullptr;
    std::lock_guard<std::mutex> lock(mu_);
    if (!base_ || want > capacity_) return nullptr;
    // First fit over released carves, then a fresh one. Reusing a released
    // carve is what keeps a long session's footprint bounded.
    for (size_t i = 0; i < free_.size(); ++i) {
        if (free_[i].size < want) continue;
        const size_t offset = free_[i].offset;
        if (free_[i].size == want) {
            free_.erase(free_.begin() + (std::ptrdiff_t) i);
        } else {
            free_[i].offset += want;
            free_[i].size -= want;
        }
        used_ += want;
        if (used_ > peak_) peak_ = used_;
        return base_ + offset;
    }
    if (want > capacity_ - bump_) return nullptr;
    void* p = base_ + bump_;
    bump_ += want;
    used_ += want;
    if (used_ > peak_) peak_ = used_;
    return p;
}

void ConversationArena::release(void* p, size_t bytes) {
    const size_t want = round_up(bytes);
    if (!p || want == 0) return;
    std::lock_guard<std::mutex> lock(mu_);
    if (!base_ || want > capacity_) return;
    const auto* q = static_cast<const uint8_t*>(p);
    if (q < base_ || q >= base_ + capacity_) return;
    const size_t offset = (size_t) (q - base_);
    if (offset + want > capacity_) return;
    discard(offset, want);
    used_ = used_ >= want ? used_ - want : 0;
    // Insert sorted and coalesce, so the block list stays small.
    size_t i = 0;
    while (i < free_.size() && free_[i].offset < offset) ++i;
    Block merged{offset, want};
    if (i > 0 && free_[i - 1].offset + free_[i - 1].size == merged.offset) {
        free_[i - 1].size += merged.size;
        merged = free_[i - 1];
        free_.erase(free_.begin() + (std::ptrdiff_t) (i - 1));
        --i;
    }
    if (i < free_.size() && merged.offset + merged.size == free_[i].offset) {
        merged.size += free_[i].size;
        free_.erase(free_.begin() + (std::ptrdiff_t) i);
    }
    free_.insert(free_.begin() + (std::ptrdiff_t) i, merged);
}

namespace {

ConversationArena* g_default = nullptr;

} // namespace

ConversationArena* conversation_arena_default() { return g_default; }
void conversation_arena_set_default(ConversationArena* arena) { g_default = arena; }

ConversationArena& conversation_arena_instance() {
    static ConversationArena arena;
    return arena;
}

} // namespace strata::core
