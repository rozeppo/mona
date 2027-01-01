// Updates from GitHub releases (update.m): check the latest release of the repository in MonaHomepage,
// download its Mona.pkg, verify the SHA-256 GitHub publishes for it, and run the installer.
#pragma once
#import <Foundation/Foundation.h>

typedef NS_ENUM(int, MonaUpdateState) {
    MonaUpdateIdle, MonaUpdateChecking, MonaUpdateCurrent, MonaUpdateAvailable,
    MonaUpdateDownloading, MonaUpdateInstalling, MonaUpdateFailed
};
extern NSString *const MonaUpdateChanged;          // posted on the main queue whenever the state changes

NSString *mona_update_repo(void);                  // "owner/name" from MonaHomepage, nil: this build does not update itself
NSString *mona_update_current(void);               // this build's version, e.g. "1.3.0"
MonaUpdateState mona_update_state(void);
NSString *mona_update_latest(void);                // the latest release's version, once checked
NSString *mona_update_error(void);                 // why it failed, in the user's language
NSString *mona_update_notes(void);                 // the latest release's "what's new" points in the user's language, one per line; nil if none
double mona_update_progress(void);                 // 0..1 while downloading
void mona_update_check(void);                      // ask GitHub (async)
double mona_update_checked_at(void);               // when the last check ended (CFAbsoluteTime), 0: never
void mona_update_install(void);                    // download, verify, install (macOS asks for the password)
void mona_update_schedule(void);                   // check now and then every 12 hours (menu bar app)
int mona_version_cmp(NSString *a, NSString *b);    // -1, 0, 1 by numeric parts: "1.10" > "1.9"
NSString *mona_update_sha256(NSString *path);      // hex digest of a file, nil if unreadable
