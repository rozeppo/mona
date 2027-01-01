// Menu bar UI for Mona: status, input level, microphone (device, channel, gain,
// limiter, noise gate), mute (global ⌃⌥M), per-app sound into Mona Mono / Mona Stereo
// and per-app output, oscilloscope, on/off switch and quit. Russian or English,
// following the system language. The audio engine (main.c) is driven by a
// 200 ms timer on the main thread.
#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#include <signal.h>
#include <fcntl.h>
#include <sys/file.h>
#include "mona.h"
#import "update.h"
#include "meters.h"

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

// The microphone's level in the menu, laid out as the app volume rows below it (icon, name, a bar in the
// slider's place, the value in its column): what Mona's microphone sends right now (the voice plus the apps
// sent to it), 30 times a second from the shared meters, with a peak mark that holds 1.5 s.
@interface MonaLevelRow : NSView
@end
@implementation MonaLevelRow { NSTimer *_t; NSTextField *_val, *_name, *_sub; float _db, _hold; double _holdAt; NSString *_subKey; }
- (instancetype)init {
    if (!(self = [super initWithFrame:NSMakeRect(0, 0, 320, 30)])) return nil;
    self.autoresizingMask = NSViewWidthSizable; _db = _hold = -120;
    NSImageView *iv = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:@"mic.fill" accessibilityDescription:nil]];
    iv.frame = NSMakeRect(20, 7, 16, 16); iv.contentTintColor = NSColor.secondaryLabelColor; [self addSubview:iv];
    _name = [NSTextField labelWithString:L(@"Микрофон", @"Microphone")]; _name.font = [NSFont menuFontOfSize:13];
    _name.frame = NSMakeRect(42, 6, 108, 17); [self addSubview:_name];
    _sub = [NSTextField labelWithString:@""]; _sub.font = [NSFont systemFontOfSize:10]; _sub.textColor = NSColor.secondaryLabelColor;   // "+ the apps sent to it"
    _sub.lineBreakMode = NSLineBreakByTruncatingTail; _sub.frame = NSMakeRect(42, 2, 110, 13); _sub.hidden = YES; [self addSubview:_sub];
    _val = [NSTextField labelWithString:@"—"]; _val.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium];
    _val.alignment = NSTextAlignmentRight; _val.textColor = NSColor.secondaryLabelColor; _val.frame = NSMakeRect(232, 7, 56, 15); [self addSubview:_val];
    self.toolTip = L(@"Что сейчас отправляет микрофон Mona: твой голос и программы, которые в него транслируются (TO MIC)", @"What Mona's microphone sends now: your voice and the apps sent to it (TO MIC)");
    [self tick];
    return self;
}
- (void)fit {}
- (void)viewDidMoveToWindow {
    [_t invalidate]; _t = nil;
    if (!self.window) return;
    __weak MonaLevelRow *w = self;
    _t = [NSTimer timerWithTimeInterval:1.0 / 30 repeats:YES block:^(NSTimer *x) { (void)x; [w tick]; }];
    [[NSRunLoop mainRunLoop] addTimer:_t forMode:NSRunLoopCommonModes];           // menus track in their own mode
    [self tick];
}
- (void)tick {
    if (self.window) mm_ui_alive();       // the open menu shows live levels: the bridge runs the mic for it, as for the settings window
    const mona_meters *mm = mm_open_reader(); uint64_t ns = mm_now();
    float lin = -1;
    if (mm && ns - mm->mix_t < 400000000ull) lin = mm->mix_pk;
    else if (mm && ns - mm->t < 400000000ull) lin = mm->out_pk;
    float db = lin < 0 ? -120 : lin > 1e-6f ? 20 * log10f(lin) : -120;
    double now = CFAbsoluteTimeGetCurrent();
    if (db >= _hold || now - _holdAt > 1.5) { _hold = db; _holdAt = now; }
    NSString *v = lin < 0 ? @"—" : db < -60 ? @"−∞ dB" : [[NSString stringWithFormat:@"%.0f dB", db] stringByReplacingOccurrencesOfString:@"-" withString:@"−"];
    if (![_val.stringValue isEqual:v]) _val.stringValue = v;
    if (fabsf(db - _db) > 0.2f) { _db = db; [self setNeedsDisplay:YES]; }
    // Apps going into the microphone now (their mixes write meter slots 0..MAX_APPS-1): named under "Microphone"
    NSMutableOrderedSet<NSString *> *apps = [NSMutableOrderedSet orderedSet];
    if (mm) for (int i = 0; i < 12 && i < MM_ENTRIES; i++) { const mm_entry *e = &mm->e[i]; if (e->bundle[0] && ns - e->t < 1000000000ull) [apps addObject:@(e->bundle)]; }
    NSString *key = [apps.array componentsJoinedByString:@","];
    if (![key isEqual:_subKey]) {
        _subKey = key;
        NSString *sub = nil;
        if (apps.count == 1) {
            NSURL *u = [[NSWorkspace sharedWorkspace] URLForApplicationWithBundleIdentifier:apps.firstObject];
            NSString *n = u ? [[NSFileManager defaultManager] displayNameAtPath:u.path] : apps.firstObject;
            sub = [@"+ " stringByAppendingString:[n stringByDeletingPathExtension]];
        } else if (apps.count > 1) {
            unsigned long c = apps.count, m10 = c % 10, m100 = c % 100;
            NSString *w = m10 == 1 && m100 != 11 ? @"приложение" : m10 >= 2 && m10 <= 4 && (m100 < 12 || m100 > 14) ? @"приложения" : @"приложений";
            sub = gRU ? [NSString stringWithFormat:@"+ %lu %@", c, w] : [NSString stringWithFormat:@"+ %lu apps", c];
        }
        _sub.stringValue = sub ?: @""; _sub.hidden = !sub;
        _name.frame = sub ? NSMakeRect(42, 13, 108, 16) : NSMakeRect(42, 6, 108, 17);   // two lines when apps go in
    }
}
static CGFloat LevelX(float db, CGFloat x0, CGFloat w) { return x0 + w * (CGFloat)fminf(fmaxf((db + 60) / 60, 0), 1); }
- (void)drawRect:(NSRect)r {
    (void)r;
    CGFloat x0 = 154 + 2, w = 84, h = 4, y = 15 - h / 2;                // the slider track's place and height
    [[NSColor colorWithWhite:1 alpha:0.18] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x0, y, w, h) xRadius:2 yRadius:2] fill];
    CGFloat xe = LevelX(_db, x0, w);
    if (xe > x0 + 0.5) {                                                 // green to −12, amber to −3, red above
        NSBezierPath *clip = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x0, y, xe - x0, h) xRadius:2 yRadius:2];
        [NSGraphicsContext saveGraphicsState]; [clip addClip];
        [NSColor.systemGreenColor setFill]; NSRectFill(NSMakeRect(x0, y, LevelX(-12, x0, w) - x0, h));
        [NSColor.systemYellowColor setFill]; NSRectFill(NSMakeRect(LevelX(-12, x0, w), y, LevelX(-3, x0, w) - LevelX(-12, x0, w), h));
        [NSColor.systemRedColor setFill]; NSRectFill(NSMakeRect(LevelX(-3, x0, w), y, x0 + w - LevelX(-3, x0, w), h));
        [NSGraphicsContext restoreGraphicsState];
    }
    if (_hold > -60) {                                                   // peak hold
        CGFloat xh = LevelX(_hold, x0, w);
        [(_hold > -3 ? NSColor.systemRedColor : [NSColor colorWithWhite:1 alpha:0.85]) setFill];
        NSRectFill(NSMakeRect(round(xh) - 1, y - 2, 1.5, h + 4));
    }
}
@end

// A menu row that keeps the menu open when clicked (a normal NSMenuItem always closes it).
// It draws its NSMenuItem - title, check mark, indentation, key equivalent, highlight - the
// way a standard row looks, and sends the item's action on mouse up.
@interface MonaItemView : NSView
@end

// One app's volume on the Mac's output, inside the menu: icon, name, slider (0-200 %), value, mute.
// Writes the app's vol / mute keys in chains.conf (the bridge taps the app when it is not at 100 %).
@interface MonaVolumeRow : NSView
@property (readonly) NSString *bundle;
- (instancetype)initWithBundle:(NSString *)b name:(NSString *)n icon:(NSImage *)icon;
@end
// Volume track: filled white up to 100 %, blue from 100 % up to the knob (boost), grey beyond the knob.
@interface MonaVolumeCell : NSSliderCell
@end
@implementation MonaVolumeCell
- (void)drawBarInside:(NSRect)r flipped:(BOOL)flipped {
    (void)flipped;
    CGFloat h = 4, y = NSMidY(r) - h / 2;
    NSRect bar = NSMakeRect(r.origin.x, y, r.size.width, h);
    double span = self.maxValue - self.minValue;
    CGFloat xv = r.origin.x + r.size.width * (CGFloat)((self.doubleValue - self.minValue) / span);
    CGFloat x1 = r.origin.x + r.size.width * (CGFloat)((1.0 - self.minValue) / span);
    BOOL on = self.enabled;
    [[NSColor colorWithWhite:1 alpha:0.18] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:bar xRadius:2 yRadius:2] fill];
    NSRect white = NSMakeRect(r.origin.x, y, MIN(xv, x1) - r.origin.x, h);
    if (white.size.width > 0) { [[NSColor colorWithWhite:1 alpha:on ? 0.92 : 0.35] setFill]; [[NSBezierPath bezierPathWithRoundedRect:white xRadius:2 yRadius:2] fill]; }
    if (xv > x1) {
        NSRect blue = NSMakeRect(x1, y, xv - x1, h);
        [(on ? NSColor.systemBlueColor : [NSColor.systemBlueColor colorWithAlphaComponent:0.35]) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:blue xRadius:2 yRadius:2] fill];
    }
    [[NSColor colorWithWhite:1 alpha:0.5] setFill];                         // 100 % mark
    NSRectFill(NSMakeRect(round(x1) - 0.5, y - 3, 1, h + 6));
}
@end

@implementation MonaVolumeRow { NSSlider *_slider; NSTextField *_val; NSButton *_mute; double _lastSave; }
static void EditApp(NSString *bundle, void (^change)(chain_params *p)) {
    chain_file f; mona_chains_load(&f);
    chain_params *p = chain_find(&f, bundle.UTF8String, true);
    if (p) { change(p); mona_chains_save(&f); }
}
- (instancetype)initWithBundle:(NSString *)b name:(NSString *)n icon:(NSImage *)icon {
    if (!(self = [super initWithFrame:NSMakeRect(0, 0, 320, 30)])) return nil;
    _bundle = [b copy];
    self.autoresizingMask = NSViewWidthSizable;
    chain_file f; mona_chains_load(&f);
    chain_params *cp = chain_find(&f, b.UTF8String, false), d; if (!cp) { chain_defaults(&d); cp = &d; }
    NSImageView *iv = [NSImageView imageViewWithImage:icon ?: [NSImage imageWithSystemSymbolName:@"app" accessibilityDescription:nil]];
    iv.frame = NSMakeRect(20, 7, 16, 16); iv.imageScaling = NSImageScaleProportionallyUpOrDown; [self addSubview:iv];
    NSTextField *t = [NSTextField labelWithString:n]; t.font = [NSFont menuFontOfSize:13]; t.lineBreakMode = NSLineBreakByTruncatingTail;
    t.frame = NSMakeRect(42, 6, 108, 17); [self addSubview:t];
    _slider = [[NSSlider alloc] initWithFrame:NSMakeRect(154, 5, 88, 20)];
    _slider.cell = [MonaVolumeCell new];
    _slider.minValue = 0; _slider.maxValue = 2; _slider.doubleValue = cp->vol;
    _slider.target = self; _slider.action = @selector(moved:);
    _slider.continuous = YES; _slider.controlSize = NSControlSizeSmall;
    [self addSubview:_slider];
    _val = [NSTextField labelWithString:@""]; _val.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium];
    _val.alignment = NSTextAlignmentRight; _val.textColor = NSColor.secondaryLabelColor; _val.frame = NSMakeRect(244, 7, 38, 15); [self addSubview:_val];
    _mute = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"speaker.wave.2.fill" accessibilityDescription:@"Mute"] target:self action:@selector(toggleMute:)];
    _mute.bordered = NO; _mute.frame = NSMakeRect(288, 5, 22, 20); [_mute setButtonType:NSButtonTypeToggle];
    _mute.state = cp->mute > 0.5f ? NSControlStateValueOn : NSControlStateValueOff;
    [self addSubview:_mute];
    self.toolTip = [NSString stringWithFormat:L(@"Громкость %@ в колонках или наушниках Мака (100 %% — как играет сама программа). Двойной клик по ползунку — 100 %%", @"%@ volume on the Mac's output (100 %% = as the app plays). Double-click the slider: 100 %%"), n];
    [self show];
    return self;
}
- (void)show {
    BOOL m = _mute.state == NSControlStateValueOn;
    _val.stringValue = m ? L(@"выкл", @"off") : [NSString stringWithFormat:@"%.0f%%", _slider.doubleValue * 100];
    _mute.image = [NSImage imageWithSystemSymbolName:m ? @"speaker.slash.fill" : _slider.doubleValue < 0.5 ? @"speaker.wave.1.fill" : @"speaker.wave.2.fill" accessibilityDescription:@"Mute"];
    _mute.contentTintColor = m ? NSColor.systemRedColor : NSColor.secondaryLabelColor;
    _slider.enabled = !m;
}
- (void)moved:(NSSlider *)sl {
    double v = sl.doubleValue;
    if (fabs(v - 1) < 0.04) { v = 1; sl.doubleValue = 1; }                  // snaps to 100 %
    NSEvent *e = NSApp.currentEvent;
    if (e.type == NSEventTypeLeftMouseDown && e.clickCount == 2) { v = 1; sl.doubleValue = 1; }
    [self show];
    double now = CACurrentMediaTime();
    BOOL up = e.type == NSEventTypeLeftMouseUp;
    if (up || now - _lastSave > 0.05) { _lastSave = now; float fv = (float)v; EditApp(_bundle, ^(chain_params *p) { p->vol = fv; }); }
}
- (void)toggleMute:(NSButton *)b {
    BOOL m = b.state == NSControlStateValueOn;
    EditApp(_bundle, ^(chain_params *p) { p->mute = m ? 1 : 0; });
    [self show];
}
@end
@implementation MonaItemView {
    NSTrackingArea *_ta;
    BOOL _hover;
}
+ (CGFloat)rowHeight { return 24; }   // same as a standard row
- (NSDictionary *)attrs:(BOOL)hi {
    NSMenuItem *it = self.enclosingMenuItem;
    NSColor *c = !it.enabled ? NSColor.disabledControlTextColor : hi ? NSColor.selectedMenuItemTextColor : NSColor.labelColor;
    return @{ NSFontAttributeName: [NSFont menuFontOfSize:0], NSForegroundColorAttributeName: c };
}
- (NSString *)keyText {
    NSMenuItem *it = self.enclosingMenuItem;
    if (!it.keyEquivalent.length) return nil;
    NSEventModifierFlags f = it.keyEquivalentModifierMask;
    return [NSString stringWithFormat:@"%@%@%@%@%@", f & NSEventModifierFlagControl ? @"⌃" : @"", f & NSEventModifierFlagOption ? @"⌥" : @"",
            f & NSEventModifierFlagShift ? @"⇧" : @"", f & NSEventModifierFlagCommand ? @"⌘" : @"", it.keyEquivalent.uppercaseString];
}
- (CGFloat)wantedWidth {
    NSMenuItem *it = self.enclosingMenuItem;
    CGFloat w = 28 + it.indentationLevel * 10 + [it.title sizeWithAttributes:[self attrs:NO]].width + 24;
    NSString *k = [self keyText];
    if (k) w += [k sizeWithAttributes:[self attrs:NO]].width + 24;
    return ceil(w);
}
- (void)fit { NSRect f = self.frame; f.size.width = MAX(f.size.width, [self wantedWidth]); f.size.height = [MonaItemView rowHeight]; self.frame = f; }
- (void)viewDidMoveToWindow { [super viewDidMoveToWindow]; _hover = NO; [self setNeedsDisplay:YES]; }
- (void)updateTrackingAreas {
    if (_ta) [self removeTrackingArea:_ta];
    _ta = [[NSTrackingArea alloc] initWithRect:self.bounds options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect owner:self userInfo:nil];
    [self addTrackingArea:_ta];
    [super updateTrackingAreas];
}
- (void)mouseEntered:(NSEvent *)e { (void)e; _hover = YES; [self setNeedsDisplay:YES]; }
- (void)mouseExited:(NSEvent *)e  { (void)e; _hover = NO;  [self setNeedsDisplay:YES]; }
- (void)mouseUp:(NSEvent *)e {
    (void)e;
    NSMenuItem *it = self.enclosingMenuItem;
    if (!it.enabled || !it.action) return;
    [NSApp sendAction:it.action to:it.target from:it];
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)r {
    (void)r;
    NSMenuItem *it = self.enclosingMenuItem;
    BOOL hi = it.enabled && (_hover || it.highlighted);
    NSRect b = self.bounds;
    if (hi) {
        [NSColor.selectedContentBackgroundColor setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 5, 0) xRadius:5 yRadius:5] fill];
    }
    NSDictionary *a = [self attrs:hi];
    CGFloat x = 28 + it.indentationLevel * 10, th = [@"Ag" sizeWithAttributes:a].height, y = floor((b.size.height - th) / 2);
    if (it.state == NSControlStateValueOn) [@"✓" drawAtPoint:NSMakePoint(11, y) withAttributes:a];
    [it.title drawAtPoint:NSMakePoint(x, y) withAttributes:a];
    NSString *k = [self keyText];
    if (k) {
        NSMutableDictionary *ka = [a mutableCopy];
        if (!hi) ka[NSForegroundColorAttributeName] = NSColor.secondaryLabelColor;
        [k drawAtPoint:NSMakePoint(b.size.width - 16 - [k sizeWithAttributes:ka].width, y) withAttributes:ka];
    }
}
@end

@interface MonaController : NSObject <NSApplicationDelegate, NSMenuDelegate>
@property (strong) NSStatusItem *item;
@property (strong) NSMenu *menu;
@property (strong) NSMenuItem *stateItem, *levelItem;
@property (strong) NSTimer *timer;
@property (strong) dispatch_source_t sigterm;
@property (strong) NSImage *icon, *mutedIcon;
@property (strong) NSMenuItem *recItem;
@property BOOL updateAsked;                 // the user pressed "Check for updates": say so when it is the latest
@end

// Global ⌃⌥M toggles "Mute voice" from any app (Carbon hot keys need no Accessibility permission).
static OSStatus HotKey(EventHandlerCallRef h, EventRef e, void *ctx) {
    (void)h; (void)e;
    MonaController *c = (__bridge MonaController *)ctx;
    dispatch_async(dispatch_get_main_queue(), ^{ [c performSelector:@selector(toggleMute:) withObject:nil]; });
    return noErr;
}

// The menu bar icon with a slash through it.
static NSImage *Slashed(NSImage *base) {
    NSImage *img = [NSImage imageWithSize:base.size flipped:NO drawingHandler:^BOOL(NSRect r) {
        [base drawInRect:r];
        NSBezierPath *p = [NSBezierPath bezierPath];
        [p moveToPoint:NSMakePoint(NSMinX(r) + 1.5, NSMinY(r) + 1.5)];
        [p lineToPoint:NSMakePoint(NSMaxX(r) - 1.5, NSMaxY(r) - 1.5)];
        [[NSColor blackColor] setStroke];
        p.lineWidth = 1.6; p.lineCapStyle = NSLineCapStyleRound;
        [p stroke];
        return YES;
    }];
    img.template = YES;
    return img;
}

// The menu bar icon with a blue dot in its top-right corner: a new version is out. A coloured dot cannot be part of
// a template image, so the icon is drawn in the menu bar's own text colour at draw time (light and dark bars alike).
static NSImage *Dotted(NSImage *base) {
    NSImage *img = [NSImage imageWithSize:base.size flipped:NO drawingHandler:^BOOL(NSRect r) {
        NSImage *tinted = [NSImage imageWithSize:r.size flipped:NO drawingHandler:^BOOL(NSRect q) {
            [base drawInRect:q];
            [NSColor.labelColor set]; NSRectFillUsingOperation(q, NSCompositingOperationSourceIn);
            return YES;
        }];
        [tinted drawInRect:r];
        CGFloat d = round(r.size.height * 0.36);
        NSRect dot = NSMakeRect(NSMaxX(r) - d, NSMaxY(r) - d, d, d);
        [[NSColor clearColor] set];
        NSRectFillUsingOperation(NSInsetRect(dot, -1.2, -1.2), NSCompositingOperationClear);   // a gap around the dot
        [NSColor.systemBlueColor setFill]; [[NSBezierPath bezierPathWithOvalInRect:dot] fill];
        return YES;
    }];
    img.template = NO;
    return img;
}

@implementation MonaController

- (void)applicationDidFinishLaunching:(NSNotification *)n {
    (void)n;
    mona_ui_poll();

    self.item = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
    NSImage *img = [NSImage imageNamed:@"MonaTemplate"];
    img.template = YES;
    self.icon = img; self.mutedIcon = Slashed(img);
    self.item.button.image = img;

    EventTypeSpec ev = { kEventClassKeyboard, kEventHotKeyPressed };
    InstallApplicationEventHandler(HotKey, 1, &ev, (__bridge void *)self, NULL);
    EventHotKeyRef ref; EventHotKeyID hid = { 'MONA', 1 };
    RegisterEventHotKey(kVK_ANSI_M, controlKey | optionKey, hid, GetApplicationEventTarget(), 0, &ref);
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
    [[NSDistributedNotificationCenter defaultCenter] addObserverForName:@"com.github.mona.open" object:nil queue:[NSOperationQueue mainQueue]
                                                            usingBlock:^(NSNotification *n) { (void)n; mona_show_settings("voice"); }];   // Mona opened from Launchpad

    [[NSNotificationCenter defaultCenter] addObserverForName:MonaUpdateChanged object:nil queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(NSNotification *n) { (void)n; [self rebuildMenu]; }];
    mona_update_schedule();                                             // GitHub releases: soon after start, then twice a day

    [self refresh];
}

// ------------------------------------------------------------------ menu

- (NSMenuItem *)add:(NSMenu *)m title:(NSString *)t action:(SEL)a tag:(NSInteger)tag checked:(BOOL)on {
    NSMenuItem *it = [m addItemWithTitle:t action:a keyEquivalent:@""];
    it.target = self; it.tag = tag;
    it.state = on ? NSControlStateValueOn : NSControlStateValueOff;
    if (!a) it.enabled = NO;
    // Settings keep the menu open; items that open a window or quit close it as usual.
    if (a && a != @selector(openSettings:) && a != @selector(quit:) && a != @selector(installUpdate:)) {
        MonaItemView *v = [[MonaItemView alloc] initWithFrame:NSMakeRect(0, 0, 100, [MonaItemView rowHeight])];
        v.autoresizingMask = NSViewWidthSizable;
        it.view = v;
        [v fit];
    }
    return it;
}

- (NSMenuItem *)submenu:(NSMenu *)m title:(NSString *)t {
    NSMenuItem *it = [m addItemWithTitle:t action:nil keyEquivalent:@""];
    it.submenu = [NSMenu new];
    it.submenu.autoenablesItems = NO;
    return it;
}

// Running apps with sound (scope.m): name, bundle, playing, objs. macOS 14.2+.
NSArray<NSDictionary *> *AudioApps(void) API_AVAILABLE(macos(14.2));


- (NSMenuItem *)header:(NSMenu *)m title:(NSString *)t {
    NSMenuItem *it = [self add:m title:t action:nil tag:0 checked:NO];
    it.attributedTitle = [[NSAttributedString alloc] initWithString:t attributes:@{
        NSFontAttributeName: [NSFont menuFontOfSize:11], NSForegroundColorAttributeName: NSColor.secondaryLabelColor }];
    return it;
}

- (void)rebuildMenu { [self buildInto:self.menu]; }

// After a setting changes while the menu is open: build the menu again and copy titles,
// check marks and new rows onto the open one, so it stays open and shows the new state.
static void SyncMenu(NSMenu *old, NSMenu *now) {
    BOOL same = old.numberOfItems == now.numberOfItems;
    for (NSInteger i = 0; same && i < old.numberOfItems; i++) {
        NSMenuItem *a = [old itemAtIndex:i], *b = [now itemAtIndex:i];
        if (a.isSeparatorItem != b.isSeparatorItem || !a.submenu != !b.submenu || !a.view != !b.view) same = NO;
    }
    if (!same) {
        [old removeAllItems];
        for (NSMenuItem *b in [now.itemArray copy]) { [now removeItem:b]; [old addItem:b]; }
        return;
    }
    for (NSInteger i = 0; i < old.numberOfItems; i++) {
        NSMenuItem *a = [old itemAtIndex:i], *b = [now itemAtIndex:i];
        if (a.isSeparatorItem) continue;
        if (b.attributedTitle) a.attributedTitle = b.attributedTitle; else a.title = b.title;
        a.state = b.state; a.enabled = b.enabled; a.hidden = b.hidden;
        a.tag = b.tag; a.representedObject = b.representedObject; a.action = b.action;
        a.keyEquivalent = b.keyEquivalent; a.keyEquivalentModifierMask = b.keyEquivalentModifierMask;
        a.indentationLevel = b.indentationLevel;
        if (a.view) { [(MonaItemView *)a.view fit]; [a.view setNeedsDisplay:YES]; }
        if (a.submenu) SyncMenu(a.submenu, b.submenu);
    }
}
- (void)refreshMenu {
    NSMenuItem *st = self.stateItem, *lv = self.levelItem, *rec = self.recItem;
    NSMenu *fresh = [NSMenu new]; fresh.autoenablesItems = NO;
    [self buildInto:fresh];
    self.stateItem = st; self.levelItem = lv; self.recItem = rec;   // keep pointing at the rows on screen
    SyncMenu(self.menu, fresh);
    if (!st.menu) [self rebuildMenu];                               // structure changed at the top: start over
    [self refresh];
}

- (void)buildInto:(NSMenu *)m {
    [m removeAllItems];
    self.stateItem = [self add:m title:@"Mona" action:nil tag:0 checked:NO];
    if (mona_update_repo() && mona_update_state() == MonaUpdateAvailable) {   // a new version: said first, where the eye lands
        NSMenuItem *u = [self add:m title:[NSString stringWithFormat:L(@"Вышла Mona %@ — обновить…", @"Mona %@ is out — update…"), mona_update_latest() ?: @""] action:@selector(installUpdate:) tag:0 checked:NO];
        u.attributedTitle = [[NSAttributedString alloc] initWithString:u.title attributes:@{NSFontAttributeName: [NSFont boldSystemFontOfSize:[NSFont menuFontOfSize:0].pointSize]}];
        u.image = [NSImage imageWithSystemSymbolName:@"arrow.down.circle.fill" accessibilityDescription:nil];
    }
    self.levelItem = [self add:m title:@"" action:nil tag:0 checked:NO]; self.levelItem.view = [MonaLevelRow new];
    [m addItem:[NSMenuItem separatorItem]];
    {   // the app window: microphone, apps, effects, plugins
        NSMenuItem *open = [self add:m title:L(@"Открыть Mona", @"Open Mona") action:@selector(openSettings:) tag:0 checked:NO];
        open.representedObject = @"voice";
        open.attributedTitle = [[NSAttributedString alloc] initWithString:open.title attributes:@{NSFontAttributeName: [NSFont menuFontOfSize:0] ? [NSFont boldSystemFontOfSize:[NSFont menuFontOfSize:0].pointSize] : [NSFont boldSystemFontOfSize:13]}];
        open.keyEquivalent = @"o";
    }
    [m addItem:[NSMenuItem separatorItem]];

    // Everything you set once lives in the window (Open Mona). The menu keeps what you reach for often:
    // mute, on/off, the volume of each app, and stopping a recording.
    NSMenuItem *mute = [self add:m title:L(@"Заглушить голос", @"Mute voice") action:@selector(toggleMute:) tag:0 checked:mona_muted()];
    mute.keyEquivalent = @"m"; mute.keyEquivalentModifierMask = NSEventModifierFlagControl | NSEventModifierFlagOption;
    [self add:m title:L(@"Включена", @"Enabled") action:@selector(toggle:) tag:0 checked:mona_enabled()];
    self.recItem = mona_recording() ? [self add:m title:L(@"Остановить запись", @"Stop recording") action:@selector(toggleRecord:) tag:0 checked:YES] : nil;
    [m addItem:[NSMenuItem separatorItem]];
    // ---- volume of each app on the Mac's output, right in the menu
    if (@available(macOS 14.2, *)) {
        NSMutableArray *rows = [NSMutableArray array];
        const char *fixed = getenv("MONA_MENU_APPS");                   // README pictures: a chosen list instead of what runs now
        if (fixed) for (NSString *b in [@(fixed) componentsSeparatedByString:@","]) {
            NSURL *u = [[NSWorkspace sharedWorkspace] URLForApplicationWithBundleIdentifier:b];
            if (u) [rows addObject:@{@"bundle": b, @"name": [[[NSFileManager defaultManager] displayNameAtPath:u.path] stringByDeletingPathExtension]}];
        } else for (NSDictionary *e in AudioApps()) if (rows.count < 10) [rows addObject:e];
        if (rows.count) {
            [self header:m title:L(@"Громкость программ", @"App volume")];
            for (NSDictionary *e in rows) {
                NSString *b = e[@"bundle"];
                NSURL *u = [[NSWorkspace sharedWorkspace] URLForApplicationWithBundleIdentifier:b];
                NSImage *icon = u ? [[NSWorkspace sharedWorkspace] iconForFile:u.path] : nil;
                NSMenuItem *it = [[NSMenuItem alloc] initWithTitle:e[@"name"] action:nil keyEquivalent:@""];
                it.view = [[MonaVolumeRow alloc] initWithBundle:b name:e[@"name"] icon:icon];
                [m addItem:it];
            }
        }
    }
    [m addItem:[NSMenuItem separatorItem]];
    if (mona_update_repo()) {                                           // updates from GitHub, one line that says where it is
        switch (mona_update_state()) {
        case MonaUpdateAvailable: break;                                // at the top of the menu
        case MonaUpdateChecking: [self add:m title:L(@"Проверка обновлений…", @"Checking for updates…") action:nil tag:0 checked:NO]; break;
        case MonaUpdateDownloading:
            [self add:m title:[NSString stringWithFormat:L(@"Загрузка обновления… %d%%", @"Downloading the update… %d%%"), (int)lround(mona_update_progress() * 100)] action:nil tag:0 checked:NO]; break;
        case MonaUpdateInstalling: [self add:m title:L(@"Установка обновления…", @"Installing the update…") action:nil tag:0 checked:NO]; break;
        case MonaUpdateFailed:
            [self add:m title:mona_update_error() ?: @"" action:nil tag:0 checked:NO];
            [self add:m title:L(@"Проверить обновления", @"Check for updates") action:@selector(checkUpdates:) tag:0 checked:NO]; break;
        case MonaUpdateCurrent:                                         // the answer, and always a way to ask again
            if (self.updateAsked) [self add:m title:[NSString stringWithFormat:L(@"Mona %@ — последняя версия", @"Mona %@ is up to date"), mona_update_current()] action:nil tag:0 checked:NO];
            [self add:m title:self.updateAsked ? L(@"Проверить снова", @"Check again") : L(@"Проверить обновления", @"Check for updates") action:@selector(checkUpdates:) tag:0 checked:NO];
            break;
        default: [self add:m title:L(@"Проверить обновления", @"Check for updates") action:@selector(checkUpdates:) tag:0 checked:NO]; break;
        }
        [m addItem:[NSMenuItem separatorItem]];
    }
    NSMenuItem *q = [self add:m title:L(@"Выйти", @"Quit") action:@selector(quit:) tag:0 checked:NO];
    q.keyEquivalent = @"q";
    [self refresh];
}

- (void)refresh {
    NSString *text = StateText([NSString stringWithUTF8String:mona_state()]);
    self.stateItem.title = [@"Mona — " stringByAppendingString:text];
    self.levelItem.hidden = !mona_enabled();        // always there while Mona is on: an open menu runs the mic (MonaLevelRow)
    self.item.button.appearsDisabled = !mona_enabled();
    if (self.recItem) {
        double sec = mona_record_seconds();
        self.recItem.title = mona_recording()
            ? (sec > 0 ? [NSString stringWithFormat:@"%@  %02d:%02d", L(@"Идёт запись — остановить", @"Recording — stop"), (int)sec / 60, (int)sec % 60]
                       : L(@"Идёт запись — остановить (ждёт источник)", @"Recording — stop (waiting for the input)"))
            : L(@"Записать Mona Stereo в файл", @"Record Mona Stereo to a file");
    }
    BOOL fresh = mona_update_repo() && mona_update_state() == MonaUpdateAvailable;    // a new version: a blue dot on the icon
    if (self.icon) self.item.button.image = fresh ? Dotted(mona_muted() ? self.mutedIcon : self.icon) : mona_muted() ? self.mutedIcon : self.icon;
    self.item.button.toolTip = mona_muted() ? [self.stateItem.title stringByAppendingString:L(@" · голос заглушён (⌃⌥M)", @" · voice muted (⌃⌥M)")]
                                            : self.stateItem.title;
}

- (void)menuNeedsUpdate:(NSMenu *)menu {
    if (menu != self.menu) return;
    // Opening the menu asks GitHub again when the last answer is over 15 minutes old: a release that came out after
    // the twice-a-day check shows at once (one request; the line says "Checking…" and updates itself).
    MonaUpdateState s = mona_update_state();
    if (mona_update_repo() && (s == MonaUpdateCurrent || s == MonaUpdateFailed || s == MonaUpdateIdle) && CFAbsoluteTimeGetCurrent() - mona_update_checked_at() > 15 * 60)
        mona_update_check();
    [self rebuildMenu];
}

// ------------------------------------------------------------------ actions


- (void)toggleRecord:(id)s          { (void)s; mona_set_recording(!mona_recording()); [self refreshMenu]; }
- (void)openSettings:(NSMenuItem *)it { mona_show_settings([it.representedObject UTF8String]); }
- (void)checkUpdates:(id)sender { (void)sender; self.updateAsked = YES; mona_update_check(); }
- (void)installUpdate:(id)sender { (void)sender; mona_update_install(); }
- (void)toggleMute:(id)s            { (void)s; mona_set_muted(!mona_muted()); [self refreshMenu]; }
- (void)toggle:(id)s                 { (void)s; mona_set_enabled(!mona_enabled()); [self refreshMenu]; }


// Dock icon (shown while the oscilloscope is open): a click brings the window back, and
// "Quit" from the Dock only closes the window - the microphone keeps working. Logout,
// restart and shutdown are let through.
- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)v {
    (void)app; (void)v;
    if (mona_scope_visible() && !mona_settings_visible()) mona_show_scope(); else mona_show_settings("voice");
    return NO;
}
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app {
    (void)app;
    NSAppleEventDescriptor *ev = [[NSAppleEventManager sharedAppleEventManager] currentAppleEvent];
    if ([ev attributeDescriptorForKeyword:kAEQuitReason] || [ev paramDescriptorForKeyword:kAEQuitReason]) return NSTerminateNow;
    if (mona_scope_visible() || mona_settings_visible()) { mona_close_scope(); mona_close_settings(); return NSTerminateCancel; }
    return NSTerminateNow;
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
        // One instance only. A lock, not "another app with our bundle id": opening Mona.app from Spotlight or
        // Launchpad runs a short launcher process with the same bundle id (it starts the agent, then waits ~2 s to
        // ask for the window), and the menu bar the agent spawns meanwhile took it for a second instance and quit
        // for good. The lock is held only by a menu bar and goes away with its process, even after a crash.
        NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Caches/com.github.mona"];
        [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
        int lk = open([dir stringByAppendingPathComponent:@"menubar.lock"].fileSystemRepresentation, O_RDWR | O_CREAT | O_CLOEXEC, 0600);
        if (lk >= 0 && flock(lk, LOCK_EX | LOCK_NB) != 0) return 3;     // another menu bar instance is running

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

// Debug: pop the menu up at a screen point (tests of the menu itself; run with a scratch HOME).
int mona_menu_test(void) {
    @autoreleasepool {
        DetectLanguage();
        NSApplication *app = [NSApplication sharedApplication];
        app.activationPolicy = NSApplicationActivationPolicyAccessory;
        MonaController *c = [MonaController new];
        mona_ui_poll();
        c.menu = [NSMenu new]; c.menu.autoenablesItems = NO; c.menu.delegate = c;
        [c rebuildMenu];
        dispatch_async(dispatch_get_main_queue(), ^{
            [NSApp activateIgnoringOtherApps:YES];
            [c.menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(300, 1100) inView:nil];
            exit(0);
        });
        [app run];
    }
    return 0;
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
        if (getenv("MONA_MENU_OPEN")) {                          // tests: open the menu (asks GitHub), wait for the answer
            [c menuNeedsUpdate:c.menu];
            for (int i = 0; i < 300 && (mona_update_state() == MonaUpdateChecking || mona_update_state() == MonaUpdateIdle); i++)
                [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
            if (getenv("MONA_MENU_ASKED")) c.updateAsked = YES;
            [c rebuildMenu];
        }
        DumpMenu(c.menu, 0);
        if (getenv("MONA_MENU_ICON")) {                          // tests: the menu bar icon as it would show now, on light and dark bars
            NSImage *ic = mona_update_state() == MonaUpdateAvailable ? Dotted([NSImage imageNamed:@"MonaTemplate"]) : [NSImage imageNamed:@"MonaTemplate"];
            NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:160 pixelsHigh:44 bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
            [NSGraphicsContext saveGraphicsState]; [NSGraphicsContext setCurrentContext:[NSGraphicsContext graphicsContextWithBitmapImageRep:rep]];
            for (int k = 0; k < 2; k++) {
                NSAppearance *ap = [NSAppearance appearanceNamed:k ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
                [ap performAsCurrentDrawingAppearance:^{
                    [(k ? [NSColor colorWithWhite:0.15 alpha:1] : [NSColor colorWithWhite:0.93 alpha:1]) setFill]; NSRectFill(NSMakeRect(k * 80, 0, 80, 44));
                    NSRect r = NSMakeRect(k * 80 + 22, 4, 36, 36);
                    if (ic.template) { NSImage *t = [NSImage imageWithSize:r.size flipped:NO drawingHandler:^BOOL(NSRect q) { [ic drawInRect:q]; [NSColor.labelColor set]; NSRectFillUsingOperation(q, NSCompositingOperationSourceIn); return YES; }]; [t drawInRect:r]; }
                    else [ic drawInRect:r];
                }];
            }
            [NSGraphicsContext restoreGraphicsState];
            [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:@(getenv("MONA_MENU_ICON")) atomically:YES];
        }
        const char *vs = getenv("MONA_MENU_SNAPSHOT");       // README / tests: the real menu items, rendered offscreen (never pops the menu)
        if (vs) {
            CGFloat W = 320, pad = 6;
            NSMutableArray<NSView *> *views = [NSMutableArray array];
            for (NSMenuItem *it in [c.menu.itemArray copy]) {
                if (it.hidden) continue;
                NSView *v;
                if (it.isSeparatorItem) {
                    v = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, W, 11)];
                    NSBox *line = [[NSBox alloc] initWithFrame:NSMakeRect(14, 5, W - 28, 1)]; line.boxType = NSBoxSeparator; [v addSubview:line];
                } else if (it.view && ![it.view isKindOfClass:[MonaItemView class]]) {
                    v = it.view; it.view = nil; [v setFrameSize:NSMakeSize(W, v.frame.size.height)];
                } else {
                    v = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, W, 22)];
                    NSTextField *t = [NSTextField labelWithString:@""];
                    NSMutableAttributedString *as = it.attributedTitle ? [it.attributedTitle mutableCopy]
                        : [[NSMutableAttributedString alloc] initWithString:it.title attributes:@{NSFontAttributeName: [NSFont menuFontOfSize:0]}];
                    if (!it.enabled || !it.action)                    // inactive rows are grey, as macOS draws them
                        [as addAttribute:NSForegroundColorAttributeName value:NSColor.tertiaryLabelColor range:NSMakeRange(0, as.length)];
                    else if (!it.attributedTitle) [as addAttribute:NSForegroundColorAttributeName value:NSColor.labelColor range:NSMakeRange(0, as.length)];
                    t.attributedStringValue = as;
                    t.frame = NSMakeRect(22, 2, W - 90, 18); t.lineBreakMode = NSLineBreakByTruncatingTail; [v addSubview:t];
                    if (it.state == NSControlStateValueOn) { NSTextField *ck = [NSTextField labelWithString:@"✓"]; ck.font = [NSFont menuFontOfSize:0]; ck.frame = NSMakeRect(7, 2, 14, 18); [v addSubview:ck]; }
                    if (it.keyEquivalent.length) {
                        NSMutableString *k = [NSMutableString string];
                        NSEventModifierFlags m = it.keyEquivalentModifierMask;
                        if (m & NSEventModifierFlagControl) [k appendString:@"⌃"];
                        if (m & NSEventModifierFlagOption) [k appendString:@"⌥"];
                        if (m & NSEventModifierFlagShift) [k appendString:@"⇧"];
                        if (m & NSEventModifierFlagCommand) [k appendString:@"⌘"];
                        [k appendString:it.keyEquivalent.uppercaseString];
                        NSTextField *ke = [NSTextField labelWithString:k]; ke.font = [NSFont menuFontOfSize:0]; ke.textColor = NSColor.secondaryLabelColor;
                        ke.alignment = NSTextAlignmentRight; ke.frame = NSMakeRect(W - 74, 2, 60, 18); [v addSubview:ke];
                    }
                }
                [views addObject:v];
            }
            CGFloat H = pad * 2; for (NSView *v in views) H += v.frame.size.height;
            NSView *box = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, W, H)];
            box.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
            box.wantsLayer = YES; box.layer.backgroundColor = [NSColor colorWithSRGBRed:0.17 green:0.17 blue:0.18 alpha:1].CGColor;
            box.layer.cornerRadius = 10; box.layer.borderWidth = 1; box.layer.borderColor = [NSColor colorWithWhite:1 alpha:0.12].CGColor;
            CGFloat y = H - pad;
            for (NSView *v in views) { y -= v.frame.size.height; v.autoresizingMask = 0; [v setFrameOrigin:NSMakePoint(0, y)]; [box addSubview:v]; }
            NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:(NSInteger)(W * 2) pixelsHigh:(NSInteger)(H * 2)
                bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
            rep.size = box.bounds.size;                                  // Retina
            [box cacheDisplayInRect:box.bounds toBitmapImageRep:rep];
            [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[NSString stringWithUTF8String:vs] atomically:YES];
        }
    }
    return 0;
}
