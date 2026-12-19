// A small, plain C++ wrapper around libtorrent for the Torrents screen.
// No Objective-C or Swift in here on purpose: it can be built and tested on any machine that has libtorrent,
// and TorrentBridge.mm (the only file that touches Objective-C) just forwards to it.
#pragma once

#include <cstdint>
#include <memory>
#include <string>
#include <vector>

namespace rs {

struct TorrentSnap {
    std::string id;        // info hash (hex)
    std::string name;
    std::string state;     // short label for the screen: "Downloading", "Done", "Paused", ...
    std::string error;     // empty when all is well
    double progress = 0;   // 0...1
    std::int64_t total = 0;
    std::int64_t done = 0;
    int downRate = 0;      // bytes per second
    int upRate = 0;
    int peers = 0;
    int seeds = 0;
    bool paused = false;
    bool finished = false;
    bool hasMetadata = false;
};

struct CoreOptions {
    std::string listenInterfaces = "0.0.0.0:6881,[::]:6881";
    bool dht = true;
    // Local-network discovery and UPnP/NAT-PMP make iOS ask for "Local Network" access, and a phone is almost always
    // behind NAT anyway, so they stay off. Tests turn nothing on either.
    bool localDiscovery = false;
    bool portMapping = false;
    int connectionsLimit = 300;
    // Stop uploading once a torrent is complete (this is a "download it to my phone" tool, not a seeding one).
    // Uploading WHILE downloading stays on: peers reward it with speed.
    bool stopWhenFinished = true;
};

class TorrentCore {
public:
    // savePath: where the downloaded files go. statePath: where we keep .torrent copies and resume data.
    TorrentCore(const std::string& savePath, const std::string& statePath, const CoreOptions& options = CoreOptions());
    ~TorrentCore();
    TorrentCore(const TorrentCore&) = delete;
    TorrentCore& operator=(const TorrentCore&) = delete;

    // Return the torrent id, or "" with `error` filled in.
    std::string addFile(const std::string& torrentPath, std::string& error);
    std::string addMagnet(const std::string& uri, std::string& error);

    std::vector<TorrentSnap> snapshots();
    void pause(const std::string& id);
    void resume(const std::string& id);
    void remove(const std::string& id, bool deleteFiles);

    // Call about once a second: reads libtorrent's alerts (progress events, resume data, errors).
    void poll();
    // Ask every torrent for resume data (so a relaunch picks up where it stopped). Call when the app goes to the background.
    void saveState();

    // For tests: connect a torrent straight to a known peer.
    void connectPeer(const std::string& id, const std::string& ip, int port);
    int listenPort() const;

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};

}  // namespace rs
