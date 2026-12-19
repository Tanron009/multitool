#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
/// Call first thing in main. If a launch was requested, runs that app in this process.
void RSLauncherRunGuestIfRequested(int argc, char *_Nullable *_Nonnull argv);
/// Stores the request and restarts Multitool; the new process then becomes the app.
void RSLauncherRestartIntoRequest(NSDictionary *request);
/// The last launch error, if the previous attempt failed before the app started (cleared on read).
NSString *_Nullable RSLauncherTakeError(void);
/// How far the last launch got before the process ended (for debugging crashes).
NSString *_Nullable RSLauncherLastStage(void);
NS_ASSUME_NONNULL_END
