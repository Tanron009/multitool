// Real transfer test on one machine: a seeder session serves a 40 MB file over 127.0.0.1, and TorrentCore downloads it
// (once from a .torrent file, once from a magnet link). Also checks resume after restart and removal.
// Build and run:  bash ios/Torrent/tests/run.sh
#include "../TorrentCore.hpp"

#include <libtorrent/add_torrent_params.hpp>
#include <libtorrent/bencode.hpp>
#include <libtorrent/create_torrent.hpp>
#include <libtorrent/session.hpp>
#include <libtorrent/torrent_info.hpp>
#include <libtorrent/torrent_status.hpp>

#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <iostream>
#include <random>
#include <thread>
#include <sys/stat.h>

using namespace std::chrono;

static int failures = 0;
#define CHECK(cond, msg) do { if (!(cond)) { std::cerr << "FAIL: " << msg << "\n"; ++failures; } else { std::cout << "ok:   " << msg << "\n"; } } while (0)

static bool fileExists(const std::string& p) { struct stat st; return ::stat(p.c_str(), &st) == 0; }
static long fileSize(const std::string& p) { struct stat st; return ::stat(p.c_str(), &st) == 0 ? (long)st.st_size : -1; }

static bool sameFile(const std::string& a, const std::string& b) {
    std::ifstream x(a, std::ios::binary), y(b, std::ios::binary);
    if (!x || !y) return false;
    char bx[65536], by[65536];
    while (true) {
        x.read(bx, sizeof bx); y.read(by, sizeof by);
        if (x.gcount() != y.gcount()) return false;
        if (x.gcount() == 0) return true;
        if (memcmp(bx, by, (size_t)x.gcount()) != 0) return false;
    }
}

template <class Pred>
static bool waitFor(rs::TorrentCore& core, int seconds, Pred pred, const std::string& id = "", int seedPort = 0) {
    auto end = steady_clock::now() + std::chrono::seconds(seconds);
    int tick = 0;
    while (steady_clock::now() < end) {
        core.poll();
        if (!id.empty() && seedPort && tick % 10 == 0) core.connectPeer(id, "127.0.0.1", seedPort);
        auto snaps = core.snapshots();
        if (pred(snaps)) return true;
        ++tick;
        std::this_thread::sleep_for(milliseconds(100));
    }
    return false;
}

int main() {
    const std::string root = "/tmp/rs-torrent-test";
    std::system(("rm -rf " + root).c_str());
    for (auto d : {"/seed", "/dl1", "/st1", "/dl2", "/st2", "/dl3", "/st3"}) std::system(("mkdir -p " + root + d).c_str());

    // 1. a 40 MB file of random bytes
    const std::string dataPath = root + "/seed/payload.bin";
    {
        std::mt19937_64 rng(42);
        std::ofstream f(dataPath, std::ios::binary);
        std::vector<uint64_t> block(1 << 17);
        for (int i = 0; i < 40; ++i) {
            for (auto& v : block) v = rng();
            f.write((const char*)block.data(), (std::streamsize)(block.size() * 8));
        }
    }
    CHECK(fileSize(dataPath) == 40L * 1024 * 1024, "test file is 40 MB");

    // 2. make the .torrent
    lt::file_storage fs;
    lt::add_files(fs, dataPath);
    lt::create_torrent ct(fs, 256 * 1024);
    lt::error_code ec;
    lt::set_piece_hashes(ct, root + "/seed", ec);
    CHECK(!ec, "piece hashes computed");
    std::vector<char> buf;
    lt::bencode(std::back_inserter(buf), ct.generate());
    const std::string torrentPath = root + "/payload.torrent";
    { std::ofstream t(torrentPath, std::ios::binary); t.write(buf.data(), (std::streamsize)buf.size()); }
    lt::torrent_info ti((const char*)buf.data(), (int)buf.size());
    const std::string wantId = [&] { std::ostringstream o; o << ti.info_hashes().get_best(); return o.str(); }();

    // 3. the seeder
    lt::settings_pack sp = lt::default_settings();
    sp.set_str(lt::settings_pack::listen_interfaces, "127.0.0.1:6891");
    sp.set_bool(lt::settings_pack::enable_dht, false);
    sp.set_bool(lt::settings_pack::enable_lsd, false);
    sp.set_bool(lt::settings_pack::enable_upnp, false);
    sp.set_bool(lt::settings_pack::enable_natpmp, false);
    lt::session seeder(sp);
    {
        lt::add_torrent_params atp;
        atp.ti = std::make_shared<lt::torrent_info>(ti);
        atp.save_path = root + "/seed";
        atp.flags |= lt::torrent_flags::seed_mode;
        seeder.add_torrent(std::move(atp));
    }
    std::this_thread::sleep_for(milliseconds(500));

    rs::CoreOptions opt;
    opt.listenInterfaces = "127.0.0.1:6892";
    opt.dht = false;

    // 4. download from the .torrent file
    {
        rs::TorrentCore core(root + "/dl1", root + "/st1", opt);
        std::string err;
        std::string id = core.addFile(torrentPath, err);
        CHECK(id == wantId, "addFile returns the info hash (" + id + ")");
        CHECK(err.empty(), "addFile reports no error");
        std::string dupe = core.addFile(torrentPath, err);
        CHECK(dupe == id, "adding the same torrent twice is a no-op");

        auto t0 = steady_clock::now();
        bool done = waitFor(core, 60, [&](auto& s) { return s.size() == 1 && s[0].finished; }, id, 6891);
        double secs = duration<double>(steady_clock::now() - t0).count();
        CHECK(done, "download from .torrent finished");
        if (done) std::cout << "      40 MB in " << secs << " s over loopback (" << (40.0 / secs) << " MB/s)\n";
        CHECK(sameFile(dataPath, root + "/dl1/payload.bin"), "downloaded file is byte-for-byte identical");

        for (int i = 0; i < 20; ++i) { core.poll(); std::this_thread::sleep_for(milliseconds(50)); }
        auto s = core.snapshots();
        CHECK(s.size() == 1 && s[0].paused && s[0].finished && s[0].state == "Done", "stopped (not seeding) after finishing, state says Done");
        CHECK(fileExists(root + "/st1/" + id + ".done"), "completion marker written");
    }
    // 5. relaunch: it comes back finished and does not restart
    {
        rs::TorrentCore core(root + "/dl1", root + "/st1", opt);
        for (int i = 0; i < 30; ++i) { core.poll(); std::this_thread::sleep_for(milliseconds(100)); }
        auto s = core.snapshots();
        CHECK(s.size() == 1, "relaunch restores the torrent");
        CHECK(s.size() == 1 && s[0].finished && s[0].paused, "restored torrent is still finished and stopped");
        std::string id = s.empty() ? "" : s[0].id;
        core.remove(id, true);
        CHECK(core.snapshots().empty(), "remove drops it from the list");
        std::this_thread::sleep_for(milliseconds(800));
        core.poll();
        CHECK(!fileExists(root + "/dl1/payload.bin"), "remove + delete files deletes the download");
        CHECK(!fileExists(root + "/st1/" + id + ".torrent"), "remove clears saved state");
    }
    // 6. download from a magnet link (metadata comes from the peer)
    {
        rs::TorrentCore core(root + "/dl2", root + "/st2", opt);
        std::string err;
        std::string id = core.addMagnet("magnet:?xt=urn:btih:" + wantId + "&dn=payload.bin", err);
        CHECK(id == wantId, "addMagnet returns the info hash");
        auto t0 = steady_clock::now();
        bool done = waitFor(core, 60, [&](auto& s) { return s.size() == 1 && s[0].finished; }, id, 6891);
        double secs = duration<double>(steady_clock::now() - t0).count();
        CHECK(done, "download from magnet link finished");
        if (done) std::cout << "      40 MB in " << secs << " s via magnet\n";
        CHECK(sameFile(dataPath, root + "/dl2/payload.bin"), "magnet download is byte-for-byte identical");
        std::string bad;
        CHECK(core.addMagnet("not a magnet", bad).empty() && !bad.empty(), "a bad magnet link gives an error");
        CHECK(core.addFile("/nonexistent.torrent", bad).empty(), "a missing .torrent file gives an error");
        { std::ofstream g(root + "/garbage.torrent"); g << "this is not bencode"; }
        std::string bad2;
        CHECK(core.addFile(root + "/garbage.torrent", bad2).empty() && !bad2.empty(), "a garbage .torrent file gives an error");
    }
    // 7. closing the app halfway: the next launch continues instead of starting over
    {
        lt::settings_pack slow;
        slow.set_int(lt::settings_pack::upload_rate_limit, 3 * 1024 * 1024);
        seeder.apply_settings(slow);
        double before = 0;
        {
            rs::TorrentCore core(root + "/dl3", root + "/st3", opt);
            std::string err;
            std::string id = core.addFile(torrentPath, err);
            bool part = waitFor(core, 30, [&](auto& s) { return s.size() == 1 && s[0].progress >= 0.25; }, id, 6891);
            CHECK(part, "reached 25% on a throttled seeder");
            before = core.snapshots().at(0).progress;
        }   // destructor saves resume data, like the app going to the background
        lt::settings_pack fast;
        fast.set_int(lt::settings_pack::upload_rate_limit, 0);
        seeder.apply_settings(fast);
        {
            rs::TorrentCore core(root + "/dl3", root + "/st3", opt);
            std::string id = wantId;
            double after = -1;
            waitFor(core, 20, [&](auto& s) { if (s.size() == 1 && s[0].state != "Checking files") { after = s[0].progress; return true; } return false; }, id, 6891);
            std::cout << "      progress before closing " << before << ", right after relaunch " << after << "\n";
            CHECK(after >= before * 0.8, "relaunch keeps the progress (no start from zero)");
            bool done = waitFor(core, 60, [&](auto& s) { return s.size() == 1 && s[0].finished; }, id, 6891);
            CHECK(done, "finishes after the relaunch");
            CHECK(sameFile(dataPath, root + "/dl3/payload.bin"), "file is identical after interrupted download");
        }
    }
    std::cout << (failures ? "\nFAILED: " : "\nAll passed. ") << failures << " failure(s)\n";
    return failures ? 1 : 0;
}
