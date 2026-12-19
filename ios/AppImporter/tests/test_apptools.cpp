#include "../RSAppTools.h"

#include <cstdio>
#include <cstring>
#include <string>
#include <sys/stat.h>
#include <unistd.h>

static int failures = 0;
#define CHECK(cond, msg) do { if (!(cond)) { std::printf("FAIL: %s\n", msg); ++failures; } else { std::printf("ok:   %s\n", msg); } } while (0)

static std::string F(const char *base, const char *name) { return std::string(base) + "/" + name; }
static bool exists(const std::string &p) { struct stat st; return lstat(p.c_str(), &st) == 0; }
static long sizeOf(const std::string &p) { struct stat st; return lstat(p.c_str(), &st) == 0 ? (long)st.st_size : -1; }

static double lastProgress = 0;
static int progressCalls = 0;
static void onProgress(double f, void *) { lastProgress = f; ++progressCalls; }

int main(int argc, char **argv) {
    const char *fx = argv[1], *work = argv[2];
    char err[512];

    // ---- good archive
    std::string d1 = std::string(work) + "/good";
    int rc = rs_unzip(F(fx, "good.zip").c_str(), d1.c_str(), onProgress, nullptr, err, sizeof err);
    CHECK(rc == 0, "good.zip extracts");
    if (rc) std::printf("  err: %s\n", err);
    CHECK(progressCalls > 3 && lastProgress == 1.0, "progress reaches 1.0");
    CHECK(sizeOf(d1 + "/Payload/Test.app/Big.bin") == 256 * 80000, "20 MB file has the right size");
    CHECK(sizeOf(d1 + "/Payload/Test.app/Info.plist") == 2000, "small deflated file has the right size");
    CHECK(sizeOf(d1 + "/Payload/Test.app/empty.txt") == 0, "empty file created");
    CHECK(exists(d1 + "/Payload/Test.app/caf\xc3\xa9.txt"), "unicode filename kept");
    CHECK(!exists(d1 + "/__MACOSX"), "__MACOSX skipped");
    struct stat st;
    CHECK(stat((d1 + "/Payload/Test.app/Test").c_str(), &st) == 0 && (st.st_mode & 0100), "executable bit kept");
    CHECK(lstat((d1 + "/Payload/Test.app/Link").c_str(), &st) == 0 && S_ISLNK(st.st_mode), "symlink recreated");
    char target[64] = {0};
    ssize_t n = readlink((d1 + "/Payload/Test.app/Link").c_str(), target, sizeof target - 1);
    CHECK(n > 0 && std::strcmp(target, "Info.plist") == 0, "symlink target correct");

    // ---- extracting the same archive again over the top still works
    rc = rs_unzip(F(fx, "good.zip").c_str(), d1.c_str(), nullptr, nullptr, err, sizeof err);
    CHECK(rc == 0, "extracting twice works");

    // ---- unsafe archives
    const char *evil[] = {"evil_dotdot.zip", "evil_abs.zip", "evil_mid.zip", "evil_link.zip", "evil_linkdots.zip"};
    for (const char *name : evil) {
        std::string d = std::string(work) + "/" + name + ".out";
        rc = rs_unzip(F(fx, name).c_str(), d.c_str(), nullptr, nullptr, err, sizeof err);
        CHECK(rc != 0, (std::string("rejects ") + name).c_str());
    }
    CHECK(!exists(std::string(work) + "/evil.txt") && !exists("/abs.txt") && !exists(std::string(work) + "/b.txt"), "nothing written outside the destination");

    // ---- broken archives
    rc = rs_unzip(F(fx, "trunc.zip").c_str(), (std::string(work) + "/trunc").c_str(), nullptr, nullptr, err, sizeof err);
    CHECK(rc != 0, "truncated zip rejected");
    std::printf("  message: %s\n", err);
    rc = rs_unzip(F(fx, "corrupt.zip").c_str(), (std::string(work) + "/corrupt").c_str(), nullptr, nullptr, err, sizeof err);
    CHECK(rc != 0, "corrupted data rejected");
    std::printf("  message: %s\n", err);
    rc = rs_unzip(F(fx, "notzip.bin").c_str(), (std::string(work) + "/notzip").c_str(), nullptr, nullptr, err, sizeof err);
    CHECK(rc != 0, "non-zip rejected");
    rc = rs_unzip("/nonexistent.zip", (std::string(work) + "/none").c_str(), nullptr, nullptr, err, sizeof err);
    CHECK(rc != 0, "missing file rejected");

    // ---- Mach-O
    rs_macho_info mi;
    rs_macho_inspect(F(fx, "arm_enc.macho").c_str(), &mi);
    CHECK(mi.valid && mi.has_arm64 && mi.encrypted && !mi.is_dylib && mi.has_signature, "encrypted arm64 detected");
    rs_macho_inspect(F(fx, "arm_plain.macho").c_str(), &mi);
    CHECK(mi.valid && mi.has_arm64 && !mi.encrypted, "decrypted arm64 detected");
    rs_macho_inspect(F(fx, "arm_dylib.macho").c_str(), &mi);
    CHECK(mi.valid && mi.is_dylib && !mi.has_signature, "dylib detected");
    rs_macho_inspect(F(fx, "x86.macho").c_str(), &mi);
    CHECK(mi.valid && !mi.has_arm64, "x86_64-only has no arm64");
    rs_macho_inspect(F(fx, "fat.macho").c_str(), &mi);
    CHECK(mi.valid && mi.has_arm64 && !mi.encrypted && mi.has_signature, "fat file: arm64 slice picked");
    rs_macho_inspect(F(fx, "text.macho").c_str(), &mi);
    CHECK(!mi.valid, "script is not a Mach-O");
    rs_macho_inspect("/nonexistent", &mi);
    CHECK(!mi.valid, "missing file is not a Mach-O");

    // ---- entitlements
    char *x = rs_read_entitlements_xml(F(fx, "arm_plain.macho").c_str());
    CHECK(x && std::strstr(x, "get-task-allow") && std::strstr(x, "ABCDE12345"), "entitlements read from thin file");
    rs_free(x);
    x = rs_read_entitlements_xml(F(fx, "fat.macho").c_str());
    CHECK(x && std::strstr(x, "ABCDE12345"), "entitlements read from the arm64 slice of a fat file");
    rs_free(x);
    CHECK(rs_read_entitlements_xml(F(fx, "x86.macho").c_str()) == nullptr, "no entitlements -> NULL");
    CHECK(rs_read_entitlements_xml(F(fx, "text.macho").c_str()) == nullptr, "non-Mach-O -> NULL");

    std::printf("\n%s (%d failures)\n", failures ? "FAILED" : "ALL PASSED", failures);
    return failures ? 1 : 0;
}
