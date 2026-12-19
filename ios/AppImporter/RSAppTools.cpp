#include "RSAppTools.h"

#include <zlib.h>

#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

namespace {

// ---------------------------------------------------------------- helpers

void setErr(char *err, size_t errLen, const std::string &msg) {
    if (!err || errLen == 0) return;
    std::snprintf(err, errLen, "%s", msg.c_str());
}

uint16_t rd16(const uint8_t *p) { return (uint16_t)(p[0] | (p[1] << 8)); }
uint32_t rd32(const uint8_t *p) { return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24); }
uint64_t rd64(const uint8_t *p) { return (uint64_t)rd32(p) | ((uint64_t)rd32(p + 4) << 32); }
uint32_t be32(const uint8_t *p) { return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | (uint32_t)p[3]; }
uint64_t be64(const uint8_t *p) { return ((uint64_t)be32(p) << 32) | be32(p + 4); }

bool readAt(FILE *f, uint64_t off, void *buf, size_t n) {
    if (fseeko(f, (off_t)off, SEEK_SET) != 0) return false;
    return fread(buf, 1, n, f) == n;
}

bool makeDirs(const std::string &path, mode_t mode) {
    if (path.empty()) return true;
    std::string cur;
    size_t i = 0;
    if (path[0] == '/') { cur = "/"; i = 1; }
    while (i <= path.size()) {
        size_t j = path.find('/', i);
        if (j == std::string::npos) j = path.size();
        if (j > i) {
            cur += path.substr(i, j - i);
            struct stat st;
            if (stat(cur.c_str(), &st) != 0) {
                if (mkdir(cur.c_str(), mode) != 0 && errno != EEXIST) return false;
            } else if (!S_ISDIR(st.st_mode)) {
                return false;
            }
            cur += "/";
        }
        i = j + 1;
    }
    return true;
}

// A zip entry name is safe if it is relative and never steps out of the destination.
bool safeName(const std::string &name) {
    if (name.empty() || name[0] == '/' || name.find('\0') != std::string::npos || name.find('\\') != std::string::npos) return false;
    size_t i = 0;
    while (i <= name.size()) {
        size_t j = name.find('/', i);
        if (j == std::string::npos) j = name.size();
        if (name.compare(i, j - i, "..") == 0) return false;
        i = j + 1;
    }
    return true;
}

bool safeLinkTarget(const std::string &t) {
    if (t.empty() || t[0] == '/' || t.find('\0') != std::string::npos) return false;
    return safeName(t);
}

// ---------------------------------------------------------------- zip

struct Entry {
    std::string name;
    uint16_t madeBy = 0, flags = 0, method = 0;
    uint32_t crc = 0, extAttr = 0;
    uint64_t csize = 0, usize = 0, localOff = 0;
};

bool readCentralDirectory(FILE *f, uint64_t fileSize, std::vector<Entry> &out, std::string &err) {
    if (fileSize < 22) { err = "That file is too small to be an IPA."; return false; }
    size_t tail = (size_t)std::min<uint64_t>(fileSize, 22 + 65535 + 20 + 56);
    std::vector<uint8_t> buf(tail);
    if (!readAt(f, fileSize - tail, buf.data(), tail)) { err = "Could not read the file."; return false; }
    int64_t eocd = -1;
    for (int64_t i = (int64_t)tail - 22; i >= 0; --i) {
        if (rd32(&buf[i]) == 0x06054b50) { eocd = i; break; }
    }
    if (eocd < 0) { err = "This is not a valid zip/IPA file (or it did not finish downloading)."; return false; }
    uint64_t entries = rd16(&buf[eocd + 10]);
    uint64_t cdSize = rd32(&buf[eocd + 12]);
    uint64_t cdOff = rd32(&buf[eocd + 16]);
    uint64_t eocdAbs = fileSize - tail + (uint64_t)eocd;

    if (entries == 0xFFFF || cdSize == 0xFFFFFFFFu || cdOff == 0xFFFFFFFFu) {
        // zip64: the locator sits right before the end record
        if (eocdAbs < 20) { err = "Unreadable zip64 file."; return false; }
        uint8_t loc[20];
        if (!readAt(f, eocdAbs - 20, loc, 20) || rd32(loc) != 0x07064b50) { err = "Unreadable zip64 file."; return false; }
        uint64_t z64 = rd64(loc + 8);
        uint8_t rec[56];
        if (!readAt(f, z64, rec, 56) || rd32(rec) != 0x06064b50) { err = "Unreadable zip64 file."; return false; }
        entries = rd64(rec + 32);
        cdSize = rd64(rec + 40);
        cdOff = rd64(rec + 48);
    }
    if (cdOff + cdSize > fileSize || cdSize > (1ull << 31)) { err = "The zip directory is damaged."; return false; }

    std::vector<uint8_t> cd((size_t)cdSize);
    if (cdSize && !readAt(f, cdOff, cd.data(), (size_t)cdSize)) { err = "Could not read the zip directory."; return false; }

    size_t p = 0;
    for (uint64_t n = 0; n < entries; ++n) {
        if (p + 46 > cd.size() || rd32(&cd[p]) != 0x02014b50) { err = "The zip directory is damaged."; return false; }
        Entry e;
        e.madeBy = rd16(&cd[p + 4]);
        e.flags = rd16(&cd[p + 8]);
        e.method = rd16(&cd[p + 10]);
        e.crc = rd32(&cd[p + 16]);
        e.csize = rd32(&cd[p + 20]);
        e.usize = rd32(&cd[p + 24]);
        size_t nameLen = rd16(&cd[p + 28]), extraLen = rd16(&cd[p + 30]), commentLen = rd16(&cd[p + 32]);
        e.extAttr = rd32(&cd[p + 38]);
        e.localOff = rd32(&cd[p + 42]);
        if (p + 46 + nameLen + extraLen + commentLen > cd.size()) { err = "The zip directory is damaged."; return false; }
        e.name.assign((const char *)&cd[p + 46], nameLen);
        const uint8_t *x = &cd[p + 46 + nameLen];
        size_t xp = 0;
        while (xp + 4 <= extraLen) {
            uint16_t id = rd16(x + xp), sz = rd16(x + xp + 2);
            if (xp + 4 + sz > extraLen) break;
            if (id == 0x0001) {
                size_t q = xp + 4;
                if (e.usize == 0xFFFFFFFFu && q + 8 <= xp + 4 + sz) { e.usize = rd64(x + q); q += 8; }
                if (e.csize == 0xFFFFFFFFu && q + 8 <= xp + 4 + sz) { e.csize = rd64(x + q); q += 8; }
                if (e.localOff == 0xFFFFFFFFu && q + 8 <= xp + 4 + sz) { e.localOff = rd64(x + q); q += 8; }
            }
            xp += 4 + sz;
        }
        out.push_back(std::move(e));
        p += 46 + nameLen + extraLen + commentLen;
    }
    return true;
}

// Writes the entry's data to `outFd` (or into `mem` if outFd < 0). Returns an error message or "".
std::string extractData(FILE *f, const Entry &e, uint64_t fileSize, int outFd, std::string *mem,
                        uint64_t &doneBytes, uint64_t totalBytes, rs_progress_cb cb, void *ctx) {
    uint8_t lh[30];
    if (!readAt(f, e.localOff, lh, 30) || rd32(lh) != 0x04034b50) return "A file inside the archive is damaged: " + e.name;
    uint64_t dataOff = e.localOff + 30 + rd16(lh + 26) + rd16(lh + 28);
    if (dataOff + e.csize > fileSize) return "The archive is cut off (incomplete download?): " + e.name;
    if (fseeko(f, (off_t)dataOff, SEEK_SET) != 0) return "Could not read the file.";

    std::vector<uint8_t> in(256 * 1024), out(256 * 1024);
    uint32_t crc = crc32(0L, Z_NULL, 0);
    uint64_t remaining = e.csize, produced = 0;

    auto emit = [&](const uint8_t *data, size_t n) -> bool {
        crc = crc32(crc, data, (uInt)n);
        produced += n;
        if (outFd >= 0) {
            size_t w = 0;
            while (w < n) {
                ssize_t k = write(outFd, data + w, n - w);
                if (k <= 0) return false;
                w += (size_t)k;
            }
        } else if (mem) {
            mem->append((const char *)data, n);
        }
        doneBytes += n;
        if (cb && totalBytes) cb((double)doneBytes / (double)totalBytes, ctx);
        return true;
    };

    if (e.method == 0) {
        while (remaining) {
            size_t n = (size_t)std::min<uint64_t>(remaining, in.size());
            if (fread(in.data(), 1, n, f) != n) return "The archive is cut off: " + e.name;
            if (!emit(in.data(), n)) return "Not enough free space on the phone, or it could not be written.";
            remaining -= n;
        }
    } else if (e.method == 8) {
        z_stream zs;
        std::memset(&zs, 0, sizeof zs);
        if (inflateInit2(&zs, -15) != Z_OK) return "Could not start unzipping.";
        int rc = Z_OK;
        while (rc != Z_STREAM_END) {
            if (zs.avail_in == 0) {
                size_t n = (size_t)std::min<uint64_t>(remaining, in.size());
                if (n == 0) { inflateEnd(&zs); return "The archive is cut off: " + e.name; }
                if (fread(in.data(), 1, n, f) != n) { inflateEnd(&zs); return "The archive is cut off: " + e.name; }
                remaining -= n;
                zs.next_in = in.data();
                zs.avail_in = (uInt)n;
            }
            zs.next_out = out.data();
            zs.avail_out = (uInt)out.size();
            rc = inflate(&zs, Z_NO_FLUSH);
            if (rc != Z_OK && rc != Z_STREAM_END) { inflateEnd(&zs); return "A file inside the archive is corrupt: " + e.name; }
            size_t have = out.size() - zs.avail_out;
            if (have && !emit(out.data(), have)) { inflateEnd(&zs); return "Not enough free space on the phone, or it could not be written."; }
        }
        inflateEnd(&zs);
    } else {
        return "Unsupported compression in: " + e.name;
    }
    if (produced != e.usize) return "A file has the wrong size: " + e.name;
    if (crc != e.crc) return "A file failed its checksum (damaged download?): " + e.name;
    return "";
}

}  // namespace

// ---------------------------------------------------------------- public: unzip

extern "C" int rs_unzip(const char *zipPath, const char *destDir, rs_progress_cb progress, void *context,
                        char *err, size_t errLen) {
    FILE *f = fopen(zipPath, "rb");
    if (!f) { setErr(err, errLen, "Could not open the file."); return 1; }
    struct Closer { FILE *f; ~Closer() { if (f) fclose(f); } } closer{f};

    fseeko(f, 0, SEEK_END);
    uint64_t fileSize = (uint64_t)ftello(f);

    std::vector<Entry> entries;
    std::string msg;
    if (!readCentralDirectory(f, fileSize, entries, msg)) { setErr(err, errLen, msg); return 2; }

    std::string dest = destDir;
    while (dest.size() > 1 && dest.back() == '/') dest.pop_back();
    if (!makeDirs(dest, 0755)) { setErr(err, errLen, "Could not create the destination folder."); return 3; }

    uint64_t total = 0, done = 0;
    for (auto &e : entries) total += e.usize;

    for (auto &e : entries) {
        if (!safeName(e.name)) { setErr(err, errLen, "The archive contains an unsafe path: " + e.name); return 4; }
        if (e.flags & 1) { setErr(err, errLen, "The archive is password protected."); return 5; }
        if (e.name.rfind("__MACOSX/", 0) == 0) continue;

        std::string full = dest + "/" + e.name;
        bool isDir = e.name.back() == '/';
        bool unixHost = (e.madeBy >> 8) == 3;
        uint32_t unixMode = unixHost ? (e.extAttr >> 16) : 0;
        bool isLink = unixHost && (unixMode & 0170000) == 0120000;

        if (isDir) {
            if (!makeDirs(full, 0755)) { setErr(err, errLen, "Could not create a folder: " + e.name); return 6; }
            continue;
        }
        size_t slash = full.rfind('/');
        if (slash != std::string::npos && !makeDirs(full.substr(0, slash), 0755)) {
            setErr(err, errLen, "Could not create a folder for: " + e.name);
            return 6;
        }

        if (isLink) {
            std::string target;
            std::string m = extractData(f, e, fileSize, -1, &target, done, total, progress, context);
            if (!m.empty()) { setErr(err, errLen, m); return 7; }
            if (!safeLinkTarget(target)) { setErr(err, errLen, "The archive contains an unsafe link: " + e.name); return 4; }
            unlink(full.c_str());
            if (symlink(target.c_str(), full.c_str()) != 0) { setErr(err, errLen, "Could not create a link: " + e.name); return 6; }
            continue;
        }

        unlink(full.c_str());
        int fd = open(full.c_str(), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0644);
        if (fd < 0) { setErr(err, errLen, "Could not write: " + e.name); return 6; }
        std::string m = extractData(f, e, fileSize, fd, nullptr, done, total, progress, context);
        mode_t mode = unixHost ? (mode_t)(unixMode & 0777) : (mode_t)0644;
        fchmod(fd, (mode | 0600) & 0777);
        close(fd);
        if (!m.empty()) { setErr(err, errLen, m); return 7; }
    }
    if (progress) progress(1.0, context);
    return 0;
}

// ---------------------------------------------------------------- Mach-O

namespace {

constexpr uint32_t MH_MAGIC_64 = 0xfeedfacf;
constexpr uint32_t FAT_MAGIC = 0xcafebabe;
constexpr uint32_t FAT_MAGIC_64 = 0xcafebabf;
constexpr uint32_t CPU_TYPE_ARM64 = 0x0100000c;
constexpr uint32_t LC_ENCRYPTION_INFO_64 = 0x2c;
constexpr uint32_t LC_CODE_SIGNATURE = 0x1d;

struct Slice {
    bool found = false;
    uint64_t off = 0, size = 0;
};

// Picks the arm64 slice (or the only slice). Returns false if the file is not a Mach-O.
bool pickSlice(FILE *f, uint64_t fileSize, Slice &s, bool &hasArm64) {
    uint8_t h[32];
    if (!readAt(f, 0, h, 8)) return false;
    uint32_t magic = be32(h);
    hasArm64 = false;
    if (magic == FAT_MAGIC || magic == FAT_MAGIC_64) {
        bool is64 = magic == FAT_MAGIC_64;
        uint32_t n = be32(h + 4);
        if (n == 0 || n > 16) return false;
        size_t entry = is64 ? 32 : 20;
        for (uint32_t i = 0; i < n; ++i) {
            uint8_t a[32];
            if (!readAt(f, 8 + (uint64_t)i * entry, a, entry)) return false;
            uint32_t cpu = be32(a);
            uint64_t off = is64 ? be64(a + 8) : be32(a + 8);
            uint64_t sz = is64 ? be64(a + 16) : be32(a + 12);
            if (cpu == CPU_TYPE_ARM64) { s.found = true; s.off = off; s.size = sz; hasArm64 = true; break; }
            if (!s.found) { s.found = true; s.off = off; s.size = sz; }
        }
        return s.found;
    }
    uint32_t leMagic = rd32(h);
    if (leMagic == MH_MAGIC_64) {
        uint8_t c[4];
        if (!readAt(f, 4, c, 4)) return false;
        hasArm64 = rd32(c) == CPU_TYPE_ARM64;
        s.found = true; s.off = 0; s.size = fileSize;
        return true;
    }
    return false;
}

}  // namespace

extern "C" void rs_macho_inspect(const char *path, rs_macho_info *out) {
    std::memset(out, 0, sizeof *out);
    FILE *f = fopen(path, "rb");
    if (!f) return;
    struct Closer { FILE *f; ~Closer() { fclose(f); } } closer{f};
    fseeko(f, 0, SEEK_END);
    uint64_t fileSize = (uint64_t)ftello(f);

    Slice s;
    bool arm = false;
    if (!pickSlice(f, fileSize, s, arm)) return;
    uint8_t hdr[32];
    if (!readAt(f, s.off, hdr, 32) || rd32(hdr) != MH_MAGIC_64) return;
    out->valid = 1;
    out->has_arm64 = arm ? 1 : 0;
    uint32_t fileType = rd32(hdr + 12), ncmds = rd32(hdr + 16), sizeofcmds = rd32(hdr + 20);
    out->is_dylib = fileType == 6 ? 1 : 0;
    if (sizeofcmds > (1u << 24)) return;

    std::vector<uint8_t> cmds(sizeofcmds);
    if (!readAt(f, s.off + 32, cmds.data(), sizeofcmds)) return;
    size_t p = 0;
    for (uint32_t i = 0; i < ncmds && p + 8 <= cmds.size(); ++i) {
        uint32_t cmd = rd32(&cmds[p]), sz = rd32(&cmds[p + 4]);
        if (sz < 8 || p + sz > cmds.size()) break;
        if (cmd == LC_ENCRYPTION_INFO_64 && sz >= 24 && rd32(&cmds[p + 16]) != 0) out->encrypted = 1;
        if (cmd == LC_CODE_SIGNATURE) out->has_signature = 1;
        p += sz;
    }
}

extern "C" char *rs_read_entitlements_xml(const char *path) {
    FILE *f = fopen(path, "rb");
    if (!f) return nullptr;
    struct Closer { FILE *f; ~Closer() { fclose(f); } } closer{f};
    fseeko(f, 0, SEEK_END);
    uint64_t fileSize = (uint64_t)ftello(f);

    Slice s;
    bool arm = false;
    if (!pickSlice(f, fileSize, s, arm)) return nullptr;
    uint8_t hdr[32];
    if (!readAt(f, s.off, hdr, 32) || rd32(hdr) != MH_MAGIC_64) return nullptr;
    uint32_t ncmds = rd32(hdr + 16), sizeofcmds = rd32(hdr + 20);
    if (sizeofcmds > (1u << 24)) return nullptr;
    std::vector<uint8_t> cmds(sizeofcmds);
    if (!readAt(f, s.off + 32, cmds.data(), sizeofcmds)) return nullptr;

    uint64_t sigOff = 0, sigSize = 0;
    size_t p = 0;
    for (uint32_t i = 0; i < ncmds && p + 8 <= cmds.size(); ++i) {
        uint32_t cmd = rd32(&cmds[p]), sz = rd32(&cmds[p + 4]);
        if (sz < 8 || p + sz > cmds.size()) break;
        if (cmd == LC_CODE_SIGNATURE && sz >= 16) { sigOff = rd32(&cmds[p + 8]); sigSize = rd32(&cmds[p + 12]); }
        p += sz;
    }
    if (!sigSize || sigSize > (1u << 26)) return nullptr;

    std::vector<uint8_t> sig((size_t)sigSize);
    if (!readAt(f, s.off + sigOff, sig.data(), sig.size()) || sig.size() < 12 || be32(sig.data()) != 0xfade0cc0) return nullptr;
    uint32_t count = be32(&sig[8]);
    for (uint32_t i = 0; i < count && 12 + (size_t)i * 8 + 8 <= sig.size(); ++i) {
        uint32_t off = be32(&sig[12 + i * 8 + 4]);
        if ((size_t)off + 8 > sig.size() || be32(&sig[off]) != 0xfade7171) continue;
        uint32_t len = be32(&sig[off + 4]);
        if (len < 8 || (size_t)off + len > sig.size()) return nullptr;
        char *res = (char *)std::malloc(len - 8 + 1);
        if (!res) return nullptr;
        std::memcpy(res, &sig[off + 8], len - 8);
        res[len - 8] = 0;
        return res;
    }
    return nullptr;
}

extern "C" void rs_free(void *p) { std::free(p); }
