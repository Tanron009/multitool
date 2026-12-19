#ifndef RSAppTools_h
#define RSAppTools_h

// Small, dependency-free helpers for the App Importer tool. Plain C interface so Swift can call it directly.
// Implementation: RSAppTools.cpp (needs only zlib and the C++ standard library, so it is tested on a normal computer).

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Called while unzipping with a value from 0 to 1.
typedef void (*rs_progress_cb)(double fraction, void *context);

/// Unpacks a .zip / .ipa into destDir (created if needed).
/// Refuses paths that would land outside destDir, checks every file's CRC, keeps the executable bit.
/// Returns 0 on success; otherwise a non-zero code and a readable message in err.
int rs_unzip(const char *zipPath, const char *destDir, rs_progress_cb progress, void *context,
             char *err, size_t errLen);

typedef struct {
    int valid;          // 1 if the file is a Mach-O (thin or fat) we could read
    int has_arm64;      // 1 if there is a 64-bit ARM slice (what an iPhone runs)
    int encrypted;      // 1 if the arm64 slice is still FairPlay-encrypted (an App Store download that was not decrypted)
    int is_dylib;       // 1 if the file type is a dynamic library, 0 for an ordinary executable
    int has_signature;  // 1 if the slice carries a code signature
} rs_macho_info;

/// Reads basic facts about an executable. Always fills out; check out->valid.
void rs_macho_inspect(const char *path, rs_macho_info *out);

/// Returns the entitlements (XML plist text) embedded in the executable's code signature,
/// or NULL if there are none. Free the result with rs_free.
char *rs_read_entitlements_xml(const char *path);

void rs_free(void *p);

#ifdef __cplusplus
}
#endif

#endif
