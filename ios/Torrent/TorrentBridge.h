// The only place where Objective-C meets the C++ engine. Swift talks to RSTorrentEngine; it forwards to rs::TorrentCore.
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface RSTorrentItem : NSObject
@property (nonatomic, copy) NSString *torrentID;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *state;
@property (nonatomic, copy) NSString *errorText;   // empty when all is well
@property (nonatomic) double progress;             // 0...1
@property (nonatomic) int64_t total;               // bytes
@property (nonatomic) int64_t done;                // bytes
@property (nonatomic) int downRate;                // bytes per second
@property (nonatomic) int upRate;
@property (nonatomic) int peers;
@property (nonatomic) int seeds;
@property (nonatomic) BOOL paused;
@property (nonatomic) BOOL finished;
@property (nonatomic) BOOL hasMetadata;
@end

@interface RSTorrentEngine : NSObject
@property (class, nonatomic, readonly) RSTorrentEngine *shared;
@property (nonatomic, readonly) BOOL isRunning;

/// Starts the engine (safe to call more than once). Torrents saved by an earlier launch continue where they stopped.
- (void)startWithSavePath:(NSString *)savePath statePath:(NSString *)statePath;

/// Both return the torrent id, or nil with an error whose localizedDescription is fit to show.
- (nullable NSString *)addTorrentFileAtPath:(NSString *)path error:(NSError **)error;
- (nullable NSString *)addMagnet:(NSString *)uri error:(NSError **)error;

- (NSArray<RSTorrentItem *> *)items;
- (void)pauseTorrent:(NSString *)torrentID;
- (void)resumeTorrent:(NSString *)torrentID;
- (void)removeTorrent:(NSString *)torrentID deleteFiles:(BOOL)deleteFiles;

/// Writes resume data for every torrent. Call when the app goes to the background.
- (void)saveState;
@end

NS_ASSUME_NONNULL_END
