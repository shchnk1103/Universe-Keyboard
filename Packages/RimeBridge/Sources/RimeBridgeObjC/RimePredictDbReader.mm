#import "RimePredictDbReader.h"

#include <algorithm>
#include <os/lock.h>
#include <sys/stat.h>

// The vendored `librime.xcframework` ships its own Boost-flavoured
// `rime/common.h`; the private set below is the modified shim from the
// research report. Including the shim by relative path first defines the
// `RIME_COMMON_H_` guard, so the framework copy is skipped afterwards — the
// same trick the octagram shim uses.
#ifdef RIME_HAS_PREDICT
#include "private_include/rime/common.h"
#include "private_include/predict_db.h"
#endif

// @unchecked Sendable, by contract rather than by accident:
// the only mutable state is the lock-protected snapshot pointer. A lookup
// copies the shared_ptr under the lock and then reads an immutable mmap, so a
// concurrent reload or close can never produce a torn read. The pointer swap
// is the single synchronization point; no lock is held during Lookup().
@interface RimePredictDbReader () {
    os_unfair_lock _lock;
#ifdef RIME_HAS_PREDICT
    std::shared_ptr<rime::PredictDb> _db;
#endif
    NSString *_loadedFilePath;
}
@end

@implementation RimePredictDbReader

- (instancetype)init {
    self = [super init];
    if (self) {
        _lock = OS_UNFAIR_LOCK_INIT;
    }
    return self;
}

#pragma mark - Load and close

- (BOOL)loadFileAtPath:(NSString *)path {
#ifdef RIME_HAS_PREDICT
    if (path.length == 0) {
        return NO;
    }
    const char *cPath = path.fileSystemRepresentation;
    if (cPath == nullptr) {
        return NO;
    }
    struct stat info;
    if (stat(cPath, &info) != 0 || !S_ISREG(info.st_mode) || info.st_size <= 0) {
        return NO;
    }

    // The upstream writer stamps `Rime::Predict/...` in the metadata; anything
    // else is not a predict database and must never reach the reader.
    if (![self fileHasPredictFormatAtPath:path]) {
        return NO;
    }

    auto candidate = std::make_shared<rime::PredictDb>(rime::path(cPath));
    // Load outside the lock: mmap setup may touch the file system, while the
    // current snapshot must remain readable by other threads meanwhile.
    const BOOL opened = candidate->Load() ? YES : NO;
    if (!opened) {
        return NO;  // previous snapshot stays exactly as it was
    }

    os_unfair_lock_lock(&_lock);
    _db = std::move(candidate);
    _loadedFilePath = [path copy];
    os_unfair_lock_unlock(&_lock);
    return YES;
#else
    return NO;
#endif
}

/// Reads the format marker without ever mapping a whole file into memory.
- (BOOL)fileHasPredictFormatAtPath:(NSString *)path {
    static const char prefix[] = "Rime::Predict/";
    static const NSUInteger prefixLength = sizeof(prefix) - 1;
    NSFileHandle *handle = [NSFileHandle fileHandleForReadingAtPath:path];
    if (handle == nil) {
        return NO;
    }
    NSData *head = [handle readDataOfLength:prefixLength];
    [handle closeFile];
    if (head.length < prefixLength) {
        return NO;
    }
    return memcmp(head.bytes, prefix, prefixLength) == 0;
}

- (void)close {
    os_unfair_lock_lock(&_lock);
#ifdef RIME_HAS_PREDICT
    _db.reset();
#endif
    _loadedFilePath = nil;
    os_unfair_lock_unlock(&_lock);
}

#pragma mark - Read-only queries

- (BOOL)isLoaded {
    os_unfair_lock_lock(&_lock);
#ifdef RIME_HAS_PREDICT
    const BOOL loaded = (_db && _db->IsOpen()) ? YES : NO;
#else
    const BOOL loaded = NO;
#endif
    os_unfair_lock_unlock(&_lock);
    return loaded;
}

- (NSString *)loadedFilePath {
    os_unfair_lock_lock(&_lock);
    NSString *path = _loadedFilePath;
    os_unfair_lock_unlock(&_lock);
    return path;
}

- (NSArray<NSString *> *)lookupCandidatesForKey:(NSString *)key
                                          limit:(NSInteger)limit {
#ifdef RIME_HAS_PREDICT
    if (limit <= 0 || key.length == 0) {
        return @[];
    }

    os_unfair_lock_lock(&_lock);
    // Snapshot then unlock immediately: Lookup() below is a pure read.
    std::shared_ptr<rime::PredictDb> snapshot = _db;
    os_unfair_lock_unlock(&_lock);
    if (!snapshot || !snapshot->IsOpen()) {
        return @[];
    }

    const std::string query(key.UTF8String);
    if (query.empty()) {
        return @[];
    }
    rime::predict::Candidates *found = snapshot->Lookup(query);
    if (found == nullptr) {
        return @[];
    }

    // `rime::Array<table::Entry>` stores `size` as a plain field; iterate the
    // begin()/end() members, preserving database order and any duplicates.
    const auto total = static_cast<std::size_t>(found->size);
    const auto count = std::min<std::size_t>(total, static_cast<std::size_t>(limit));
    NSMutableArray<NSString *> *result = [NSMutableArray arrayWithCapacity:count];
    // `Candidates` is rime::Array<table::Entry>: iterate begin()/end(),
    // preserving database order and any duplicates the database stores.
    for (auto it = found->begin(); it != found->end() && result.count < count; ++it) {
        const std::string text = snapshot->GetEntryText(*it);
        if (text.empty()) {
            continue;
        }
        NSString *candidate = [NSString stringWithUTF8String:text.c_str()];
        if (candidate != nil) {
            [result addObject:candidate];
        }
    }
    return result;
#else
    return @[];
#endif
}

@end
