// Menu bar UI for Mona: status, input level, source / channel / mix / gain /
// limiter pickers, on/off switch and quit. Russian or English,
// following the system language. The audio engine (main.c) is driven by a
// 200 ms timer on the main thread.
#import <AppKit/AppKit.h>
#include <signal.h>
#include "mona.h"

static BOOL gRU;
static NSString *L(NSString *ru, NSString *en) { return gRU ? ru : en; }

static NSString *StateText(NSString *s) {
    if ([s isEqual:@"running"])        return L(@"Работает — голос идёт", @"Running");
    if ([s isEqual:@"running-silent"]) return L(@"Нет сигнала с карты", @"No signal from the interface");
    if ([s isEqual:@"idle"])           return L(@"Готова — ждёт микрофон", @"Ready — waiting for an app");
    if ([s isEqual:@"disabled"])       return L(@"Выключена", @"Off");
    if ([s isEqual:@"source-missing"]) return L(@"Карта не подключена", @"Interface not connected");
    if ([s isEqual:@"driver-missing"]) return L(@"Драйвер не загружен", @"Driver not loaded");
    if ([s isEqual:@"error"])          return L(@"Ошибка запуска", @"Could not start");
    if ([s isEqual:@"stopped"])        return L(@"Остановлена", @"Stopped");
    return s;
}

static NSString *LevelText(float db) {
    if (db <= -199) return L(@"Уровень: —", @"Level: —");
    int segs = (int)lroundf((db + 60.0f) / 6.0f);          // -60..0 dB -> 0..10
    if (segs < 0) segs = 0; if (segs > 10) segs = 10;
    NSMutableString *bar = [NSMutableString string];
    for (int i = 0; i < 10; i++) [bar appendString:i < segs ? @"▮" : @"▯"];
    if (db < -60) return [NSString stringWithFormat:@"%@ %@  < −60 dB", L(@"Уровень:", @"Level:"), bar];
    return [NSString stringWithFormat:@"%@ %@  %.0f dB", L(@"Уровень:", @"Level:"), bar, db];
}

@interface MonaController : NSObject <NSApplicationDelegate, NSMenuDelegate>
@property (strong) NSStatusItem *item;
@property (strong) NSMenu *menu;
@property (strong) NSMenuItem *stateItem, *levelItem;
@property (strong) NSTimer *timer;
@property (strong) dispatch_source_t sigterm;
@end

@implementation MonaController

- (void)applicationDidFinishLaunching:(NSNotification *)n {
    (void)n;
    mona_ui_poll();

    self.item = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
    NSImage *img = [NSImage imageNamed:@"MonaTemplate"];
    img.template = YES;
    self.item.button.image = img;
    self.menu = [NSMenu new];
    self.menu.delegate = self;
    self.menu.autoenablesItems = NO;
    self.item.menu = self.menu;
    [self rebuildMenu];

    self.timer = [NSTimer timerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *t) {
        (void)t; mona_ui_poll(); [self refresh];
    }];
    [[NSRunLoop mainRunLoop] addTimer:self.timer forMode:NSRunLoopCommonModes];   // keeps ticking while the menu is open

    // Logout or the bridge stopping: just leave.
    signal(SIGTERM, SIG_IGN);
    self.sigterm = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(self.sigterm, ^{ exit(1); });
    dispatch_resume(self.sigterm);

    [self refresh];
}

// ------------------------------------------------------------------ menu

- (NSMenuItem *)add:(NSMenu *)m title:(NSString *)t action:(SEL)a tag:(NSInteger)tag checked:(BOOL)on {
    NSMenuItem *it = [m addItemWithTitle:t action:a keyEquivalent:@""];
    it.target = self; it.tag = tag;
    it.state = on ? NSControlStateValueOn : NSControlStateValueOff;
    if (!a) it.enabled = NO;
    return it;
}

- (NSMenuItem *)submenu:(NSMenu *)m title:(NSString *)t {
    NSMenuItem *it = [m addItemWithTitle:t action:nil keyEquivalent:@""];
    it.submenu = [NSMenu new];
    it.submenu.autoenablesItems = NO;
    return it;
}

- (void)rebuildMenu {
    NSMenu *m = self.menu;
    [m removeAllItems];
    self.stateItem = [self add:m title:@"Mona" action:nil tag:0 checked:NO];
    self.levelItem = [self add:m title:LevelText(-200) action:nil tag:0 checked:NO];
    [m addItem:[NSMenuItem separatorItem]];

    // Source
    NSString *curUID = [NSString stringWithUTF8String:mona_source_uid()];
    mona_input ins[32]; int n = mona_list_inputs(ins, 32);
    NSMenuItem *src = [self submenu:m title:[NSString stringWithFormat:@"%@: %@", L(@"Источник", @"Input"),
                                             [NSString stringWithUTF8String:mona_device()].length
                                                 ? [NSString stringWithUTF8String:mona_device()] : L(@"не выбран", @"none")]];
    int curChannels = 0;
    for (int i = 0; i < n; i++) {
        NSString *uid = [NSString stringWithUTF8String:ins[i].uid];
        BOOL cur = [uid isEqual:curUID];
        if (cur) curChannels = ins[i].channels;
        NSString *t = [NSString stringWithFormat:@"%@  (%d %@)", [NSString stringWithUTF8String:ins[i].name], ins[i].channels,
                       ins[i].channels == 1 ? L(@"канал", @"channel") : L(@"кан.", @"channels")];
        NSMenuItem *it = [self add:src.submenu title:t action:ins[i].float32 ? @selector(pickSource:) : nil tag:i checked:cur];
        it.representedObject = uid;
    }
    if (n == 0) [self add:src.submenu title:L(@"Нет входных устройств", @"No input devices") action:nil tag:0 checked:NO];

    // Channel and mix (only when the source has more than one channel)
    if (curChannels > 1) {
        NSMenuItem *chm = [self submenu:m title:[NSString stringWithFormat:@"%@: %d", L(@"Канал", @"Channel"), mona_channel()]];
        NSMenuItem *mix = [self submenu:m title:[NSString stringWithFormat:@"%@: %@", L(@"Смешать с", @"Mix with"),
                                                  mona_mix_channel() ? [NSString stringWithFormat:@"%d", mona_mix_channel()] : L(@"нет", @"off")]];
        [self add:mix.submenu title:L(@"Нет", @"Off") action:@selector(pickMix:) tag:0 checked:mona_mix_channel() == 0];
        [mix.submenu addItem:[NSMenuItem separatorItem]];
        for (int c = 1; c <= curChannels && c <= 64; c++) {
            char cn[128]; mona_input_channel_name(curUID.UTF8String, c, cn, sizeof cn);
            NSString *t = cn[0] ? [NSString stringWithFormat:@"%d — %@", c, [NSString stringWithUTF8String:cn]] : [NSString stringWithFormat:@"%d", c];
            [self add:chm.submenu title:t action:@selector(pickChannel:) tag:c checked:mona_channel() == c];
            if (c != mona_channel())
                [self add:mix.submenu title:t action:@selector(pickMix:) tag:c checked:mona_mix_channel() == c];
        }
    }

    // Gain and limiter
    NSMenuItem *gain = [self submenu:m title:[NSString stringWithFormat:@"%@: %+.0f dB", L(@"Усиление", @"Gain"), mona_gain()]];
    for (int db = -6; db <= 30; db += 6)
        [self add:gain.submenu title:[NSString stringWithFormat:@"%+d dB", db] action:@selector(pickGain:) tag:db
          checked:lround(mona_gain()) == db];
    [self add:m title:L(@"Лимитер (защита от перегруза)", @"Limiter (prevents clipping)") action:@selector(toggleLimiter:)
          tag:0 checked:mona_limiter()];

    [m addItem:[NSMenuItem separatorItem]];
    [self add:m title:L(@"Включена", @"Enabled") action:@selector(toggle:) tag:0 checked:mona_enabled()];
    [m addItem:[NSMenuItem separatorItem]];
    NSString *home = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"MonaHomepage"];
    if (home.length) [self add:m title:L(@"Сайт и помощь", @"Website & help") action:@selector(openHome:) tag:0 checked:NO];
    NSMenuItem *q = [self add:m title:L(@"Выйти", @"Quit") action:@selector(quit:) tag:0 checked:NO];
    q.keyEquivalent = @"q";
    [self refresh];
}

- (void)refresh {
    NSString *text = StateText([NSString stringWithUTF8String:mona_state()]);
    self.stateItem.title = [@"Mona — " stringByAppendingString:text];
    self.levelItem.title = LevelText(mona_level_db());
    self.levelItem.hidden = ![[NSString stringWithUTF8String:mona_state()] hasPrefix:@"running"];
    self.item.button.appearsDisabled = !mona_enabled();
    self.item.button.toolTip = self.stateItem.title;
}

- (void)menuNeedsUpdate:(NSMenu *)menu { if (menu == self.menu) [self rebuildMenu]; }

// ------------------------------------------------------------------ actions

- (void)pickSource:(NSMenuItem *)it  { mona_set_source([it.representedObject UTF8String]); [self rebuildMenu]; }
- (void)pickChannel:(NSMenuItem *)it { mona_set_channel((int)it.tag); [self rebuildMenu]; }
- (void)pickMix:(NSMenuItem *)it     { mona_set_mix((int)it.tag); [self rebuildMenu]; }
- (void)pickGain:(NSMenuItem *)it    { mona_set_gain((double)it.tag); [self rebuildMenu]; }
- (void)toggleLimiter:(id)s          { (void)s; mona_set_limiter(!mona_limiter()); [self rebuildMenu]; }
- (void)toggle:(id)s                 { (void)s; mona_set_enabled(!mona_enabled()); [self rebuildMenu]; }
- (void)openHome:(id)s {
    (void)s;
    NSString *home = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"MonaHomepage"];
    if (home.length) [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:home]];
}


- (void)quit:(id)sender {
    (void)sender;
    exit(0);   // exit code 0 tells the bridge (our parent) to stop as well; launchd does not restart it
}

@end

static void DetectLanguage(void) {
    NSString *lang = [NSLocale preferredLanguages].firstObject ?: @"en";
    gRU = [lang hasPrefix:@"ru"] || [lang hasPrefix:@"uk"] || [lang hasPrefix:@"be"] || [lang hasPrefix:@"kk"];
}

int mona_menubar_main(void) {
    @autoreleasepool {
        DetectLanguage();
        // One instance only (login agent + manual launch from Launchpad).
        NSString *bid = [[NSBundle mainBundle] bundleIdentifier] ?: @"com.github.mona.bridge";
        for (NSRunningApplication *a in [NSRunningApplication runningApplicationsWithBundleIdentifier:bid])
            if (a.processIdentifier != getpid()) return 3;   // another menu bar instance is running

        NSApplication *app = [NSApplication sharedApplication];
        app.activationPolicy = NSApplicationActivationPolicyAccessory;
        MonaController *c = [MonaController new];
        app.delegate = c;
        [app run];
    }
    return 0;
}

// Debug: print the menu as text (used by tests; no window server interaction needed).
static void DumpMenu(NSMenu *m, int depth) {
    for (NSMenuItem *it in m.itemArray) {
        if (it.isSeparatorItem) { printf("%*s----\n", depth * 2, ""); continue; }
        if (it.hidden) continue;
        printf("%*s%s%s%s\n", depth * 2, "", it.state == NSControlStateValueOn ? "[x] " : "",
               it.title.UTF8String, it.enabled ? "" : "  (disabled)");
        if (it.submenu) DumpMenu(it.submenu, depth + 1);
    }
}

int mona_menu_dump(const char *lang) {
    @autoreleasepool {
        DetectLanguage();
        if (lang) gRU = !strncmp(lang, "ru", 2);
        [NSApplication sharedApplication];
        MonaController *c = [MonaController new];
        mona_ui_poll();
        c.menu = [NSMenu new];
        c.menu.autoenablesItems = NO;
        [c rebuildMenu];
        DumpMenu(c.menu, 0);
    }
    return 0;
}
