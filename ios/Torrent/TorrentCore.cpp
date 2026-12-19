#include "TorrentCore.hpp"

#include <libtorrent/add_torrent_params.hpp>
#include <libtorrent/alert_types.hpp>
#include <libtorrent/bencode.hpp>
#include <libtorrent/error_code.hpp>
#include <libtorrent/magnet_uri.hpp>
#include <libtorrent/read_resume_data.hpp>
#include <libtorrent/session.hpp>
#include <libtorrent/settings_pack.hpp>
#include <libtorrent/torrent_flags.hpp>
#include <libtorrent/torrent_handle.hpp>
#include <libtorrent/torrent_info.hpp>
#include <libtorrent/torrent_status.hpp>
#include <libtorrent/write_resume_data.hpp>

#include <algorithm>
#include <atomic>
#include <cctype>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <iterator>
#include <map>
#include <mutex>
#include <set>
#include <sstream>
#include <thread>
#include <sys/stat.h>
#include <dirent.h>
#include <unistd.h>

namespace rs {

namespace {

std::string hexOf(const lt::sha1_hash& h) {
    std::ostringstream os;
    os << h;
    return os.str();
}

std::string idOf(const lt::torrent_handle& h) {
    return hexOf(h.info_hashes().get_best());
}

bool readFile(const std::string& path, std::vector<char>& out) {
    std::ifstream in(path, std::ios::binary);
    if (!in) return false;
    out.assign(std::istreambuf_iterator<char>(in), std::istreambuf_iterator<char>());
    return true;
}

bool writeFile(const std::string& path, const char* data, size_t size) {
    // Write to a temp name first so a crash never leaves half a file where resume data should be.
    std::string tmp = path + ".tmp";
    {
        std::ofstream out(tmp, std::ios::binary | std::ios::trunc);
        if (!out) return false;
        out.write(data, static_cast<std::streamsize>(size));
        if (!out) return false;
    }
    return std::rename(tmp.c_str(), path.c_str()) == 0;
}

bool exists(const std::string& path) {
    struct stat st;
    return ::stat(path.c_str(), &st) == 0;
}

void makeDirs(const std::string& path) {
    for (size_t i = 1; i <= path.size(); ++i) {
        if (i == path.size() || path[i] == '/') {
            ::mkdir(path.substr(0, i).c_str(), 0755);
        }
    }
}

bool isHexId(const std::string& s) {
    if (s.size() != 40) return false;
    return std::all_of(s.begin(), s.end(), [](unsigned char c) { return std::isxdigit(c) != 0; });
}

}  // namespace

struct TorrentCore::Impl {
    std::string savePath;
    std::string statePath;
    CoreOptions options;
    std::unique_ptr<lt::session> ses;
    std::mutex mutex;                                   // guards the maps below
    std::map<std::string, lt::torrent_handle> handles;  // id -> handle
    std::set<std::string> finishedIds;                  // ids of torrents we already stopped after completion
    std::set<std::string> removing;                     // ids being removed: ignore their resume data
    std::atomic<int> pendingResume{0};   // poll() and saveState() may run on different threads

    std::string stateFile(const std::string& id, const char* ext) const { return statePath + "/" + id + ext; }

    void applyCommon(lt::add_torrent_params& atp) {
        atp.save_path = savePath;
        // We pause/resume ourselves; libtorrent's queue would otherwise hold back everything past its 3rd download.
        atp.flags &= ~lt::torrent_flags::auto_managed;
    }

    std::string addParams(lt::add_torrent_params atp, bool startPaused, std::string& error) {
        applyCommon(atp);
        if (startPaused) atp.flags |= lt::torrent_flags::paused;
        else atp.flags &= ~lt::torrent_flags::paused;
        lt::error_code ec;
        lt::torrent_handle h = ses->add_torrent(std::move(atp), ec);
        if (ec || !h.is_valid()) {
            error = ec ? ec.message() : "Could not add this torrent.";
            return "";
        }
        std::string id = idOf(h);
        std::lock_guard<std::mutex> lock(mutex);
        handles[id] = h;
        return id;
    }

    void restore() {
        DIR* d = ::opendir(statePath.c_str());
        if (!d) return;
        std::set<std::string> ids;
        while (dirent* e = ::readdir(d)) {
            std::string name = e->d_name;
            auto dot = name.rfind('.');
            if (dot == std::string::npos) continue;
            std::string id = name.substr(0, dot);
            std::string ext = name.substr(dot);
            if (isHexId(id) && (ext == ".torrent" || ext == ".magnet" || ext == ".resume")) ids.insert(id);
        }
        ::closedir(d);

        for (const auto& id : ids) {
            lt::add_torrent_params atp;
            std::vector<char> buf;
            bool ok = false;
            lt::error_code ec;
            if (readFile(stateFile(id, ".resume"), buf)) {
                atp = lt::read_resume_data(lt::span<char const>(buf.data(), static_cast<int>(buf.size())), ec);
                ok = !ec;
            }
            if (!ok) {
                atp = lt::add_torrent_params();
                if (readFile(stateFile(id, ".torrent"), buf)) {
                    try {
                        atp.ti = std::make_shared<lt::torrent_info>(buf.data(), static_cast<int>(buf.size()));
                        ok = true;
                    } catch (...) {}
                } else if (readFile(stateFile(id, ".magnet"), buf)) {
                    lt::error_code ec2;
                    atp = lt::parse_magnet_uri(std::string(buf.begin(), buf.end()), ec2);
                    ok = !ec2;
                }
            }
            if (!ok) continue;
            bool done = exists(stateFile(id, ".done"));
            std::string err;
            std::string got = addParams(std::move(atp), done, err);
            if (got.empty()) continue;
            if (done) {
                std::lock_guard<std::mutex> lock(mutex);
                finishedIds.insert(got);
            }
        }
    }

    void requestResume(const lt::torrent_handle& h) {
        if (!h.is_valid()) return;
        lt::torrent_status st = h.status();
        if (!st.has_metadata) return;           // nothing worth saving yet
        if (!st.need_save_resume) return;
        h.save_resume_data(lt::torrent_handle::save_info_dict);
        ++pendingResume;
    }
};

TorrentCore::TorrentCore(const std::string& savePath, const std::string& statePath, const CoreOptions& options)
    : impl_(new Impl) {
    impl_->savePath = savePath;
    impl_->statePath = statePath;
    impl_->options = options;
    makeDirs(savePath);
    makeDirs(statePath);

    lt::settings_pack sp = lt::default_settings();
    sp.set_str(lt::settings_pack::listen_interfaces, options.listenInterfaces);
    sp.set_bool(lt::settings_pack::enable_dht, options.dht);
    sp.set_bool(lt::settings_pack::enable_lsd, options.localDiscovery);
    sp.set_bool(lt::settings_pack::enable_upnp, options.portMapping);
    sp.set_bool(lt::settings_pack::enable_natpmp, options.portMapping);

    // Speed. Most of these only matter on a fast connection with many peers.
    sp.set_int(lt::settings_pack::connections_limit, options.connectionsLimit);
    sp.set_int(lt::settings_pack::download_rate_limit, 0);   // unlimited
    sp.set_int(lt::settings_pack::upload_rate_limit, 0);     // unlimited while downloading (peers reward uploaders)
    sp.set_bool(lt::settings_pack::announce_to_all_trackers, true);  // more peers sooner
    sp.set_bool(lt::settings_pack::announce_to_all_tiers, true);
    sp.set_int(lt::settings_pack::request_timeout, 12);      // give up on a slow block sooner (default 50 s)
    sp.set_int(lt::settings_pack::peer_connect_timeout, 8);
    sp.set_int(lt::settings_pack::max_out_request_queue, 1000);
    sp.set_int(lt::settings_pack::max_queued_disk_bytes, 16 * 1024 * 1024);  // let the disk queue absorb bursts
    sp.set_int(lt::settings_pack::unchoke_slots_limit, 8);
    sp.set_int(lt::settings_pack::min_reconnect_time, 20);   // retry flaky peers sooner (default 60 s)

    const std::uint32_t mask = static_cast<std::uint32_t>(lt::alert_category::status)
        | static_cast<std::uint32_t>(lt::alert_category::error)
        | static_cast<std::uint32_t>(lt::alert_category::storage);
    sp.set_int(lt::settings_pack::alert_mask, static_cast<int>(mask));

    lt::session_params params(sp);
    impl_->ses.reset(new lt::session(std::move(params)));
    impl_->restore();
}

TorrentCore::~TorrentCore() {
    if (!impl_ || !impl_->ses) return;
    saveState();
    // Give libtorrent a moment to hand back resume data, then write it.
    auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(4);
    while (impl_->pendingResume > 0 && std::chrono::steady_clock::now() < deadline) {
        poll();
        std::this_thread::sleep_for(std::chrono::milliseconds(50));
    }
    impl_->ses.reset();
}

std::string TorrentCore::addFile(const std::string& torrentPath, std::string& error) {
    std::vector<char> buf;
    if (!readFile(torrentPath, buf)) {
        error = "Could not read that file.";
        return "";
    }
    lt::add_torrent_params atp;
    try {
        atp.ti = std::make_shared<lt::torrent_info>(buf.data(), static_cast<int>(buf.size()));
    } catch (const std::exception& e) {
        error = std::string("That is not a valid .torrent file (") + e.what() + ").";
        return "";
    }
    std::string id = hexOf(atp.ti->info_hashes().get_best());
    {
        std::lock_guard<std::mutex> lock(impl_->mutex);
        if (impl_->handles.count(id)) return id;   // already added
    }
    writeFile(impl_->stateFile(id, ".torrent"), buf.data(), buf.size());
    return impl_->addParams(std::move(atp), false, error);
}

std::string TorrentCore::addMagnet(const std::string& uri, std::string& error) {
    lt::error_code ec;
    lt::add_torrent_params atp = lt::parse_magnet_uri(uri, ec);
    if (ec) {
        error = "That magnet link is not valid.";
        return "";
    }
    std::string id = hexOf(atp.info_hashes.get_best());
    {
        std::lock_guard<std::mutex> lock(impl_->mutex);
        if (impl_->handles.count(id)) return id;
    }
    writeFile(impl_->stateFile(id, ".magnet"), uri.data(), uri.size());
    return impl_->addParams(std::move(atp), false, error);
}

std::vector<TorrentSnap> TorrentCore::snapshots() {
    std::vector<std::pair<std::string, lt::torrent_handle>> list;
    {
        std::lock_guard<std::mutex> lock(impl_->mutex);
        for (auto& kv : impl_->handles) list.emplace_back(kv.first, kv.second);
    }
    std::vector<TorrentSnap> out;
    for (auto& kv : list) {
        if (!kv.second.is_valid()) continue;
        lt::torrent_status st = kv.second.status();
        TorrentSnap s;
        s.id = kv.first;
        s.name = st.name.empty() ? kv.first : st.name;
        s.hasMetadata = st.has_metadata;
        s.progress = st.has_metadata ? static_cast<double>(st.progress) : 0.0;
        s.total = st.total_wanted;
        s.done = st.total_wanted_done;
        s.downRate = st.download_payload_rate;
        s.upRate = st.upload_payload_rate;
        s.peers = st.num_peers;
        s.seeds = st.num_seeds;
        s.paused = static_cast<bool>(st.flags & lt::torrent_flags::paused);
        s.finished = st.has_metadata && (st.is_finished || st.state == lt::torrent_status::finished || st.state == lt::torrent_status::seeding);
        if (st.errc) s.error = st.errc.message();

        if (s.finished) s.state = "Done";
        else if (s.paused) s.state = "Paused";
        else {
            switch (st.state) {
                case lt::torrent_status::checking_files:
                case lt::torrent_status::checking_resume_data: s.state = "Checking files"; break;
                case lt::torrent_status::downloading_metadata: s.state = "Finding the file info"; break;
                case lt::torrent_status::downloading:
                    s.state = (st.num_peers == 0) ? "Looking for peers" : "Downloading";
                    break;
                default: s.state = "Working"; break;
            }
        }
        out.push_back(std::move(s));
    }
    std::sort(out.begin(), out.end(), [](const TorrentSnap& a, const TorrentSnap& b) { return a.name < b.name; });
    return out;
}

void TorrentCore::pause(const std::string& id) {
    std::lock_guard<std::mutex> lock(impl_->mutex);
    auto it = impl_->handles.find(id);
    if (it != impl_->handles.end() && it->second.is_valid()) it->second.pause();
}

void TorrentCore::resume(const std::string& id) {
    lt::torrent_handle h;
    {
        std::lock_guard<std::mutex> lock(impl_->mutex);
        auto it = impl_->handles.find(id);
        if (it == impl_->handles.end()) return;
        h = it->second;
        // Resuming a finished torrent would start seeding; it only makes sense to re-check files.
        impl_->finishedIds.erase(id);
    }
    if (!h.is_valid()) return;
    ::unlink(impl_->stateFile(id, ".done").c_str());
    h.clear_error();
    h.resume();
}

void TorrentCore::remove(const std::string& id, bool deleteFiles) {
    lt::torrent_handle h;
    {
        std::lock_guard<std::mutex> lock(impl_->mutex);
        auto it = impl_->handles.find(id);
        if (it == impl_->handles.end()) return;
        h = it->second;
        impl_->handles.erase(it);
        impl_->finishedIds.erase(id);
        impl_->removing.insert(id);
    }
    if (h.is_valid()) impl_->ses->remove_torrent(h, deleteFiles ? lt::session::delete_files : lt::remove_flags_t{});
    for (const char* ext : {".torrent", ".magnet", ".resume", ".done", ".resume.tmp"}) ::unlink(impl_->stateFile(id, ext).c_str());
}

void TorrentCore::saveState() {
    std::vector<lt::torrent_handle> list;
    {
        std::lock_guard<std::mutex> lock(impl_->mutex);
        for (auto& kv : impl_->handles) list.push_back(kv.second);
    }
    for (auto& h : list) impl_->requestResume(h);
}

void TorrentCore::poll() {
    std::vector<lt::alert*> alerts;
    impl_->ses->pop_alerts(&alerts);
    for (lt::alert* a : alerts) {
        if (auto* fin = lt::alert_cast<lt::torrent_finished_alert>(a)) {
            std::string id = idOf(fin->handle);
            bool first = false;
            {
                std::lock_guard<std::mutex> lock(impl_->mutex);
                first = impl_->finishedIds.insert(id).second;
            }
            if (first) {
                writeFile(impl_->stateFile(id, ".done"), "", 0);
                if (impl_->options.stopWhenFinished) fin->handle.pause();
                impl_->requestResume(fin->handle);
            }
        } else if (auto* rd = lt::alert_cast<lt::save_resume_data_alert>(a)) {
            std::string id = idOf(rd->handle);
            if (impl_->pendingResume > 0) --impl_->pendingResume;
            bool skip;
            {
                std::lock_guard<std::mutex> lock(impl_->mutex);
                skip = impl_->removing.count(id) > 0;
            }
            if (!skip) {
                lt::entry e = lt::write_resume_data(rd->params);
                std::vector<char> buf;
                lt::bencode(std::back_inserter(buf), e);
                writeFile(impl_->stateFile(id, ".resume"), buf.data(), buf.size());
            }
        } else if (lt::alert_cast<lt::save_resume_data_failed_alert>(a)) {
            if (impl_->pendingResume > 0) --impl_->pendingResume;
        } else if (auto* meta = lt::alert_cast<lt::metadata_received_alert>(a)) {
            // A magnet link just learned what it is: keep that so a relaunch does not have to look it up again.
            impl_->requestResume(meta->handle);
        }
    }
}

void TorrentCore::connectPeer(const std::string& id, const std::string& ip, int port) {
    std::lock_guard<std::mutex> lock(impl_->mutex);
    auto it = impl_->handles.find(id);
    if (it == impl_->handles.end()) return;
    lt::error_code ec;
    it->second.connect_peer(lt::tcp::endpoint(lt::make_address(ip, ec), static_cast<unsigned short>(port)));
}

int TorrentCore::listenPort() const {
    return impl_->ses ? impl_->ses->listen_port() : 0;
}

}  // namespace rs
