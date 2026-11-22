// Posts Darwin notifications from the shell: ./notify <name> [<name> ...].
// Used to drive LensLock's /debug.* notifications (iOS ships no notifyutil).
#import <Foundation/Foundation.h>
#import <notify.h>

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc < 2) {
            fprintf(stderr, "usage: notify <name> [<name> ...]\n");
            return 2;
        }
        for (int i = 1; i < argc; i++) {
            uint32_t status = notify_post(argv[i]);
            // notify_post hands the message to notifyd asynchronously; give it
            // a moment before exiting so the message is not lost with the process.
            usleep(250000);
            printf("%s: %u\n", argv[i], status);
            if (status != NOTIFY_STATUS_OK) {
                return 1;
            }
        }
    }
    return 0;
}
