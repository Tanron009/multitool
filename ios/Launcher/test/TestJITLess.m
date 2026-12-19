// From LiveContainer's TestJITLess (AGPL-3.0). Changed only to use #import instead of @import,
// because it is compiled with plain clang in build-ipa.sh without modules.
#import <Foundation/Foundation.h>
#include <stdlib.h>

__attribute__((constructor))
static void TestJITLessConstructor(void) {
    NSLog(@"JIT-less test succeed");
    setenv("LC_JITLESS_TEST_LOADED", "1", 1);
}
