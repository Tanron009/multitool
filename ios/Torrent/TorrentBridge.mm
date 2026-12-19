#import "TorrentBridge.h"
#include "TorrentCore.hpp"

#include <memory>
#include <string>
#include <sys/resource.h>

@implementation RSTorrentItem
@end

static NSString *const RSTorrentErrorDomain = @"RSTorrent";

static NSString *ns(const std::string &s) {
    return [NSString stringWithUTF8String:s.c_str()] ?: @"";
}

@implementation RSTorrentEngine {
    std::unique_ptr<rs::TorrentCore> _core;
    dispatch_queue_t _queue;
    dispatch_source_t _timer;
}

+ (RSTorrentEngine *)shared {
    static RSTorrentEngine *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [RSTorrentEngine new]; });
    return instance;
}

- (BOOL)isRunning {
    return _core != nullptr;
}

- (void)startWithSavePath:(NSString *)savePath statePath:(NSString *)statePath {
    @synchronized (self) {
        if (_core) return;

        // iOS lets an app have only 256 open files by default. Every peer connection is one, so raise it.
        struct rlimit lim;
        if (getrlimit(RLIMIT_NOFILE, &lim) == 0 && lim.rlim_cur < 4096) {
            lim.rlim_cur = lim.rlim_max < 4096 ? lim.rlim_max : 4096;
            setrlimit(RLIMIT_NOFILE, &lim);
        }

        rs::CoreOptions options;
        _core.reset(new rs::TorrentCore(std::string(savePath.UTF8String), std::string(statePath.UTF8String), options));

        _queue = dispatch_queue_create("recipeshare.torrent.poll", DISPATCH_QUEUE_SERIAL);
        _timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue);
        dispatch_source_set_timer(_timer, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), NSEC_PER_SEC, NSEC_PER_SEC / 10);
        __weak RSTorrentEngine *weakSelf = self;
        dispatch_source_set_event_handler(_timer, ^{
            RSTorrentEngine *strongSelf = weakSelf;
            if (strongSelf && strongSelf->_core) strongSelf->_core->poll();
        });
        dispatch_resume(_timer);
    }
}

- (nullable NSString *)resultOrError:(const std::string &)id message:(const std::string &)message error:(NSError **)error {
    if (!id.empty()) return ns(id);
    if (error) {
        NSString *text = message.empty() ? @"Could not add this torrent." : ns(message);
        *error = [NSError errorWithDomain:RSTorrentErrorDomain code:1 userInfo:@{NSLocalizedDescriptionKey: text}];
    }
    return nil;
}

- (nullable NSString *)addTorrentFileAtPath:(NSString *)path error:(NSError **)error {
    if (!_core) return [self resultOrError:"" message:"The torrent engine is not running." error:error];
    std::string message;
    std::string id = _core->addFile(std::string(path.UTF8String), message);
    return [self resultOrError:id message:message error:error];
}

- (nullable NSString *)addMagnet:(NSString *)uri error:(NSError **)error {
    if (!_core) return [self resultOrError:"" message:"The torrent engine is not running." error:error];
    std::string message;
    std::string id = _core->addMagnet(std::string(uri.UTF8String), message);
    return [self resultOrError:id message:message error:error];
}

- (NSArray<RSTorrentItem *> *)items {
    NSMutableArray<RSTorrentItem *> *out = [NSMutableArray array];
    if (!_core) return out;
    for (const rs::TorrentSnap &s : _core->snapshots()) {
        RSTorrentItem *item = [RSTorrentItem new];
        item.torrentID = ns(s.id);
        item.name = ns(s.name);
        item.state = ns(s.state);
        item.errorText = ns(s.error);
        item.progress = s.progress;
        item.total = s.total;
        item.done = s.done;
        item.downRate = s.downRate;
        item.upRate = s.upRate;
        item.peers = s.peers;
        item.seeds = s.seeds;
        item.paused = s.paused;
        item.finished = s.finished;
        item.hasMetadata = s.hasMetadata;
        [out addObject:item];
    }
    return out;
}

- (void)pauseTorrent:(NSString *)torrentID { if (_core) _core->pause(std::string(torrentID.UTF8String)); }
- (void)resumeTorrent:(NSString *)torrentID { if (_core) _core->resume(std::string(torrentID.UTF8String)); }
- (void)removeTorrent:(NSString *)torrentID deleteFiles:(BOOL)deleteFiles {
    if (_core) _core->remove(std::string(torrentID.UTF8String), deleteFiles);
}
- (void)saveState { if (_core) _core->saveState(); }

@end
