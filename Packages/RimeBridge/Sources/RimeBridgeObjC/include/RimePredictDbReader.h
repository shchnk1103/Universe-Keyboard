#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// PREDICT-PHASE2-001: the reader is safe to share across threads. Swift sees
/// it as `Sendable` via NS_SWIFT_SENDABLE; the implementation guards its only
/// mutable state (the snapshot pointer) with `os_unfair_lock` and reads the
/// immutable mmap outside the lock.
NS_SWIFT_SENDABLE

/// Read-only accessor for a librime-predict `predict.db` file.
///
/// PREDICT Phase 1b: the reader never mutates the database and never feeds the
/// session; `predict` is intentionally absent from the deployment module list
/// (PB-013 contracts stay untouched).
///
/// Swift surface (exact selectors, no second set):
///   `loadFile(atPath:)`, `lookupCandidates(forKey:limit:)`, `close()`
@interface RimePredictDbReader : NSObject

/// A snapshot exists and the underlying mmap is still open.
@property (nonatomic, readonly, getter=isLoaded) BOOL loaded;

/// Path of the currently loaded snapshot; `nil` after `close`.
@property (nonatomic, copy, readonly, nullable) NSString *loadedFilePath;

/// Loads a `predict.db` file. A failed load keeps the previous snapshot
/// untouched, so a bad reload can never close the reader that is in use.
- (BOOL)loadFileAtPath:(NSString *)path NS_SWIFT_NAME(loadFile(atPath:));

/// Exact-key lookup. Returns the stored candidate texts in database order
/// (duplicates preserved). Returns an empty array when the reader is not
/// loaded, when the key is empty, or when `limit` is not positive.
- (NSArray<NSString *> *)lookupCandidatesForKey:(NSString *)key
                                          limit:(NSInteger)limit
    NS_SWIFT_NAME(lookupCandidates(forKey:limit:));

/// Releases the current snapshot. Idempotent; the reader can load again.
- (void)close NS_SWIFT_NAME(close());

@end

NS_ASSUME_NONNULL_END
