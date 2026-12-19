// Multitool launcher: runs an imported app inside this process (JIT-less).
// Adapted from LiveContainer's LCBootstrap.m (AGPL-3.0), see ../NOTICE.md.
// Single guest only, no tweaks, no app groups, no extensions, no 32-bit.

#import "LiveContainer/FoundationPrivate.h"
#import "LiveContainer/LCMachOUtils.h"
#import "LiveContainer/LCSharedUtils.h"
#import "LiveContainer/utils.h"
#import "LiveContainer/Tweaks/Tweaks.h"
#import "RSLauncher.h"

#include <mach/mach.h>
#include <mach-o/dyld.h>
#include <mach-o/dyld_images.h>
#include <objc/runtime.h>
#include <dlfcn.h>
#include <signal.h>
#include <sys/mman.h>
#include <stdlib.h>
#include "litehook/src/litehook.h"

extern char **environ;
static int (*appMain)(int, char**, char**);

static NSUserDefaults *lcUserDefaults;
static NSUserDefaults *lcSharedDefaults;
static NSBundle *lcMainBundle;
static NSString *lcGuestAppId;
static NSDictionary *guestAppInfo;

// What LiveContainer's hooks ask the host about (see utils.h, NSUserDefaults(LiveContainer)).
@implementation NSUserDefaults(LiveContainer)
+ (instancetype)lcUserDefaults { return lcUserDefaults; }
+ (instancetype)lcSharedDefaults { return lcSharedDefaults ?: lcUserDefaults; }
+ (NSString *)lcAppGroupPath { return nil; }
+ (NSString *)lcAppUrlScheme { return @"multitool"; }
+ (NSBundle *)lcMainBundle { return lcMainBundle; }
+ (NSDictionary *)guestAppInfo { return guestAppInfo ?: @{}; }
+ (NSDictionary *)guestContainerInfo { return @{}; }
+ (bool)isLiveProcess { return false; }
+ (bool)isSharedApp { return false; }
+ (NSString*)lcGuestAppId { return lcGuestAppId; }
+ (bool)isSideStore { return false; }
+ (bool)sideStoreExist { return false; }
+ (NSString*)lcLaunchURL { return nil; }
@end

void overwriteMainCFBundle(void) {
    // Overwrite CFBundleGetMainBundle
    uint32_t *pc = (uint32_t *)CFBundleGetMainBundle;
    void **mainBundleAddr = 0;
    
#if !TARGET_OS_SIMULATOR
    if(@available(iOS 27.0, *)) {
        // at least in iOS 27.0 db1, the logic is inversed and the __mainBundle is right after the first tbz instruction
        while (true) {
            bool isTbz = ((*pc) & 0x7F000000) == 0x36000000;
            if (isTbz) {
                // adrp <- pc-1
                // tbz <- pc
                // ldr  <- addr
                mainBundleAddr = (void **)aarch64_emulate_adrp_ldr(*(pc-1), *(uint32_t *)(pc+1), (uint64_t)(pc-1));
                break;
            }
            ++pc;
        }
    } else {
#endif
        while (true) {
            uint64_t addr = aarch64_get_tbnz_jump_address(*pc, (uint64_t)pc);
            if (addr) {
                // adrp <- pc-1
                // tbnz <- pc
                // ...
                // ldr  <- addr
                mainBundleAddr = (void **)aarch64_emulate_adrp_ldr(*(pc-1), *(uint32_t *)addr, (uint64_t)(pc-1));
                break;
            }
            ++pc;
        }
#if !TARGET_OS_SIMULATOR
    }
#endif
    assert(mainBundleAddr != NULL);
    *mainBundleAddr = (__bridge void *)NSBundle.mainBundle._cfBundle;
}

void overwriteMainNSBundle(NSBundle *newBundle) {
    // Overwrite NSBundle.mainBundle
    // iOS 16: x19 is _MergedGlobals
    // iOS 17: x19 is _MergedGlobals+4

    NSString *oldPath = NSBundle.mainBundle.executablePath;
    uint32_t *mainBundleImpl = (uint32_t *)method_getImplementation(class_getClassMethod(NSBundle.class, @selector(mainBundle)));
    for (int i = 0; i < 20; i++) {
        void **_MergedGlobals = (void **)aarch64_emulate_adrp_add(mainBundleImpl[i], mainBundleImpl[i+1], (uint64_t)&mainBundleImpl[i]);
        if (!_MergedGlobals) continue;

        // In iOS 17, adrp+add gives _MergedGlobals+4, so it uses ldur instruction instead of ldr
        if ((mainBundleImpl[i+4] & 0xFF000000) == 0xF8000000) {
            uint64_t ptr = (uint64_t)_MergedGlobals - 4;
            _MergedGlobals = (void **)ptr;
        }

        for (int mgIdx = 0; mgIdx < 20; mgIdx++) {
            if (_MergedGlobals[mgIdx] == (__bridge void *)NSBundle.mainBundle) {
                _MergedGlobals[mgIdx] = (__bridge void *)newBundle;
                break;
            }
        }
    }

    assert(![NSBundle.mainBundle.executablePath isEqualToString:oldPath]);
}

typedef struct {
    void *gap_0x0[2];                  // 0x00, 0x08
    char *mainExecutablePath_old;      // 0x10
    void *gap_0x18;                    // 0x18
    char *mainExecutablePath_18_4;     // 0x20
    size_t mainExecutablePathLen_27_0; // 0x28
} DyldConfig;
typedef struct {
    void *gap_0x0;
    DyldConfig *dyldConfig;
} DyldAPI;

int hook__NSGetExecutablePath_overwriteExecPath(DyldAPI* dyldApiInstancePtr, char* newPath, uint32_t* bufsize) {
    assert(dyldApiInstancePtr != 0);
    DyldConfig* dyldConfig = dyldApiInstancePtr->dyldConfig;
    assert(dyldConfig != 0);
    
    char** mainExecutablePathPtr = 0;
    // mainExecutablePath is at 0x10 for iOS 15~18.3.2, 0x20 for iOS 18.4+
    if(dyldConfig->mainExecutablePath_old != 0 && dyldConfig->mainExecutablePath_old[0] == '/') {
        mainExecutablePathPtr = &(dyldConfig->mainExecutablePath_old);
    } else if (dyldConfig->mainExecutablePath_18_4 != 0 && dyldConfig->mainExecutablePath_18_4[0] == '/') {
        mainExecutablePathPtr = &(dyldConfig->mainExecutablePath_18_4);
    } else {
        assert(mainExecutablePathPtr != 0);
    }

    kern_return_t ret = builtin_vm_protect(mach_task_self(), (mach_vm_address_t)dyldConfig, sizeof(dyldConfig), false, PROT_READ | PROT_WRITE);
    if(ret != KERN_SUCCESS) {
        assert(os_tpro_is_supported());
        os_thread_self_restrict_tpro_to_rw();
    }
    *mainExecutablePathPtr = newPath;
    
    // in iOS 27, the length is also cached, it's at +0x28
    if(@available(iOS 27.0, *)) {
        dyldConfig->mainExecutablePathLen_27_0 = strlen(newPath);
    }
    
    if(ret != KERN_SUCCESS) {
        os_thread_self_restrict_tpro_to_ro();
    }

    return 0;
}

void overwriteExecPath(const char *newExecPath) {
    // dyld4 stores executable path in a different place (iOS 15.0 +)
    // https://github.com/apple-oss-distributions/dyld/blob/ce1cc2088ef390df1c48a1648075bbd51c5bbc6a/dyld/DyldAPIs.cpp#L802
    int (*orig__NSGetExecutablePath)(void* dyldPtr, char* buf, uint32_t* bufsize);
    performHookDyldApi("_NSGetExecutablePath", 2, (void**)&orig__NSGetExecutablePath, hook__NSGetExecutablePath_overwriteExecPath);
    _NSGetExecutablePath((char*)newExecPath, NULL);
    // put the original function back
    performHookDyldApi("_NSGetExecutablePath", 2, (void**)&orig__NSGetExecutablePath, orig__NSGetExecutablePath);
}

static void *getAppEntryPoint(void *handle) {
    uint32_t entryoff = 0;
    const struct mach_header_64 *header = (struct mach_header_64 *)getGuestAppHeader();
    uint8_t *imageHeaderPtr = (uint8_t*)header + sizeof(struct mach_header_64);
    struct load_command *command = (struct load_command *)imageHeaderPtr;
    for(int i = 0; i < header->ncmds; ++i) {
        if(command->cmd == LC_MAIN) {
            struct entry_point_command ucmd = *(struct entry_point_command *)imageHeaderPtr;
            entryoff = ucmd.entryoff;
            break;
        }
        imageHeaderPtr += command->cmdsize;
        command = (struct load_command *)imageHeaderPtr;
    }
    assert(entryoff > 0);
    return (void *)header + entryoff;
}

NSString *const RSGuestRequestKey = @"RSGuestRequest";
NSString *const RSGuestErrorKey = @"RSGuestError";
static NSString *const RSGuestStageKey = @"RSGuestStage";

// Breadcrumbs: if the app crashes the whole process, the next Multitool start can still say how far it got.
static void stage(NSString *what) {
    [NSUserDefaults.standardUserDefaults setObject:[NSString stringWithFormat:@"%@ (%@)", what, [NSDate date]] forKey:RSGuestStageKey];
    [NSUserDefaults.standardUserDefaults synchronize];
}

static NSString *runGuest(NSDictionary *request, int argc, char *_Nullable *_Nonnull argv) {
    NSString *bundlePath = request[@"bundlePath"];
    NSString *homePath = request[@"homePath"];
    if (bundlePath.length == 0 || homePath.length == 0) return @"The launch request was incomplete.";

    NSFileManager *fm = NSFileManager.defaultManager;
    if (![fm fileExistsAtPath:bundlePath]) return @"The app's files are missing. Remove it and import it again.";

    stage(@"1 reading the bundle");
    NSBundle *appBundle = [[NSBundle alloc] initWithPathForMainBundle:bundlePath];
    if (!appBundle) return @"iOS could not read the app's bundle.";
    if (!appBundle.executablePath) return @"The app's executable was not found.";

    lcGuestAppId = appBundle.bundleIdentifier;

    // Home and tmp: keep the guest's data in its own folder, tmp stays in our real tmp.
    for (NSString *dir in @[@"Library/Caches", @"Library/Preferences", @"Library/Cookies", @"Documents", @"SystemData", @"tmp"]) {
        [fm createDirectoryAtPath:[homePath stringByAppendingPathComponent:dir] withIntermediateDirectories:YES attributes:nil error:nil];
    }
    setenv("CFFIXED_USER_HOME", homePath.UTF8String, 1);
    setenv("HOME", homePath.UTF8String, 1);

    stage(@"2 setting up paths");
    const char **path = _CFGetProcessPath();
    const char *oldPath = *path;
    const char *appExecPath = strdup(appBundle.executablePath.fileSystemRepresentation);
    *path = appExecPath;
    overwriteExecPath(appExecPath);

    stage(@"3 replacing the main bundle");
    overwriteMainNSBundle(appBundle);
    overwriteMainCFBundle();

    NSMutableArray<NSString *> *objcArgv = NSProcessInfo.processInfo.arguments.mutableCopy;
    objcArgv[0] = appBundle.executablePath;
    [NSProcessInfo.processInfo performSelector:@selector(setArguments:) withObject:objcArgv];
    NSProcessInfo.processInfo.processName = appBundle.infoDictionary[@"CFBundleExecutable"];
    *_CFGetProgname() = NSProcessInfo.processInfo.processName.UTF8String;
    Class swiftNSProcessInfo = NSClassFromString(@"_NSSwiftProcessInfo");
    if (swiftNSProcessInfo) {
        SEL selector = @selector(arguments);
        method_setImplementation(class_getInstanceMethod(swiftNSProcessInfo, selector), class_getMethodImplementation(NSProcessInfo.class, selector));
    }

    stage(@"4 hooking preferences");
    // Per-app preferences, then keep the app from replacing our exception handler.
    NUDGuestHooksInit();
    litehook_rebind_symbol(LITEHOOK_REBIND_GLOBAL, NSSetUncaughtExceptionHandler, hook_do_nothing, nil);
    stage(@"5 hooking dyld");
    DyldHooksInit(false, false, 0);

    stage(@"6 loading the app executable");
    // Preload the executable (it was turned into a dylib at import time).
    appMainImageIndex = _dyld_image_count();
    __block void *appHandle = 0;
    void (^dlopenBlock)(void) = ^{ appHandle = dlopen_nolock(appExecPath, RTLD_LAZY | RTLD_GLOBAL | RTLD_FIRST); };
    BOOL is27up = NO;
    if (@available(iOS 27, *)) { is27up = YES; }
    if (is27up && [request[@"segCountMismatch"] boolValue]) bypass_linkedit_checks(dlopenBlock);
    else dlopenBlock();
    appExecutableHandle = appHandle;
    const char *dlerr = dlerror();
    if (!appHandle || (uint64_t)appHandle > 0xf00000000000) {
        *path = oldPath;
        return dlerr ? @(dlerr) : @"dlopen failed for an unknown reason.";
    }

    stage(@"7 loading the app bundle");
    [NSUserDefaults performSelector:@selector(initialize)];

    NSError *error = nil;
    if (![appBundle loadAndReturnError:&error]) {
        *path = oldPath;
        return error.localizedDescription ?: @"Loading the app's bundle failed.";
    }

    appMain = getAppEntryPoint(appHandle);
    if (!appMain) {
        *path = oldPath;
        return @"Could not find the app's main function.";
    }

    stage(@"8 starting the app main()");
    argv[0] = (char *)appExecPath;
    int ret = appMain(argc, argv, environ);
    return [NSString stringWithFormat:@"The app returned from main with code %d.", ret];
}

// Runs before any Multitool UI. If a launch was requested, this becomes the guest and (normally) never returns.
void RSLauncherRunGuestIfRequested(int argc, char *_Nullable *_Nonnull argv) {
    lcMainBundle = NSBundle.mainBundle;
    lcUserDefaults = NSUserDefaults.standardUserDefaults;
    lcSharedDefaults = lcUserDefaults;
    setenv("RS_HOME_PATH", getenv("HOME") ?: "", 0);

    NSDictionary *request = [lcUserDefaults dictionaryForKey:RSGuestRequestKey];
    if (!request) return;
    [lcUserDefaults removeObjectForKey:RSGuestRequestKey];
    [lcUserDefaults synchronize];

    // A request older than a minute is stale (for example the restart never happened).
    NSDate *when = request[@"date"];
    if ([when isKindOfClass:NSDate.class] && -[when timeIntervalSinceNow] > 60) return;

    [NSFileManager.defaultManager createDirectoryAtPath:@(getenv("TMPDIR") ?: "/tmp") withIntermediateDirectories:YES attributes:nil error:nil];

    NSString *error = runGuest(request, argc, argv);
    if (error) {
        [lcUserDefaults setObject:error forKey:RSGuestErrorKey];
        [lcUserDefaults synchronize];
    }
}

// Asks iOS to start Multitool again, then ends this process so the new one runs the guest.
@interface LSApplicationWorkspace_RS : NSObject
+ (instancetype)defaultWorkspace;
- (BOOL)openApplicationWithBundleIdentifier:(NSString *)bundleId configuration:(id)configuration completionHandler:(void (^)(BOOL success, NSError *error))handler;
@end

void RSLauncherRestartIntoRequest(NSDictionary *request) {
    NSMutableDictionary *r = [request mutableCopy];
    r[@"date"] = [NSDate date];
    [NSUserDefaults.standardUserDefaults setObject:r forKey:RSGuestRequestKey];
    [NSUserDefaults.standardUserDefaults removeObjectForKey:RSGuestErrorKey];
    [NSUserDefaults.standardUserDefaults synchronize];

    void (^done)(BOOL) = ^(BOOL success) {
        __asm__ __volatile__ ("mov x0, #31\nmov x16, #26\nsvc #0x80");   // ptrace(PT_DENY_ATTACH), as LiveContainer does
        raise(SIGKILL);
    };
    Class cfg = objc_lookUpClass("_LSOpenConfiguration");
    id configuration = cfg ? [[cfg alloc] init] : nil;
    Class wsClass = objc_lookUpClass("LSApplicationWorkspace");
    id workspace = [wsClass performSelector:@selector(defaultWorkspace)];
    NSString *bid = NSBundle.mainBundle.bundleIdentifier;
    for (int i = 0; i < 2; i++) {
        [(LSApplicationWorkspace_RS *)workspace openApplicationWithBundleIdentifier:bid configuration:configuration completionHandler:^(BOOL success, NSError *error) { done(success); }];
    }
}

NSString *RSLauncherTakeError(void) {
    NSString *e = [NSUserDefaults.standardUserDefaults stringForKey:RSGuestErrorKey];
    if (e) [NSUserDefaults.standardUserDefaults removeObjectForKey:RSGuestErrorKey];
    return e;
}

NSString *RSLauncherLastStage(void) {
    return [NSUserDefaults.standardUserDefaults stringForKey:RSGuestStageKey];
}
