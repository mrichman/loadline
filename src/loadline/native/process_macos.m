/* macOS process actions that need AppKit. */
#import <Cocoa/Cocoa.h>

/* Asks a GUI app to quit the way the Dock's Quit does (an Apple Event), so it
 * can offer to save documents. Returns 1 when asked, 0 when the process is
 * not an app (the caller then sends SIGTERM), -1 when the app refused. */
int ll_app_terminate(int pid) {
  @autoreleasepool {
    NSRunningApplication *app =
        [NSRunningApplication runningApplicationWithProcessIdentifier:(pid_t)pid];
    if (!app || app.activationPolicy == NSApplicationActivationPolicyProhibited) return 0;
    return [app terminate] ? 1 : -1;
  }
}

/* Opens a Finder window with the file selected. */
void ll_reveal(const char *path) {
  @autoreleasepool {
    NSURL *url = [NSURL fileURLWithPath:[NSString stringWithUTF8String:path]];
    [[NSWorkspace sharedWorkspace] activateFileViewerSelectingURLs:@[ url ]];
  }
}
