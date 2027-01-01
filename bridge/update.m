// Updates from GitHub releases, see update.h.
// Trust: the release is read over HTTPS from the repository this build names (MonaHomepage, set by CI);
// the package must match the SHA-256 that GitHub reports for that asset (or the release's SHA256SUMS.txt).
// Installing runs Apple's installer as root through the standard password dialog; the package's own
// preinstall stops Mona and its postinstall starts the new one, so nothing here restarts anything.
#import "update.h"
#import <AppKit/AppKit.h>
#import <CommonCrypto/CommonDigest.h>
#include <spawn.h>
#include <fcntl.h>
#include <sys/wait.h>

NSString *const MonaUpdateChanged = @"MonaUpdateChanged";

static MonaUpdateState gState;
static NSString *gLatest, *gError, *gPkgURL, *gPkgSHA, *gSumsURL, *gNotes;
static double gProgress;
static volatile int gInstallDone;                                   // installer exited 0 (the CLI waits for it)

static NSString *U(NSString *ru, NSString *en) {
    static int ru_ = -1;
    if (ru_ < 0) { NSString *l = [NSLocale preferredLanguages].firstObject ?: @"en"; ru_ = [l hasPrefix:@"ru"] || [l hasPrefix:@"uk"] || [l hasPrefix:@"be"] || [l hasPrefix:@"kk"]; }
    return ru_ ? ru : en;
}
static double gCheckedAt;
double mona_update_checked_at(void) { return gCheckedAt; }
static void set(MonaUpdateState s, NSString *err) {
    dispatch_async(dispatch_get_main_queue(), ^{
        gState = s; if (s == MonaUpdateFailed) gError = err;
        if (s == MonaUpdateCurrent || s == MonaUpdateAvailable || s == MonaUpdateFailed) gCheckedAt = CFAbsoluteTimeGetCurrent();
        [[NSNotificationCenter defaultCenter] postNotificationName:MonaUpdateChanged object:nil];
    });
}

NSString *mona_update_repo(void) {
    const char *t = getenv("MONA_UPDATE_REPO");                         // tests
    NSString *home = t ? [NSString stringWithFormat:@"https://github.com/%s", t] : [[NSBundle mainBundle] objectForInfoDictionaryKey:@"MonaHomepage"];
    NSURL *u = home.length ? [NSURL URLWithString:home] : nil;
    if (![u.host isEqualToString:@"github.com"]) return nil;
    NSArray *p = [u.path componentsSeparatedByString:@"/"];            // "", owner, name
    return p.count >= 3 && [p[1] length] && [p[2] length] ? [NSString stringWithFormat:@"%@/%@", p[1], p[2]] : nil;
}
NSString *mona_update_current(void) {
    const char *t = getenv("MONA_UPDATE_CURRENT");                      // tests
    return t ? @(t) : [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"0";
}
MonaUpdateState mona_update_state(void) { return gState; }
NSString *mona_update_latest(void) { return gLatest; }
NSString *mona_update_notes(void) { return gNotes; }
// The release text (.github/RELEASE_NOTES.md) has a Russian and an English part, each "**What's new…**" then "- " points:
// the points of the user's language, or of the first part when that one is missing.
static NSString *NotesOf(NSString *body) {
    if (![body isKindOfClass:NSString.class]) return nil;
    BOOL ru = [U(@"ru", @"en") isEqual:@"ru"];
    NSMutableArray *first = [NSMutableArray array], *mine = [NSMutableArray array], *cur = nil;
    for (NSString *raw in [body componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        NSString *l = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if ([l hasPrefix:@"**"]) {
            BOOL isRu = [l rangeOfString:@"Что нового"].location != NSNotFound, isEn = [l rangeOfString:@"What's new"].location != NSNotFound;
            cur = (ru ? isRu : isEn) ? mine : (!first.count && (isRu || isEn)) ? first : nil;
            continue;
        }
        if (cur && [l hasPrefix:@"- "]) [cur addObject:[l substringFromIndex:2]];
    }
    NSArray *r = mine.count ? mine : first;
    return r.count ? [r componentsJoinedByString:@"\n"] : nil;
}
NSString *mona_update_error(void) { return gError; }
double mona_update_progress(void) { return gProgress; }

int mona_version_cmp(NSString *a, NSString *b) {
    NSArray *x = [a componentsSeparatedByString:@"."], *y = [b componentsSeparatedByString:@"."];
    for (NSUInteger i = 0; i < MAX(x.count, y.count); i++) {
        NSInteger p = i < x.count ? [x[i] integerValue] : 0, q = i < y.count ? [y[i] integerValue] : 0;
        if (p != q) return p < q ? -1 : 1;
    }
    return 0;
}
NSString *mona_update_sha256(NSString *path) {
    NSInputStream *in = [NSInputStream inputStreamWithFileAtPath:path]; if (!in) return nil;
    [in open]; if (in.streamStatus != NSStreamStatusOpen) return nil;
    CC_SHA256_CTX c; CC_SHA256_Init(&c);
    uint8_t buf[65536]; NSInteger n;
    while ((n = [in read:buf maxLength:sizeof buf]) > 0) CC_SHA256_Update(&c, buf, (CC_LONG)n);
    [in close]; if (n < 0) return nil;
    unsigned char d[CC_SHA256_DIGEST_LENGTH]; CC_SHA256_Final(d, &c);
    NSMutableString *s = [NSMutableString string]; for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [s appendFormat:@"%02x", d[i]];
    return s;
}

static NSMutableURLRequest *Req(NSString *url) {
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url] cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:30];
    [r setValue:@"application/vnd.github+json" forHTTPHeaderField:@"Accept"];
    [r setValue:@"Mona-updater" forHTTPHeaderField:@"User-Agent"];      // GitHub wants one; nothing about the user
    return r;
}
static NSString *ApiURL(NSString *repo) {
    const char *t = getenv("MONA_UPDATE_API");                          // tests: a local JSON file or server
    return t ? @(t) : [NSString stringWithFormat:@"https://api.github.com/repos/%@/releases/latest", repo];
}

// The API allows 60 requests an hour per address, shared by everyone behind it (a provider, a VPN, an office).
// Without it: github.com/<repo>/releases/latest redirects to .../releases/tag/vX.Y.Z, and the release's files sit
// at .../releases/download/vX.Y.Z/<name>. The package is then checked against the release's SHA256SUMS.txt, as
// when the API gives no digest; only "what's new" is missing.
static NSString *PageURL(NSString *repo) {
    const char *t = getenv("MONA_UPDATE_PAGE");                         // tests
    return t ? @(t) : [NSString stringWithFormat:@"https://github.com/%@/releases/latest", repo];
}
static void CheckByPage(NSString *repo) {
    NSMutableURLRequest *q = Req(PageURL(repo)); q.HTTPMethod = @"HEAD"; [q setValue:@"text/html" forHTTPHeaderField:@"Accept"];
    [[[NSURLSession sharedSession] dataTaskWithRequest:q completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        (void)d;
        NSString *path = r.URL.path ?: @"";                             // after the redirect: /<repo>/releases/tag/<tag>
        NSRange m = [path rangeOfString:@"/releases/tag/"];
        NSString *tag = m.location != NSNotFound ? [path substringFromIndex:NSMaxRange(m)].stringByRemovingPercentEncoding : nil;
        if (e || !tag.length || [tag containsString:@"/"]) {
            set(MonaUpdateFailed, e ? U(@"Нет связи с GitHub", @"Can't reach GitHub") : U(@"GitHub не отдал выпуск", @"No release on GitHub")); return;
        }
        NSString *v = [tag hasPrefix:@"v"] ? [tag substringFromIndex:1] : tag;
        NSString *base = [NSString stringWithFormat:@"https://github.com/%@/releases/download/%@/", repo, tag];
        dispatch_async(dispatch_get_main_queue(), ^{
            gLatest = v; gPkgURL = [base stringByAppendingString:@"Mona.pkg"]; gPkgSHA = nil; gSumsURL = [base stringByAppendingString:@"SHA256SUMS.txt"]; gNotes = nil;
            set(mona_version_cmp(v, mona_update_current()) > 0 ? MonaUpdateAvailable : MonaUpdateCurrent, nil);
        });
    }] resume];
}

void mona_update_check(void) {
    NSString *repo = mona_update_repo();
    if (!repo || gState == MonaUpdateChecking || gState == MonaUpdateDownloading || gState == MonaUpdateInstalling) return;
    set(MonaUpdateChecking, nil);
    [[[NSURLSession sharedSession] dataTaskWithRequest:Req(ApiURL(repo)) completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        NSInteger code = [r isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)r).statusCode : 200;
        NSDictionary *j = d && code == 200 ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
        if (![j isKindOfClass:NSDictionary.class] || ![j[@"tag_name"] isKindOfClass:NSString.class]) {
            if (e) { set(MonaUpdateFailed, U(@"Нет связи с GitHub", @"Can't reach GitHub")); return; }
            CheckByPage(repo);                                          // the API refused (its 60 an hour per address): the web page
            return;
        }
        NSString *tag = j[@"tag_name"], *v = [tag hasPrefix:@"v"] ? [tag substringFromIndex:1] : tag, *pkg = nil, *sha = nil, *sums = nil;
        for (NSDictionary *a in j[@"assets"]) {
            if (![a isKindOfClass:NSDictionary.class]) continue;
            if ([a[@"name"] isEqual:@"Mona.pkg"]) {
                pkg = a[@"browser_download_url"];
                id dg = a[@"digest"]; if ([dg isKindOfClass:NSString.class] && [dg hasPrefix:@"sha256:"]) sha = [[dg substringFromIndex:7] lowercaseString];
            }
            if ([a[@"name"] isEqual:@"SHA256SUMS.txt"]) sums = a[@"browser_download_url"];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            gLatest = v; gPkgURL = pkg; gPkgSHA = sha; gSumsURL = sums; gNotes = NotesOf(j[@"body"]);
            set(pkg && (sha || sums) && mona_version_cmp(v, mona_update_current()) > 0 ? MonaUpdateAvailable : MonaUpdateCurrent, nil);
        });
    }] resume];
}

@interface MonaUpdateDL : NSObject <NSURLSessionDownloadDelegate>
@property (copy) NSString *want;   // expected sha256, or nil to read it from SHA256SUMS.txt
@end
static MonaUpdateDL *gDL;

// The package's preinstall boots Mona's launchd job out, and launchd then kills the job's whole process group:
// an installer started from here as a plain child would die halfway. So osascript (the password dialog, then
// installer as root) runs in its own session; this process only waits for it and reports a cancel or a failure.
static void RunInstaller(NSString *pkg) {
    set(MonaUpdateInstalling, nil);
    const char *dry = getenv("MONA_UPDATE_DRYRUN");
    NSString *cmd = dry ? [NSString stringWithFormat:@"/bin/sh -c \"sleep 3; echo %@ > %@.ok\"", @"verified", pkg]
                        : [NSString stringWithFormat:@"/usr/sbin/installer -pkg '%@' -target /", pkg];   // pkg: our own temp path, no quotes in it
    NSString *src = dry ? [NSString stringWithFormat:@"do shell script \"%@\"", [cmd stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""]]
                        : [NSString stringWithFormat:@"do shell script \"%@\" with administrator privileges", cmd];
    int err[2]; if (pipe(err)) { set(MonaUpdateFailed, U(@"Установка не удалась", @"Installation failed")); return; }
    posix_spawn_file_actions_t fa; posix_spawn_file_actions_init(&fa);
    posix_spawn_file_actions_adddup2(&fa, err[1], 2); posix_spawn_file_actions_addclose(&fa, err[0]);
    posix_spawn_file_actions_addopen(&fa, 1, "/dev/null", O_WRONLY, 0);
    posix_spawnattr_t at; posix_spawnattr_init(&at); posix_spawnattr_setflags(&at, POSIX_SPAWN_SETSID);
    char *argv[] = { "/usr/bin/osascript", "-e", (char *)src.UTF8String, NULL };
    pid_t pid; extern char **environ;
    int rc = posix_spawn(&pid, argv[0], &fa, &at, argv, environ);
    posix_spawn_file_actions_destroy(&fa); posix_spawnattr_destroy(&at); close(err[1]);
    if (rc) { close(err[0]); set(MonaUpdateFailed, U(@"Установка не удалась", @"Installation failed")); return; }
    int efd = err[0];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSData *d = [[[NSFileHandle alloc] initWithFileDescriptor:efd closeOnDealloc:YES] readDataToEndOfFile];
        int st = 0; waitpid(pid, &st, 0);
        NSString *msg = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] ?: @"";
        if (WIFEXITED(st) && WEXITSTATUS(st) == 0) {                   // installed; the new Mona replaces this one
            if (dry) printf("update: verified %s, installer stand-in finished (dry run)\n", pkg.UTF8String);
            gInstallDone = 1; return;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if ([msg containsString:@"-128"]) gState = MonaUpdateAvailable;   // password dialog cancelled: the button stays
            else { gState = MonaUpdateFailed; gError = U(@"Установка не удалась", @"Installation failed"); fprintf(stderr, "update: %s", msg.UTF8String); }
            [[NSNotificationCenter defaultCenter] postNotificationName:MonaUpdateChanged object:nil];
        });
    });
}

@implementation MonaUpdateDL
- (void)URLSession:(NSURLSession *)s downloadTask:(NSURLSessionDownloadTask *)t didWriteData:(int64_t)w totalBytesWritten:(int64_t)tw totalBytesExpectedToWrite:(int64_t)te {
    (void)s; (void)t; (void)w;
    double p = te > 0 ? (double)tw / te : 0;
    if (p - gProgress > 0.02 || p >= 1) dispatch_async(dispatch_get_main_queue(), ^{ gProgress = p; [[NSNotificationCenter defaultCenter] postNotificationName:MonaUpdateChanged object:nil]; });
}
- (void)URLSession:(NSURLSession *)s downloadTask:(NSURLSessionDownloadTask *)t didFinishDownloadingToURL:(NSURL *)loc {
    (void)s;
    NSInteger code = [t.response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)t.response).statusCode : 200;
    if (code != 200) { set(MonaUpdateFailed, U(@"Не удалось скачать обновление", @"Couldn't download the update")); return; }
    NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:@"Mona-update"];
    [[NSFileManager defaultManager] removeItemAtPath:dir error:nil];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions: @0700} error:nil];
    NSString *pkg = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"Mona-%@.pkg", [gLatest stringByReplacingOccurrencesOfString:@"/" withString:@"_"]]];
    if (![[NSFileManager defaultManager] moveItemAtURL:loc toURL:[NSURL fileURLWithPath:pkg] error:nil]) { set(MonaUpdateFailed, U(@"Не удалось сохранить обновление", @"Couldn't save the update")); return; }
    NSString *got = mona_update_sha256(pkg), *want = self.want;
    if (!want && gSumsURL) {                                            // no digest in the API: the release's own sums file
        NSData *d = [NSData dataWithContentsOfURL:[NSURL URLWithString:gSumsURL]];
        for (NSString *line in [[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] componentsSeparatedByString:@"\n"]) {
            NSArray *f = [line componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            if (f.count >= 2 && [f.lastObject hasSuffix:@"Mona.pkg"]) want = [f.firstObject lowercaseString];
        }
    }
    if (!got || !want || ![got isEqualToString:want]) {
        [[NSFileManager defaultManager] removeItemAtPath:pkg error:nil];
        set(MonaUpdateFailed, U(@"Файл обновления не прошёл проверку", @"The update file failed verification")); return;
    }
    RunInstaller(pkg);
}
- (void)URLSession:(NSURLSession *)s task:(NSURLSessionTask *)t didCompleteWithError:(NSError *)e {
    (void)s; (void)t;
    if (e) set(MonaUpdateFailed, U(@"Не удалось скачать обновление", @"Couldn't download the update"));
}
@end

void mona_update_install(void) {
    if (gState != MonaUpdateAvailable || !gPkgURL) return;
    gProgress = 0; set(MonaUpdateDownloading, nil);
    gDL = [MonaUpdateDL new]; gDL.want = gPkgSHA;
    NSURLSession *s = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration delegate:gDL delegateQueue:nil];
    NSMutableURLRequest *r = Req(gPkgURL); [r setValue:@"application/octet-stream" forHTTPHeaderField:@"Accept"];
    [[s downloadTaskWithRequest:r] resume];
    [s finishTasksAndInvalidate];
}

void mona_update_schedule(void) {
    if (!mona_update_repo()) return;
    static dispatch_source_t timer;
    timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC), 12 * 3600 * NSEC_PER_SEC, 60 * NSEC_PER_SEC);
    dispatch_source_set_event_handler(timer, ^{ if (gState != MonaUpdateAvailable) mona_update_check(); });
    dispatch_resume(timer);
}

// `mona update [--check]`: the same steps from the terminal (and for tests): check, then download, verify and install.
int mona_update_cli(int argc, char **argv) {
    @autoreleasepool {
        BOOL onlyCheck = argc > 2 && !strcmp(argv[2], "--check");
        if (!mona_update_repo()) { printf("update: this build has no GitHub homepage, it does not update itself\n"); return 2; }
        __block int rc = -1;
        [[NSNotificationCenter defaultCenter] addObserverForName:MonaUpdateChanged object:nil queue:nil usingBlock:^(NSNotification *n) {
            (void)n;
            switch (gState) {
            case MonaUpdateCurrent: printf("update: %s is the latest (%s)\n", mona_update_current().UTF8String, gLatest.UTF8String); rc = 0; break;
            case MonaUpdateAvailable:
                printf("update: %s available (this is %s)\n", gLatest.UTF8String, mona_update_current().UTF8String);
                if (onlyCheck) rc = 0; else mona_update_install();
                break;
            case MonaUpdateInstalling: break;                          // waits below for installer to finish
            case MonaUpdateFailed: printf("update: failed: %s\n", gError.UTF8String); rc = 1; break;
            default: break;
            }
        }];
        mona_update_check();
        while (rc < 0 && !(gState == MonaUpdateInstalling && gInstallDone)) [[NSRunLoop mainRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
        return rc < 0 ? 0 : rc;
    }
}
