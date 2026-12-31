// settings.m - the "Sound" window: hand-tuning of the processing chain (chain.h) for the
// voice and for every app, drawn as studio hardware. Knobs (bakelite skirt, brushed cap,
// lit scale), a backlit VU meter with needle ballistics, LED meters, an EQ display with
// draggable bands over the live spectrum, compressor curve with a live dot, and small
// displays for the time effects. Every change goes to chains.conf (the bridge picks it up
// within 25 ms); live levels come from meters.bin (meters.h).
#import <objc/runtime.h>
#import <AppKit/AppKit.h>
#import <Accelerate/Accelerate.h>
#import <QuartzCore/QuartzCore.h>
#import <AudioToolbox/AudioToolbox.h>
#import <AudioUnit/AUCocoaUIView.h>
#import <CoreAudioKit/CoreAudioKit.h>
#include "mona.h"
#include "meters.h"
#include "plughost.h"

NSArray<NSDictionary *> *AudioApps(void) API_AVAILABLE(macos(14.2));   // scope.m
bool mona_scope_visible(void);

// ------------------------------------------------------------------ look

static NSColor *RGB(uint32_t c, CGFloat a) {
    return [NSColor colorWithSRGBRed:((c >> 16) & 255) / 255.0 green:((c >> 8) & 255) / 255.0 blue:(c & 255) / 255.0 alpha:a];
}
#define kBg       RGB(0x151617, 1)
#define kText     RGB(0xe4e5e5, 1)
#define kDim      RGB(0x939698, 1)
#define kFaint    RGB(0x5e6164, 1)
#define kSilk     RGB(0xc6c8c9, 1)
#define kAmber    RGB(0xf7d58a, 1)
#define kGold     RGB(0xefd9a3, 1)

static NSFont *F(CGFloat s, NSFontWeight w) { return [NSFont systemFontOfSize:s weight:w]; }
static NSFont *FM(CGFloat s, NSFontWeight w) { return [NSFont monospacedDigitSystemFontOfSize:s weight:w]; }

static NSString *SS(NSString *ru, NSString *en) {
    static int ruLang = -1;
    if (ruLang < 0) {
        NSString *l = [NSLocale preferredLanguages].firstObject ?: @"en";
        ruLang = [l hasPrefix:@"ru"] || [l hasPrefix:@"uk"] || [l hasPrefix:@"be"] || [l hasPrefix:@"kk"];
    }
    return ruLang ? ru : en;
}

// MONA_LAYOUTCHECK: every drawn string reports its box, in window coordinates, with the visible rect of its view.
static BOOL gLC;
static NSMutableArray<NSDictionary *> *gLCText;
static void NoteText(NSString *t, NSRect r) {
    if (!gLC || !t.length) return;
    NSView *v = [NSView focusView]; if (!v || !v.window) return;
    [gLCText addObject:@{@"t": t, @"r": [NSValue valueWithRect:[v convertRect:r toView:nil]],
                         @"clip": [NSValue valueWithRect:[v convertRect:v.visibleRect toView:nil]], @"v": v}];
}
static void DrawAt(NSString *t, NSPoint p, NSDictionary *a) {
    NoteText(t, (NSRect){p, [t sizeWithAttributes:a]});
    [t drawAtPoint:p withAttributes:a];
}
// align: 0 left, 1 centre, 2 right; p.y is the bottom of the text box
static NSSize Text(NSString *t, NSPoint p, NSFont *f, NSColor *c, int align, CGFloat kern) {
    NSDictionary *a = @{NSFontAttributeName: f, NSForegroundColorAttributeName: c, NSKernAttributeName: @(kern)};
    NSSize s = [t sizeWithAttributes:a];
    if (align == 1) p.x -= s.width / 2; else if (align == 2) p.x -= s.width;
    NoteText(t, (NSRect){p, s});
    [t drawAtPoint:p withAttributes:a];
    return s;
}
static uint32_t Hex(NSColor *c) {
    NSColor *r = [c colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    return ((uint32_t)lround(r.redComponent * 255) << 16) | ((uint32_t)lround(r.greenComponent * 255) << 8) | (uint32_t)lround(r.blueComponent * 255);
}
static void FillOver(NSRect r) { NSRectFillUsingOperation(r, NSCompositingOperationSourceOver); }
static NSString *Silk(NSString *s) { return [s uppercaseStringWithLocale:[NSLocale localeWithLocaleIdentifier:@"ru"]]; }

// Fine grain of powder-coated metal. A real bitmap: an NSImage drawing handler would redraw
// all 16k dots on every panel redraw (that was ~19 ms per panel and made dragging stutter).
static NSColor *NoiseColor(void) {
    static NSColor *c;
    if (c) return c;
    int N = 128;
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:N pixelsHigh:N bitsPerSample:8 samplesPerPixel:4
                                                                      hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:N * 4 bitsPerPixel:32];
    unsigned char *px = rep.bitmapData;
    srand48(7);
    for (int i = 0; i < N * N; i++) {
        double v = drand48(), a = 0.012 + 0.02 * fabs(v - 0.5), w = v > 0.5 ? 1 : 0;
        px[4 * i] = px[4 * i + 1] = px[4 * i + 2] = (unsigned char)lround(255 * w * a);   // premultiplied
        px[4 * i + 3] = (unsigned char)lround(255 * a);
    }
    NSImage *img = [[NSImage alloc] initWithSize:NSMakeSize(N, N)];
    [img addRepresentation:rep];
    c = [NSColor colorWithPatternImage:img];
    return c;
}


// Rack screw: a countersunk washer, a domed head lit from the upper left, a Phillips cross at a random turn.
static void ScrewBlack(CGFloat x, CGFloat y, CGFloat r) {
    CGContextRef g = NSGraphicsContext.currentContext.CGContext;
    NSBezierPath *hole = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x - r - 1.2, y - r - 1.2, 2 * r + 2.4, 2 * r + 2.4)];
    [[[NSGradient alloc] initWithStartingColor:RGB(0x050506, 0.9) endingColor:RGB(0x3a3c3f, 0.6)] drawInBezierPath:hole angle:-60];   // recess
    NSBezierPath *o = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x - r, y - r, 2 * r, 2 * r)];
    CGContextSaveGState(g); CGContextSetShadowWithColor(g, CGSizeMake(0.4, -0.8), 1.2, RGB(0, 0.85).CGColor);
    [[[NSGradient alloc] initWithColors:@[RGB(0x9a9da1, 1), RGB(0x5c5f62, 1), RGB(0x2a2c2e, 1)]] drawInBezierPath:o angle:-55];
    CGContextRestoreGState(g);
    [[[NSGradient alloc] initWithStartingColor:RGB(0xffffff, 0.35) endingColor:RGB(0xffffff, 0)]
        drawFromCenter:NSMakePoint(x - r * 0.35, y + r * 0.35) radius:0 toCenter:NSMakePoint(x - r * 0.35, y + r * 0.35) radius:r * 0.8 options:0];
    double turn = fmod(x * 0.37 + y * 0.71, M_PI / 2);
    CGContextSaveGState(g); CGContextTranslateCTM(g, x, y); CGContextRotateCTM(g, turn);
    CGFloat L = r * 0.62, w = MAX(0.9, r * 0.24);
    [RGB(0xffffff, 0.25) setFill]; FillOver(NSMakeRect(-L + 0.3, -w / 2 - 0.4, 2 * L, w)); FillOver(NSMakeRect(-w / 2 + 0.3, -L - 0.4, w, 2 * L));
    [RGB(0x111213, 1) setFill]; FillOver(NSMakeRect(-L, -w / 2, 2 * L, w)); FillOver(NSMakeRect(-w / 2, -L, w, 2 * L));
    CGContextRestoreGState(g);
    [RGB(0, 0.7) setStroke]; o.lineWidth = 0.5; [o stroke];
}

// ------------------------------------------------------------------ units

typedef enum { U_DB, U_HZ, U_MS, U_RATIO, U_Q, U_PCT, U_ST, U_BITS } Unit;

// Window controls that are bridge settings (config.json), not chain keys: same knob / switch views.
static const chain_key kUIKeys[] = {
    {"cfg.gain", 0, -12, 36, 0}, {"cfg.limiter", 0, 0, 1, 1}, {"cfg.stereo", 0, 0, 1, 1}, {"cfg.loop", 0, 0, 1, 0}, {"cfg.rec", 0, 0, 1, 0},
    {"app.mic", 0, -30, 12, -6}, {"app.dest", 0, 0, 2, 2},
};
static const chain_key *KeyInfo(NSString *k) {
    for (size_t i = 0; i < CHAIN_NKEYS; i++) if (!strcmp(kChainKeys[i].key, k.UTF8String)) return &kChainKeys[i];
    for (size_t i = 0; i < sizeof kUIKeys / sizeof *kUIKeys; i++) if (!strcmp(kUIKeys[i].key, k.UTF8String)) return &kUIKeys[i];
    return NULL;
}
static BOOL IsUIKey(NSString *k) { return [k hasPrefix:@"cfg."] || [k hasPrefix:@"app."]; }
static NSString *Format(Unit u, float v) {
    switch (u) {
    case U_DB:    return [NSString stringWithFormat:@"%+.1f dB", v];
    case U_HZ:    if (v < 20) return [NSString stringWithFormat:@"%.2f Hz", v];
                  return v >= 1000 ? [NSString stringWithFormat:@"%.2f kHz", v / 1000] : [NSString stringWithFormat:@"%.0f Hz", v];
    case U_MS:    return v >= 1000 ? [NSString stringWithFormat:@"%.2f s", v / 1000] : [NSString stringWithFormat:@"%.1f ms", v];
    case U_RATIO: return [NSString stringWithFormat:@"%.1f:1", v];
    case U_Q:     return [NSString stringWithFormat:@"%.2f", v];
    case U_PCT:   return [NSString stringWithFormat:@"%.0f%%", v * 100];
    case U_ST:    return [NSString stringWithFormat:@"%+.1f st", v];
    case U_BITS:  return [NSString stringWithFormat:@"%.0f bit", v];
    }
    return @"";
}
static float Parse(Unit u, NSString *t) {
    NSString *c = [[t stringByReplacingOccurrencesOfString:@"," withString:@"."] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    c = [c stringByReplacingOccurrencesOfString:@"−" withString:@"-"];
    float v = 0; NSScanner *sc = [NSScanner scannerWithString:c]; [sc scanFloat:&v];
    NSString *l = c.lowercaseString;
    BOOL kilo = [l containsString:@"к"] || [l containsString:@"k"];
    BOOL ms = [l containsString:@"мс"] || [l containsString:@"ms"];
    BOOL sec = (u == U_MS) && !ms && ([l hasSuffix:@"с"] || [l hasSuffix:@"s"]);
    if (u == U_HZ && kilo) v *= 1000;
    if (sec) v *= 1000;
    if (u == U_PCT) v /= 100;
    return v;
}
static BOOL LogScale(const chain_key *k, Unit u) { return (u == U_HZ || u == U_MS) && k->min > 0; }
static float FracOf(const chain_key *k, Unit u, float v) {
    float f = LogScale(k, u) ? logf(v / k->min) / logf(k->max / k->min) : (v - k->min) / (k->max - k->min);
    return fminf(fmaxf(f, 0), 1);
}
static float ValOf(const chain_key *k, Unit u, float f) {
    f = fminf(fmaxf(f, 0), 1);
    float v = LogScale(k, u) ? k->min * powf(k->max / k->min, f) : k->min + (k->max - k->min) * f;
    switch (u) {                                     // tidy steps, like hardware detents
    case U_HZ: case U_MS: v = v >= 100 ? roundf(v) : v >= 10 ? roundf(v * 10) / 10 : roundf(v * 100) / 100; break;
    case U_DB: v = roundf(v * 10) / 10; break;
    case U_PCT: v = roundf(v * 100) / 100; break;
    case U_BITS: v = roundf(v); break;
    case U_ST: v = roundf(v * 2) / 2; break;
    default: v = roundf(v * 100) / 100;
    }
    return v;
}

@interface MKFlip : NSView
@end
@implementation MKFlip
- (BOOL)isFlipped { return YES; }
@end

// ------------------------------------------------------------------ knob
// Black fluted plastic knob with a long soft shadow (light from above-left), a light pointer
// line and a printed scale: ticks on large knobs, end values on every knob, "−0+" when bipolar.
// The value replaces the title while the pointer hovers, drags or edits.

static NSString *Short(Unit u, float v, BOOL bip) {
    if (bip) v = fabsf(v);
    switch (u) {
    case U_HZ: return v >= 1000 ? [NSString stringWithFormat:@"%gk", roundf(v / 100) / 10] : [NSString stringWithFormat:@"%g", roundf(v * 100) / 100];
    case U_MS: return v >= 1000 ? [NSString stringWithFormat:@"%gs", roundf(v / 100) / 10] : [NSString stringWithFormat:@"%g", roundf(v * 10) / 10];
    case U_PCT: return [NSString stringWithFormat:@"%g", roundf(v * 100)];
    default: return [NSString stringWithFormat:@"%g", roundf(v * 10) / 10];
    }
}

@interface MKKnob : NSView <NSTextFieldDelegate>
- (void)forceHover;
@property (copy) NSString *key;
@property Unit unit;
@property (nonatomic) float value;
@property CGFloat dia;
@property (strong) NSArray<NSString *> *labels;     // rotary switch positions (value = index)
@property (nonatomic) BOOL dim;
@property (nonatomic) BOOL alwaysValue;    // the value printed under the knob all the time
@property (copy) void (^changed)(NSString *key, float v);
@property (strong) NSTextField *valueField, *titleField;
- (void)commit:(float)v;
@end

@implementation MKKnob {
    CGFloat _dragY; float _dragFrac; BOOL _editing, _hover, _dragging; NSTrackingArea *_ta;
}
+ (NSSize)sizeForDia:(CGFloat)d labels:(BOOL)l { return l ? NSMakeSize(d + 120, d + 66) : NSMakeSize(MAX(d + 50, d < 34 ? 70 : 76), d + 48); }

- (instancetype)initKey:(NSString *)k title:(NSString *)t unit:(Unit)u dia:(CGFloat)d labels:(NSArray *)labels {
    NSSize s = [MKKnob sizeForDia:d labels:labels != nil];
    if (!(self = [super initWithFrame:NSMakeRect(0, 0, s.width, s.height)])) return nil;
    _key = k; _unit = u; _dia = d; _labels = labels;
    _titleField = [NSTextField labelWithString:Silk(t)];
    _titleField.font = F(d < 40 ? 9.5 : 10, NSFontWeightSemibold); _titleField.textColor = kSilk;
    _titleField.alignment = NSTextAlignmentCenter; _titleField.frame = NSMakeRect(0, 1, s.width, 14);
    [self addSubview:_titleField];
    _valueField = [NSTextField labelWithString:@""];
    _valueField.font = FM(10.5, NSFontWeightSemibold); _valueField.textColor = RGB(0xf3dca0, 1);
    _valueField.alignment = NSTextAlignmentCenter; _valueField.frame = NSMakeRect(0, 0, s.width, 15);
    _valueField.delegate = self; _valueField.focusRingType = NSFocusRingTypeNone; _valueField.hidden = YES;
    [self addSubview:_valueField];
    _value = NAN;
    return self;
}
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_ta) [self removeTrackingArea:_ta];
    _ta = [[NSTrackingArea alloc] initWithRect:self.bounds options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways owner:self userInfo:nil];
    [self addTrackingArea:_ta];
}
- (void)forceHover { _hover = YES; [self showValue]; }
- (BOOL)valueShown { return !self.labels && !self.alwaysValue && (_hover || _dragging || _editing); }
- (void)showValue {                       // the value shows above the knob; the name below stays readable
    BOOL v = [self valueShown];
    NSSize s = self.bounds.size;
    self.valueField.frame = NSMakeRect(4, s.height - 16, s.width - 8, 15);
    self.valueField.hidden = !v; self.titleField.hidden = NO;
    [self setNeedsDisplay:YES];
}
- (void)mouseEntered:(NSEvent *)e { (void)e; _hover = YES; [self showValue]; }
- (void)mouseExited:(NSEvent *)e { (void)e; _hover = NO; [self showValue]; }
- (const chain_key *)info { return KeyInfo(self.key); }
- (float)frac {
    if (self.labels) return self.labels.count > 1 ? (self.value - self.info->min) / (float)(self.labels.count - 1) : 0;
    return FracOf(self.info, self.unit, self.value);
}
- (void)setValue:(float)v {
    if (_value == v) return;
    _value = v;
    if (!_editing) _valueField.stringValue = Format(self.unit, v);
    [self setNeedsDisplay:YES];
}
- (void)setDim:(BOOL)d { if (_dim == d) return; _dim = d; _titleField.textColor = d ? kFaint : kSilk; [self setNeedsDisplay:YES]; }
- (NSPoint)knobCenter {
    NSSize s = self.bounds.size;
    return self.labels ? NSMakePoint(s.width / 2, 24 + self.dia / 2 + 6) : NSMakePoint(s.width / 2, 22 + self.dia / 2 + 2 + (self.alwaysValue ? 12 : 0));
}
- (void)setAlwaysValue:(BOOL)a {
    if (_alwaysValue == a) return;
    _alwaysValue = a;
    NSSize sz = self.frame.size; sz.height += a ? 12 : -12; [self setFrameSize:sz];
    [self showValue]; [self setNeedsDisplay:YES];
}

// A studio knob, seen slightly from above, the way you look down at gear on a desk, light from the upper
// left: the skirt and the tall fluted grip show their upper side walls above the top faces, so the
// knob reads as a solid object at small sizes. Top faces are ellipses (vertical scale kKnobK).
// Layout relative to the knob centre c, in units of R: skirt base at kBaseY, skirt top at kSkirtY,
// grip top (and the cap) at kTopY. Only the index lines are drawn per frame; the light never turns.
static const CGFloat kGripR = 0.70, kCapR = 0.46, kKnobK = 0.93, kSkirtY = 0.06, kTopY = -0.10, kBaseY = 0.10;
static void KnobWall(CGContextRef g, CGFloat cx, CGFloat y0, CGFloat y1, CGFloat rx, CGFloat ry, int flutes, double base) {
    // side wall of a cylinder between the ellipse at y0 (its foot, upper on screen) and at y1 (its face, lower):
    // seen from above, the upper half of the wall shows
    CGContextSaveGState(g);
    CGMutablePathRef p = CGPathCreateMutable();
    CGPathAddEllipseInRect(p, NULL, CGRectMake(cx - rx, y0 - ry, 2 * rx, 2 * ry));
    CGPathAddRect(p, NULL, CGRectMake(cx - rx, y1, 2 * rx, y0 - y1));
    CGContextAddPath(g, p); CGContextClip(g); CGPathRelease(p);
    int n = 120;                                                         // vertical strips, each lit by its normal
    for (int i = 0; i < n; i++) {
        double t0 = M_PI * i / n, t1 = M_PI * (i + 1) / n, tm = (t0 + t1) / 2;
        double nx = cos(tm), ny = sin(tm);                               // normal in the panel plane (ny > 0: facing up)
        double diff = fmax(0, -0.57 * nx + 0.82 * ny);                   // key light from the upper left
        double spec = pow(fmax(0, cos(tm - 2.0)), 30);                   // narrow sheen toward the light
        double v = base + 0.11 * diff + 0.28 * spec;
        if (flutes) {                                                    // knurling: each flute has a lit and a dark face
            double ph = fmod(tm / M_PI * flutes, 1.0);
            v *= ph < 0.5 ? 1.2 : 0.7;
        }
        CGContextSetRGBFillColor(g, v, v * 1.01, v * 1.03, 1);
        CGFloat x0 = cx + rx * cos(t0), x1 = cx + rx * cos(t1);
        CGContextFillRect(g, CGRectMake(MIN(x0, x1) - 0.05, y1 - 1, fabs(x1 - x0) + 0.1, y0 - y1 + ry + 2));
    }
    // the wall darkens toward the panel (its foot)
    [[[NSGradient alloc] initWithStartingColor:RGB(0, 0.5) endingColor:RGB(0, 0)] drawInRect:NSMakeRect(cx - rx, y1 + (y0 - y1) * 0.2, 2 * rx, (y0 - y1) * 0.8 + ry) angle:-90];
    CGContextRestoreGState(g);
}
static void StrokeClipEllipse(CGContextRef g, CGFloat cx, CGFloat cy, CGFloat rx, CGFloat ry, CGFloat lw) {
    CGContextAddEllipseInRect(g, CGRectMake(cx - rx, cy - ry, 2 * rx, 2 * ry));
    CGContextSetLineWidth(g, lw); CGContextReplacePathWithStrokedPath(g); CGContextClip(g);
}
static NSImage *KnobBody(CGFloat d) {
    static NSMutableDictionary<NSNumber *, NSImage *> *cache;
    if (!cache) cache = [NSMutableDictionary dictionary];
    NSImage *img = cache[@(d)];
    if (img) return img;
    CGFloat pad = d * 0.75;
    img = [NSImage imageWithSize:NSMakeSize(d + 2 * pad, d + 2 * pad) flipped:NO drawingHandler:^BOOL(NSRect r) {
        CGContextRef g = NSGraphicsContext.currentContext.CGContext;
        CGFloat cx = r.size.width / 2, cy = r.size.height / 2, R = d / 2, K = kKnobK;
        CGFloat yb = cy + kBaseY * R, ys = cy + kSkirtY * R, yt = cy + kTopY * R, Rg = R * kGripR, Rc = R * kCapR;
        double light = 125 * M_PI / 180;
        NSBezierPath *(^ell)(CGFloat, CGFloat, CGFloat) = ^NSBezierPath *(CGFloat x, CGFloat y, CGFloat rr) { return [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x - rr, y - rr * K, 2 * rr, 2 * rr * K)]; };
        // shadows on the panel: soft contact shadow, then the long one away from the light
        [[[NSGradient alloc] initWithStartingColor:RGB(0, 0.65) endingColor:RGB(0, 0)]
            drawFromCenter:NSMakePoint(cx + R * 0.05, yb - R * 0.06) radius:R * 0.9 toCenter:NSMakePoint(cx + R * 0.05, yb - R * 0.06) radius:R * 1.18 options:NSGradientDrawsBeforeStartingLocation];
        CGContextSaveGState(g);
        CGContextSetShadowWithColor(g, CGSizeMake(d * 0.12, -d * 0.2), d * 0.32, RGB(0, 0.8).CGColor);
        [RGB(0x08090a, 1) setFill]; [ell(cx, yb, R) fill];
        CGContextRestoreGState(g);
        // skirt: short wall, then its top, a shallow cone
        KnobWall(g, cx, yb, ys, R, R * K, 0, 0.06);
        NSBezierPath *sk = ell(cx, ys, R);
        [[[NSGradient alloc] initWithColors:@[RGB(0x3a3c40, 1), RGB(0x1d1e21, 1), RGB(0x0f1011, 1)]] drawInBezierPath:sk angle:-55];
        CGContextSaveGState(g); [sk addClip];
        [[[NSGradient alloc] initWithColors:@[RGB(0, 0), RGB(0, 0.4)] atLocations:(CGFloat[]){0.55, 1} colorSpace:NSColorSpace.sRGBColorSpace]
            drawFromCenter:NSMakePoint(cx, ys) radius:0 toCenter:NSMakePoint(cx, ys) radius:R options:0];
        CGContextRestoreGState(g);
        CGContextSaveGState(g); StrokeClipEllipse(g, cx, ys, R - 0.6, (R - 0.6) * K, 1.1);
        [[[NSGradient alloc] initWithStartingColor:RGB(0xffffff, 0.32) endingColor:RGB(0xffffff, 0)] drawInRect:NSMakeRect(cx - R, ys - R, d, d) angle:-60];
        CGContextRestoreGState(g);
        // grip: tall fluted wall casting a shadow on the skirt
        CGContextSaveGState(g); [sk addClip];
        CGContextSetShadowWithColor(g, CGSizeMake(d * 0.05, -d * 0.06), d * 0.08, RGB(0, 0.85).CGColor);
        [RGB(0x0b0c0d, 1) setFill]; [ell(cx, (ys + yt) / 2, Rg) fill];
        CGContextRestoreGState(g);
        int N = MAX(18, (int)lround(d * 0.55));
        KnobWall(g, cx, ys, yt, Rg, Rg * K, N, 0.07);
        // grip top: a narrow chamfered ring around the cap
        NSBezierPath *top = ell(cx, yt, Rg);
        [[[NSGradient alloc] initWithColors:@[RGB(0x2c2e31, 1), RGB(0x18191b, 1), RGB(0x0e0f10, 1)]] drawInBezierPath:top angle:-55];
        CGContextSaveGState(g); StrokeClipEllipse(g, cx, yt, Rg - 0.5, (Rg - 0.5) * K, 1.1);
        [[[NSGradient alloc] initWithColors:@[RGB(0xffffff, 0.45), RGB(0xffffff, 0.05), RGB(0, 0.4)]] drawInRect:NSMakeRect(cx - Rg, yt - Rg, 2 * Rg, 2 * Rg) angle:-60];
        CGContextRestoreGState(g);
        // cap: spun aluminium, slightly domed; brushed rings light up in two lobes (along the light and opposite)
        CGContextSaveGState(g);
        CGContextSetShadowWithColor(g, CGSizeMake(0, -d * 0.012), d * 0.025, RGB(0, 0.9).CGColor);
        [RGB(0x2a2b2d, 1) setFill]; [ell(cx, yt, Rc + 0.9) fill];
        CGContextRestoreGState(g);
        CGContextSaveGState(g); [ell(cx, yt, Rc) addClip];
        CGContextTranslateCTM(g, cx, yt); CGContextScaleCTM(g, 1, K);
        int W = 240;
        for (int i = 0; i < W; i++) {
            double a0 = 2 * M_PI * i / W, a1 = 2 * M_PI * (i + 1) / W, am = (a0 + a1) / 2;
            double l1 = pow(fmax(0, cos(2 * (am - light))), 8), l2 = 0.5 + 0.5 * cos(am - light);
            double v = 0.36 + 0.14 * l2 + 0.38 * l1;
            CGContextSetRGBFillColor(g, v, v * 1.005, v * 1.02, 1);
            CGContextMoveToPoint(g, 0, 0); CGContextAddArc(g, 0, 0, Rc + 1, a0, a1 + 0.004, 0); CGContextClosePath(g); CGContextFillPath(g);
        }
        srand48((long)d);
        for (CGFloat rr = 0.5; rr < Rc; rr += 0.55) {
            double v = drand48();
            CGContextSetStrokeColorWithColor(g, (v > 0.5 ? RGB(0xffffff, 0.06 * (v - 0.5) * 2) : RGB(0, 0.08 * (0.5 - v) * 2)).CGColor);
            CGContextSetLineWidth(g, 0.45); CGContextAddArc(g, 0, 0, rr, 0, 2 * M_PI, 0); CGContextStrokePath(g);
        }
        [[[NSGradient alloc] initWithColors:@[RGB(0xffffff, 0.10), RGB(0, 0), RGB(0, 0.3)] atLocations:(CGFloat[]){0, 0.6, 1} colorSpace:NSColorSpace.sRGBColorSpace]   // dome
            drawFromCenter:NSMakePoint(-Rc * 0.3, Rc * 0.3) radius:0 toCenter:NSZeroPoint radius:Rc options:0];
        CGContextRestoreGState(g);
        CGContextSaveGState(g); StrokeClipEllipse(g, cx, yt, Rc - 0.4, (Rc - 0.4) * K, 1.0);
        [[[NSGradient alloc] initWithColors:@[RGB(0xffffff, 0.6), RGB(0x808080, 0.2), RGB(0, 0.55)]] drawInRect:NSMakeRect(cx - Rc, yt - Rc, 2 * Rc, 2 * Rc) angle:-55];
        CGContextRestoreGState(g);
        return YES;
    }];
    cache[@(d)] = img;
    return img;
}

- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    const chain_key *k = self.info; if (!k || isnan(self.value)) return;
    NSPoint c = self.knobCenter; CGFloat R = self.dia / 2;
    if ([self valueShown]) {                                             // small dark readout plate above the knob
        NSString *vs = Format(self.unit, self.value);
        CGFloat vw = MIN(self.bounds.size.width - 4, [vs sizeWithAttributes:@{NSFontAttributeName: FM(10.5, NSFontWeightSemibold)}].width + 14);
        NSRect pr = NSMakeRect((self.bounds.size.width - vw) / 2, self.bounds.size.height - 17, vw, 16);
        NSBezierPath *pp = [NSBezierPath bezierPathWithRoundedRect:pr xRadius:3 yRadius:3];
        [RGB(0x08090a, 0.92) setFill]; [pp fill]; [RGB(0xffffff, 0.08) setStroke]; pp.lineWidth = 0.6; [pp stroke];
    }
    if (self.alwaysValue) Text(Format(self.unit, self.value), NSMakePoint(self.bounds.size.width / 2, 15), FM(10, NSFontWeightSemibold), self.dim ? kFaint : RGB(0xf3dca0, 1), 1, 0);
    float f = self.frac;
    BOOL bip = !self.labels && k->min < 0 && k->max > 0, sym = bip && k->min == -k->max;
    CGContextRef g = NSGraphicsContext.currentContext.CGContext;
    NSColor *ink = self.dim ? RGB(0x6a6d70, 1) : RGB(0xa9acae, 1);
    NSFont *lf = F(8.5, NSFontWeightMedium);
    if (self.labels) {                                                   // rotary switch: a tick and a name per position
        int n = (int)self.labels.count;
        for (int i = 0; i < n; i++) {
            float tf = i / (float)(n - 1); double a = (225 - 270 * tf) * M_PI / 180;
            BOOL sel = fabsf(tf - f) < 0.01f;
            CGContextSetStrokeColorWithColor(g, (sel && !self.dim ? RGB(0xf3dca0, 1) : ink).CGColor);
            CGContextSetLineWidth(g, 2); CGContextSetLineCap(g, kCGLineCapButt);
            CGContextMoveToPoint(g, c.x + (R + 4) * cos(a), c.y + (R + 4) * sin(a));
            CGContextAddLineToPoint(g, c.x + (R + 9) * cos(a), c.y + (R + 9) * sin(a));
            CGContextStrokePath(g);
            CGFloat rl = R + 14, x = c.x + rl * cos(a), y = c.y + rl * sin(a) - 5;
            int al = cos(a) < -0.3 ? 2 : cos(a) > 0.3 ? 0 : 1;
            Text(self.labels[i], NSMakePoint(x, y), F(8.5, sel ? NSFontWeightBold : NSFontWeightMedium), sel && !self.dim ? RGB(0xf3dca0, 1) : ink, al, 0.4);
        }
    } else {
        {                                                                // scale screen-printed on the panel around every knob
            CGFloat r0 = R + 2.5, big = self.dia >= 50 ? 7 : 4.5, sm = self.dia >= 50 ? 4.5 : 2.8;
            for (int i = 0; i < 11; i++) {
                double a = (225 - 27 * i) * M_PI / 180; BOOL major = i % 5 == 0;
                CGContextSetStrokeColorWithColor(g, (major ? ink : [ink colorWithAlphaComponent:0.75]).CGColor);
                CGContextSetLineWidth(g, major ? 1.6 : 1.1); CGContextSetLineCap(g, kCGLineCapButt);
                CGContextMoveToPoint(g, c.x + r0 * cos(a), c.y + r0 * sin(a));
                CGContextAddLineToPoint(g, c.x + (r0 + (major ? big : sm)) * cos(a), c.y + (r0 + (major ? big : sm)) * sin(a));
                CGContextStrokePath(g);
            }
        }
        CGFloat rl = R + (self.dia >= 50 ? 10 : 8);                      // end values
        if (self.dia >= 34) {
        double a0 = 225 * M_PI / 180, a1 = -45 * M_PI / 180;
        Text(Short(self.unit, k->min, sym), NSMakePoint(c.x + rl * cos(a0) - 2, c.y + rl * sin(a0) - 9), lf, ink, 2, 0);
        Text(Short(self.unit, k->max, sym), NSMakePoint(c.x + rl * cos(a1) + 2, c.y + rl * sin(a1) - 9), lf, ink, 0, 0);
        if (bip && ![self valueShown]) Text(@"−0+", NSMakePoint(c.x, c.y + R + (self.dia >= 50 ? 12 : 8)), F(9, NSFontWeightSemibold), ink, 1, 0.5);
        }
    }
    CGFloat pad = self.dia * 0.75;
    [KnobBody(self.dia) drawInRect:NSMakeRect(c.x - R - pad, c.y - R - pad, self.dia + 2 * pad, self.dia + 2 * pad)];
    double a = (225 - 270 * f) * M_PI / 180;
    CGFloat ca = cos(a), sa = sin(a), K = kKnobK;
    CGFloat ys = c.y + kSkirtY * R, yt = c.y + kTopY * R;
    CGContextSaveGState(g); CGContextSetLineCap(g, kCGLineCapButt);
    // white index painted on the skirt top; where it passes behind the grip, the grip hides it
    CGFloat i0 = R * kGripR + 0.6, i1 = R - 1.0, iw = MAX(1.6, self.dia * 0.065);
    CGContextSaveGState(g);
    CGMutablePathRef clip = CGPathCreateMutable();
    CGPathAddRect(clip, NULL, NSInsetRect(self.bounds, -10, -10));
    CGPathAddEllipseInRect(clip, NULL, CGRectMake(c.x - R * kGripR, yt - R * kGripR * K, 2 * R * kGripR, 2 * R * kGripR * K));
    CGPathAddRect(clip, NULL, CGRectMake(c.x - R * kGripR, yt, 2 * R * kGripR, ys - yt));
    CGContextAddPath(g, clip); CGContextEOClip(g); CGPathRelease(clip);
    CGContextSetStrokeColorWithColor(g, (self.dim ? RGB(0x8a8c8e, 1) : RGB(0xf4f1e8, 1)).CGColor); CGContextSetLineWidth(g, iw);
    CGContextMoveToPoint(g, c.x + i0 * ca, ys + i0 * sa * K); CGContextAddLineToPoint(g, c.x + i1 * ca, ys + i1 * sa * K); CGContextStrokePath(g);
    CGContextRestoreGState(g);
    // engraved line across the grip top and the cap
    CGFloat e0 = R * 0.12, e1 = R * kGripR - 1.2, ew = MAX(1.4, self.dia * 0.05);
    CGContextSetLineCap(g, kCGLineCapRound);
    CGContextSetStrokeColorWithColor(g, RGB(0xffffff, 0.22).CGColor); CGContextSetLineWidth(g, ew + 0.8);
    CGContextMoveToPoint(g, c.x + e0 * ca + 0.3, yt + e0 * sa * K - 0.5); CGContextAddLineToPoint(g, c.x + e1 * ca + 0.3, yt + e1 * sa * K - 0.5); CGContextStrokePath(g);
    CGContextSetStrokeColorWithColor(g, (self.dim ? RGB(0x2a2b2d, 1) : RGB(0x0a0a0b, 1)).CGColor); CGContextSetLineWidth(g, ew);
    CGContextMoveToPoint(g, c.x + e0 * ca, yt + e0 * sa * K); CGContextAddLineToPoint(g, c.x + e1 * ca, yt + e1 * sa * K); CGContextStrokePath(g);
    CGContextRestoreGState(g);
}

- (BOOL)acceptsFirstMouse:(NSEvent *)e { (void)e; return YES; }
- (void)commit:(float)v {
    const chain_key *k = self.info;
    v = fminf(fmaxf(v, k->min), k->max);
    if (v == self.value) return;
    self.value = v;
    if (self.changed) self.changed(self.key, v);
}
- (float)valueForFrac:(float)f {
    if (self.labels) return self.info->min + roundf(fminf(fmaxf(f, 0), 1) * (self.labels.count - 1));
    return ValOf(self.info, self.unit, f);
}
- (void)mouseDown:(NSEvent *)e {
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    if (e.clickCount == 2 && !self.labels && (p.y < 17 || p.y > self.bounds.size.height - 18)) { [self beginEdit]; return; }
    if (e.clickCount == 2 || (e.modifierFlags & NSEventModifierFlagOption)) { [self commit:self.info->def]; return; }
    if (self.labels) {                                                   // a click on a position name jumps there
        NSPoint c = self.knobCenter;
        if (hypot(p.x - c.x, p.y - c.y) > self.dia / 2 + 6) {
            double a = atan2(p.y - c.y, p.x - c.x) * 180 / M_PI; if (a < -90) a += 360;
            [self commit:[self valueForFrac:(float)((225 - a) / 270.0)]]; return;
        }
    }
    _dragY = p.y; _dragFrac = self.frac; _dragging = YES; [self showValue];
    [NSCursor.resizeUpDownCursor push];
}
- (void)mouseDragged:(NSEvent *)e {
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    CGFloat sens = (e.modifierFlags & NSEventModifierFlagShift) ? 1000 : self.labels ? 120 : 220;
    [self commit:[self valueForFrac:_dragFrac + (float)((p.y - _dragY) / sens)]];
}
- (void)mouseUp:(NSEvent *)e { (void)e; if (_dragging) { _dragging = NO; [self showValue]; [NSCursor pop]; } }
- (void)scrollWheel:(NSEvent *)e {
    if (self.labels) {
        static double acc; acc += e.scrollingDeltaY;
        if (fabs(acc) > (e.hasPreciseScrollingDeltas ? 12 : 0.5)) { [self commit:self.value + (acc > 0 ? 1 : -1)]; acc = 0; }
        return;
    }
    float d = (float)e.scrollingDeltaY * (e.hasPreciseScrollingDeltas ? 0.0025f : 0.03f);
    if (e.modifierFlags & NSEventModifierFlagShift) d *= 0.2f;
    [self commit:[self valueForFrac:self.frac + d]];
}
- (void)beginEdit {
    _editing = YES; [self showValue];
    self.valueField.editable = YES; self.valueField.selectable = YES;
    self.valueField.drawsBackground = YES; self.valueField.backgroundColor = RGB(0x0b0c0d, 1);
    [self.window makeFirstResponder:self.valueField];
    [self.valueField selectText:nil];
}
- (void)controlTextDidEndEditing:(NSNotification *)n {
    (void)n;
    _editing = NO;
    self.valueField.editable = NO; self.valueField.selectable = NO; self.valueField.drawsBackground = NO;
    [self commit:Parse(self.unit, self.valueField.stringValue)];
    self.valueField.stringValue = Format(self.unit, self.value);
    [self showValue];
}
@end

// ------------------------------------------------------------------ illuminated push button

@interface MKLed : NSView
@property (copy) NSString *key, *title;
@property (nonatomic) BOOL on;
@property BOOL indicator;           // display only
@property (nonatomic) BOOL stateText;  // a switch: "ON" / "OFF" next to the lamp
@property BOOL momentary;            // a tab: a click reports, the lamp only shows the state
@property uint32_t color;            // lens colour when lit
@property (copy) void (^changed)(NSString *key, BOOL on);
- (void)setTitleText:(NSString *)t;
@end
@implementation MKLed
static NSString *OnText(void) { return @"ON"; }
static NSString *OffText(void) { return @"OFF"; }
- (void)fit {
    NSDictionary *a = @{NSFontAttributeName: F(9.5, NSFontWeightSemibold), NSKernAttributeName: @0.8};
    CGFloat w = 20 + (self.title.length ? ceil([Silk(self.title) sizeWithAttributes:a].width) + 7 : 0);
    if (self.stateText) w += ceil([OffText() sizeWithAttributes:@{NSFontAttributeName: F(8.5, NSFontWeightBold), NSKernAttributeName: @0.6}].width) + (self.title.length ? 8 : 6);
    [self setFrameSize:NSMakeSize(w, 20)];
    [self setNeedsDisplay:YES];
}
- (instancetype)initKey:(NSString *)k title:(NSString *)t {
    if (!(self = [super initWithFrame:NSMakeRect(0, 0, 20, 20)])) return nil;
    _key = k; _title = t; _color = 0xf7d58a;
    [self fit];
    return self;
}
- (void)setStateText:(BOOL)st { _stateText = st; [self fit]; }
- (void)setTitleText:(NSString *)t { self.title = t; [self fit]; }
- (void)setOn:(BOOL)on { if (_on != on) { _on = on; [self setNeedsDisplay:YES]; } }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { (void)e; return YES; }
- (void)drawRect:(NSRect)r {
    (void)r;
    CGFloat cx = 10, cy = 10;
    CGContextRef g = NSGraphicsContext.currentContext.CGContext;
    NSBezierPath *bezel = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 8, cy - 8, 16, 16)];    // chrome bezel
    CGContextSaveGState(g); CGContextSetShadowWithColor(g, CGSizeMake(1, -1.5), 2.5, RGB(0, 0.8).CGColor);
    [[[NSGradient alloc] initWithColors:@[RGB(0xe6e7e8, 1), RGB(0x8d9092, 1), RGB(0x3c3e40, 1)]] drawInBezierPath:bezel angle:-60];
    CGContextRestoreGState(g);
    NSBezierPath *well = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 6.2, cy - 6.2, 12.4, 12.4)];
    [RGB(0x0a0a0b, 1) setFill]; [well fill];
    NSBezierPath *lens = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 5.4, cy - 5.4, 10.8, 10.8)];
    uint32_t c = self.color;
    if (self.on) {
        CGContextSaveGState(g); CGContextSetShadowWithColor(g, CGSizeZero, 8, RGB(c, 0.9).CGColor);
        [RGB(c, 1) setFill]; [lens fill]; CGContextRestoreGState(g);
        [[[NSGradient alloc] initWithColors:@[RGB(0xfffbea, 1), RGB(c, 1), [RGB(c, 1) blendedColorWithFraction:0.4 ofColor:NSColor.blackColor]]]
            drawInBezierPath:lens relativeCenterPosition:NSMakePoint(-0.2, 0.25)];
    } else {
        NSColor *d = [RGB(c, 1) blendedColorWithFraction:0.78 ofColor:NSColor.blackColor];
        [[[NSGradient alloc] initWithStartingColor:[d blendedColorWithFraction:0.2 ofColor:NSColor.whiteColor] endingColor:[d blendedColorWithFraction:0.55 ofColor:NSColor.blackColor]]
            drawInBezierPath:lens relativeCenterPosition:NSMakePoint(-0.2, 0.25)];
    }
    [RGB(0xffffff, self.on ? 0.6 : 0.2) setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 3, cy + 1, 3, 2)] fill];
    CGFloat tx = 24;
    if (self.title.length) {
        Text(Silk(self.title), NSMakePoint(24, 4), F(9.5, NSFontWeightSemibold), self.on ? kText : kDim, 0, 0.8);
        tx += ceil([Silk(self.title) sizeWithAttributes:@{NSFontAttributeName: F(9.5, NSFontWeightSemibold), NSKernAttributeName: @0.8}].width) + 8;
    }
    if (self.stateText) Text(self.on ? OnText() : OffText(), NSMakePoint(tx, 4.5), F(8.5, NSFontWeightBold), self.on ? RGB(0xf3dca0, 1) : kFaint, 0, 0.6);
}
- (void)mouseDown:(NSEvent *)e {
    (void)e;
    if (self.indicator) return;
    if (self.momentary) { if (self.changed) self.changed(self.key, self.on); return; }
    self.on = !self.on;
    if (self.changed) self.changed(self.key, self.on);
}
@end

// ------------------------------------------------------------------ LED bar meter

@interface MKMeter : NSView
@property BOOL vertical, gr;        // gr: gain reduction, lights from the 0 dB end
@property float lo, hi;             // level: dBFS range; gr: 0..hi dB
@property (nonatomic) float value;  // dB
@end
@implementation MKMeter { float _peak; double _peakT, _lt; }
- (instancetype)initWithFrame:(NSRect)f { if ((self = [super initWithFrame:f])) { _lo = -60; _hi = 3; _value = -120; _peak = -120; } return self; }
- (void)setValue:(float)v {
    if (!self.gr) {
        double now = CACurrentMediaTime();
        if (v >= _peak) { _peak = v; _peakT = now; }
        else if (now - _peakT > 1.2) { double dt = fmin(now - _lt, 0.05); _peak = fmaxf(v, _peak - (float)(36 * dt)); }
        _lt = now;
    }
    _value = v; [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)r {
    (void)r;
    NSRect b = self.bounds;
    NSBezierPath *slot = [NSBezierPath bezierPathWithRoundedRect:b xRadius:3 yRadius:3];
    [RGB(0x0a0b0c, 1) setFill]; [slot fill];
    [RGB(0xffffff, 0.05) setStroke]; slot.lineWidth = 0.8; [slot stroke];
    CGFloat len = (self.vertical ? b.size.height : b.size.width) - 6, th = (self.vertical ? b.size.width : b.size.height) - 6;
    int n = MAX(4, (int)floor((len + 1.5) / 4.5)); CGFloat seg = (len - (n - 1) * 1.5) / n;
    float span = self.gr ? self.hi : self.hi - self.lo, step = span / n;
    CGContextRef g = NSGraphicsContext.currentContext.CGContext;
    for (int i = 0; i < n; i++) {
        BOOL lit; uint32_t c;
        if (self.gr) { float db = (i + 0.5f) * step; lit = self.value >= db; c = 0xf2a85a; }
        else {
            float db = self.lo + (i + 1) * step;
            lit = self.value >= db - step * 0.5f || (fabsf(_peak - db) < step * 0.5f && _peak > self.lo + step);
            c = db > -3 ? 0xe0735a : db > -12 ? 0xe9c46a : 0x93b56f;
        }
        CGFloat pos = 3 + i * (seg + 1.5);
        NSRect s;
        if (self.vertical) s = NSMakeRect(3, self.gr ? b.size.height - pos - seg : pos, th, seg);
        else s = NSMakeRect(self.gr ? b.size.width - pos - seg : pos, 3, seg, th);
        NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:s xRadius:1 yRadius:1];
        if (lit) {                                           // lit lens: glow, hot centre
            CGContextSaveGState(g); CGContextSetShadowWithColor(g, CGSizeZero, 4, RGB(c, 0.8).CGColor);
            [RGB(c, 1) setFill]; [p fill]; CGContextRestoreGState(g);
            [[[NSGradient alloc] initWithColors:@[[RGB(c, 1) blendedColorWithFraction:0.55 ofColor:NSColor.whiteColor], RGB(c, 1), [RGB(c, 1) blendedColorWithFraction:0.3 ofColor:NSColor.blackColor]]]
                drawInBezierPath:p relativeCenterPosition:NSZeroPoint];
        } else {                                             // dark tinted lens
            [[[NSGradient alloc] initWithStartingColor:[RGB(c, 1) blendedColorWithFraction:0.82 ofColor:NSColor.blackColor] endingColor:[RGB(c, 1) blendedColorWithFraction:0.92 ofColor:NSColor.blackColor]] drawInBezierPath:p angle:-90];
        }
        NSRect hl = self.vertical ? NSMakeRect(s.origin.x + 0.5, NSMaxY(s) - 1.2, s.size.width - 1, 0.8) : NSMakeRect(s.origin.x + 0.5, NSMaxY(s) - 1.2, s.size.width - 1, 0.8);
        [RGB(0xffffff, lit ? 0.45 : 0.07) setFill]; FillOver(hl);   // lens top edge
    }
}
@end

// ------------------------------------------------------------------ VU meter
// A panel meter seen through its glass: thick black bezel, a cream scale set back in the
// window and lit by a lamp behind its top centre (warm hot spot, darker corners), printed scale
// with a second thin arc, the needle casting a soft shadow on the scale, a black arched shroud
// over the pivot, and the glass catching the light. Mode 0 = gain reduction (20 15 12 9 6 3 0,
// rests at 0 on the right), mode 1 = output on a VU scale. The scale and the overlay are cached
// images; a frame only draws the needle between them.

@interface MKVU : NSView
@property (nonatomic) int mode;      // 0 gain reduction, 1 output level
@property float target;              // GR dB (mode 0) or VU dB (mode 1)
@property (nonatomic, copy) NSString *caption;
@property (nonatomic) BOOL lamp;     // backlight on
- (void)step:(double)dt;
@end
static NSImage *Rasterized(NSImage *img, CGFloat px) {
    NSSize sz = img.size;
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:(NSInteger)ceil(sz.width * px) pixelsHigh:(NSInteger)ceil(sz.height * px)
        bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    if (!rep) return img;
    rep.size = sz;
    [NSGraphicsContext saveGraphicsState];
    [NSGraphicsContext setCurrentContext:[NSGraphicsContext graphicsContextWithBitmapImageRep:rep]];
    [img drawInRect:NSMakeRect(0, 0, sz.width, sz.height)];
    [NSGraphicsContext restoreGraphicsState];
    NSImage *out = [[NSImage alloc] initWithSize:sz]; [out addRepresentation:rep];
    return out;
}
@implementation MKVU { double _x, _v, _drawnX; NSImage *_face, *_over; NSSize _cacheFor; int _cacheMode; BOOL _cacheLamp; CGFloat _cachePx; NSMutableDictionary *_memo; }
static const double kSweep = 40;     // degrees each side
static double VUPos(double vu) { return (pow(10, vu / 20) - 0.1) / (pow(10, 3 / 20.0) - 0.1); }
static double GRPos(double gr) {      // labels 20 15 12 9 6 3 0 evenly spaced
    static const double v[] = {20, 15, 12, 9, 6, 3, 0};
    if (gr >= 20) return -(gr - 20) / 30.0;
    for (int i = 0; i < 6; i++) if (gr <= v[i] && gr >= v[i + 1]) return (i + (v[i] - gr) / (v[i] - v[i + 1])) / 6.0;
    return 1;
}
- (instancetype)initWithFrame:(NSRect)f { if ((self = [super initWithFrame:f])) { _x = _drawnX = 1; } return self; }
- (double)pos:(double)v { return self.mode == 0 ? GRPos(fmax(v, 0)) : VUPos(fmax(fmin(v, 4.5), -26)); }
- (void)setMode:(int)m { if (_mode != m) { _mode = m; _face = nil; [self setNeedsDisplay:YES]; } }
- (void)setLamp:(BOOL)l { if (_lamp != l) { _lamp = l; _face = nil; [self setNeedsDisplay:YES]; } }
- (void)setCaption:(NSString *)c { _caption = [c copy]; }
- (NSRect)faceRect { NSRect b = self.bounds; CGFloat m = MAX(11, b.size.height * 0.085); return NSMakeRect(m * 1.25, m * 1.1, b.size.width - 2.5 * m, b.size.height - m * 2.2); }
- (CGFloat)scaleR {                  // the whole scale with its numbers fits the window
    NSRect fr = self.faceRect; CGFloat W = fr.size.width, H = fr.size.height;
    return fmin(H * 1.12, (W / 2 * 0.84) / sin(kSweep * M_PI / 180) - H * 0.16);
}
- (NSPoint)pivot { NSRect fr = self.faceRect; return NSMakePoint(NSMidX(fr), fr.origin.y + fr.size.height * 0.60 - self.scaleR); }
- (void)step:(double)dt {
    double t = [self pos:self.target];
    const double w = 13.5, z = 0.78; int sub = 4; double h = dt / sub;     // ~300 ms rise, ~1.5 % overshoot
    for (int i = 0; i < sub; i++) {
        double a = w * w * (t - _x) - 2 * z * w * _v;
        _v += a * h; _x += _v * h;
        if (_x < -0.05) { _x = -0.05; _v = -_v * 0.25; }               // end stops
        if (_x > 1.05) { _x = 1.05; _v = -_v * 0.25; }
    }
    if (fabs(_x - _drawnX) > 0.0004) [self setNeedsDisplay:YES];       // idle needle: no redraw
}
- (void)cache {
    NSRect fr = self.faceRect;
    CGFloat pxNow = MAX(1, [self convertSizeToBacking:NSMakeSize(1, 1)].width);
    if (_face && NSEqualSizes(_cacheFor, self.bounds.size) && _cacheMode == self.mode && _cacheLamp == self.lamp && _cachePx == pxNow) return;
    _cachePx = pxNow;
    _cacheFor = self.bounds.size; _cacheMode = self.mode; _cacheLamp = self.lamp;
    // Pages switch the lamp and the mode back and forth: keep each look once built, per size.
    NSString *key = [NSString stringWithFormat:@"%.0fx%.0f-%d-%d-%.2f", _cacheFor.width, _cacheFor.height, _cacheMode, _cacheLamp,
                     MAX(1, [self convertSizeToBacking:NSMakeSize(1, 1)].width)];   // pixel scale: window zoom and screen
    if (!_memo) _memo = [NSMutableDictionary dictionary];
    NSArray *hit = _memo[key];
    if (hit) { _face = hit[0]; _over = hit[1]; return; }
    if (_memo.count > 8) [_memo removeAllObjects];
    int mode = self.mode; BOOL lamp = self.lamp;
    CGFloat W = fr.size.width, H = fr.size.height, Rs = self.scaleR;
    NSPoint pv = NSMakePoint(W / 2, H * 0.60 - Rs);
    _face = [NSImage imageWithSize:fr.size flipped:NO drawingHandler:^BOOL(NSRect r) {
        (void)r;
        CGContextRef g = NSGraphicsContext.currentContext.CGContext;
        [RGB(0xe6d8b8, 1) setFill]; FillOver(NSMakeRect(0, 0, W, H));       // cream card
        [[[NSGradient alloc] initWithColors:@[RGB(0xf1e6c9, 0.9), RGB(0xe6d8b8, 0), RGB(0x000000, 0)]]  // paper tone
            drawFromCenter:NSMakePoint(W / 2, H * 0.55) radius:0 toCenter:NSMakePoint(W / 2, H * 0.55) radius:W * 0.6 options:0];
        NSPoint (^at)(double, CGFloat) = ^NSPoint(double p, CGFloat rad) { double an = (-kSweep + 2 * kSweep * p) * M_PI / 180; return NSMakePoint(pv.x + rad * sin(an), pv.y + rad * cos(an)); };
        NSColor *ink = RGB(0x1d1b17, 1), *red = RGB(0xb8322a, 1);
        void (^arc)(CGFloat, double, double, CGFloat, NSColor *) = ^(CGFloat rad, double p0, double p1, CGFloat lw, NSColor *c) {
            CGContextSetStrokeColorWithColor(g, c.CGColor); CGContextSetLineWidth(g, lw); CGContextSetLineCap(g, kCGLineCapButt);
            for (int i = 0; i <= 90; i++) { NSPoint q = at(p0 + (p1 - p0) * i / 90.0, rad); if (i == 0) CGContextMoveToPoint(g, q.x, q.y); else CGContextAddLineToPoint(g, q.x, q.y); }
            CGContextStrokePath(g);
        };
        void (^tick)(double, CGFloat, CGFloat, CGFloat, NSColor *) = ^(double p, CGFloat r0, CGFloat r1, CGFloat lw, NSColor *c) {
            NSPoint a = at(p, r0), b = at(p, r1);
            CGContextSetStrokeColorWithColor(g, c.CGColor); CGContextSetLineWidth(g, lw);
            CGContextMoveToPoint(g, a.x, a.y); CGContextAddLineToPoint(g, b.x, b.y); CGContextStrokePath(g);
        };
        // printed like a real meter card: a geometric face (Futura) and fine lines
        NSFont *nf = [NSFont fontWithName:@"Futura-Medium" size:MAX(8.5, H * 0.115)] ?: [NSFont systemFontOfSize:MAX(8.5, H * 0.115) weight:NSFontWeightMedium];
        CGFloat lw = MAX(1.0, H * 0.0135);
        arc(Rs, 0, 1, lw, ink);
        arc(Rs - H * 0.06, 0.08, 0.92, MAX(0.8, lw * 0.5), ink);              // the thin inner arc
        if (mode == 0) {
            const int v[] = {20, 15, 12, 9, 6, 3, 0};
            for (int i = 0; i < 7; i++) {
                double p = i / 6.0;
                tick(p, Rs - lw / 2, Rs + H * 0.095, lw, ink);
                if (i < 6) tick((i + 0.5) / 6.0, Rs, Rs + H * 0.05, lw * 0.6, ink);
                NSPoint t = at(p, Rs + H * 0.15);
                Text([NSString stringWithFormat:@"%d", v[i]], NSMakePoint(t.x, t.y - H * 0.01), nf, ink, 1, 0);
            }
            NSFont *gf = [NSFont fontWithName:@"Futura-Bold" size:MAX(8, H * 0.105)] ?: [NSFont systemFontOfSize:MAX(8, H * 0.105) weight:NSFontWeightBold];
            CGFloat gy = pv.y + Rs - H * 0.22;
            Text(@"GR", NSMakePoint(W / 2, gy), gf, red, 1, 0.5);
            [red setFill]; FillOver(NSMakeRect(W / 2 - H * 0.1, gy - H * 0.03, H * 0.2, MAX(0.8, H * 0.008)));
        } else {
            arc(Rs + lw * 1.6, VUPos(0), 1, lw * 2.6, red);
            const int v[] = {-20, -10, -7, -5, -3, -1, 0, 1, 3};
            for (int i = 0; i < 9; i++) {
                double p = VUPos(v[i]); NSColor *c = v[i] > 0 ? red : ink;
                tick(p, Rs - lw / 2, Rs + H * (v[i] % 5 == 0 || v[i] == -3 ? 0.095 : 0.065), lw, c);
                NSPoint t = at(p, Rs + H * 0.15);
                Text([NSString stringWithFormat:@"%d", abs(v[i])], NSMakePoint(t.x, t.y - H * 0.01), nf, c, 1, 0);
            }
            NSFont *gf = [NSFont fontWithName:@"Futura-Bold" size:MAX(8, H * 0.105)] ?: [NSFont systemFontOfSize:MAX(8, H * 0.105) weight:NSFontWeightBold];
            Text(@"VU", NSMakePoint(W / 2, pv.y + Rs - H * 0.22), gf, ink, 1, 0.5);
        }
        if (lamp) {                                                             // lamp behind the top centre
            CGContextSaveGState(g); CGContextSetBlendMode(g, kCGBlendModeMultiply);
            [[[NSGradient alloc] initWithColors:@[RGB(0xffffff, 1), RGB(0xf2e2bd, 1), RGB(0xb59c72, 1), RGB(0x6e5d43, 1)]
                                    atLocations:(CGFloat[]){0, 0.35, 0.75, 1} colorSpace:NSColorSpace.sRGBColorSpace]
                drawFromCenter:NSMakePoint(W / 2, H * 1.02) radius:0 toCenter:NSMakePoint(W / 2, H * 0.9) radius:W * 0.72 options:NSGradientDrawsAfterEndingLocation];
            CGContextRestoreGState(g);
            CGContextSaveGState(g); CGContextSetBlendMode(g, kCGBlendModeScreen);
            [[[NSGradient alloc] initWithColors:@[RGB(0xfff1c4, 0.95), RGB(0xffd98a, 0.35), RGB(0xffc860, 0)]
                                    atLocations:(CGFloat[]){0, 0.4, 1} colorSpace:NSColorSpace.sRGBColorSpace]
                drawFromCenter:NSMakePoint(W / 2, H * 1.0) radius:0 toCenter:NSMakePoint(W / 2, H * 1.0) radius:H * 0.42 options:0];
            CGContextRestoreGState(g);
        } else {                                                                // unlit: grey and dim
            [RGB(0x2a2620, 0.62) setFill]; FillOver(NSMakeRect(0, 0, W, H));
        }
        [[[NSGradient alloc] initWithColors:@[RGB(0, 0), RGB(0x3a2c18, 0.35)] atLocations:(CGFloat[]){0.55, 1} colorSpace:NSColorSpace.sRGBColorSpace]   // the housing shades the card edges
            drawFromCenter:NSMakePoint(W / 2, H * 0.6) radius:0 toCenter:NSMakePoint(W / 2, H * 0.6) radius:W * 0.62 options:NSGradientDrawsAfterEndingLocation];
        srand48(11);                                                            // paper grain
        for (int i = 0; i < (int)(W * H / 14); i++) {
            double v = drand48();
            CGContextSetFillColorWithColor(g, (v > 0.5 ? RGB(0xffffff, 0.05) : RGB(0x5a4a30, 0.06)).CGColor);
            CGContextFillRect(g, CGRectMake(drand48() * W, drand48() * H, 0.7, 0.7));
        }
        return YES;
    }];
    _over = [NSImage imageWithSize:self.bounds.size flipped:NO drawingHandler:^BOOL(NSRect rb) {
        CGContextRef g = NSGraphicsContext.currentContext.CGContext;
        NSRect f = fr;
        CGContextSaveGState(g); CGContextClipToRect(g, f);
        // shroud over the pivot: a broad black arch
        NSBezierPath *sh = [NSBezierPath bezierPath];
        [sh moveToPoint:NSMakePoint(f.origin.x - 2, f.origin.y - 2)];
        [sh lineToPoint:NSMakePoint(f.origin.x - 2, f.origin.y + H * 0.07)];
        [sh curveToPoint:NSMakePoint(NSMidX(f), f.origin.y + H * 0.31) controlPoint1:NSMakePoint(f.origin.x + W * 0.18, f.origin.y + H * 0.22) controlPoint2:NSMakePoint(NSMidX(f) - W * 0.22, f.origin.y + H * 0.31)];
        [sh curveToPoint:NSMakePoint(NSMaxX(f) + 2, f.origin.y + H * 0.07) controlPoint1:NSMakePoint(NSMidX(f) + W * 0.22, f.origin.y + H * 0.31) controlPoint2:NSMakePoint(NSMaxX(f) - W * 0.18, f.origin.y + H * 0.22)];
        [sh lineToPoint:NSMakePoint(NSMaxX(f) + 2, f.origin.y - 2)]; [sh closePath];
        CGContextSaveGState(g); CGContextSetShadowWithColor(g, CGSizeMake(0, 2), 5, RGB(0, 0.55).CGColor);
        [[[NSGradient alloc] initWithStartingColor:RGB(0x1d1e20, 1) endingColor:RGB(0x0b0b0c, 1)] drawInBezierPath:sh angle:-90];
        CGContextRestoreGState(g);
        CGContextSaveGState(g); [sh addClip];                                   // its rounded top edge catches the lamp
        NSBezierPath *rim = [sh copy]; rim.lineWidth = 2.2; [RGB(0xffe7b0, self.lamp ? 0.16 : 0.05) setStroke]; [rim stroke];
        CGContextRestoreGState(g);
        {                                                                       // zero-adjust screw on the shroud
            CGFloat zr = MAX(3, H * 0.045), zx = NSMidX(f), zy = f.origin.y + H * 0.13;
            NSBezierPath *z = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(zx - zr, zy - zr, 2 * zr, 2 * zr)];
            [[[NSGradient alloc] initWithStartingColor:RGB(0x55575a, 1) endingColor:RGB(0x1a1b1c, 1)] drawInBezierPath:z angle:-60];
            [RGB(0, 0.8) setStroke]; z.lineWidth = 0.6; [z stroke];
            CGContextSaveGState(g); CGContextTranslateCTM(g, zx, zy); CGContextRotateCTM(g, 0.5);
            [RGB(0x050505, 1) setFill]; FillOver(NSMakeRect(-zr * 0.8, -zr * 0.14, zr * 1.6, zr * 0.28));
            CGContextRestoreGState(g);
        }
        // the window is set back: shadow of the bezel on the scale
        [[[NSGradient alloc] initWithStartingColor:RGB(0, 0.62) endingColor:RGB(0, 0)] drawInRect:NSMakeRect(f.origin.x, NSMaxY(f) - H * 0.13, W, H * 0.13) angle:-90];
        [[[NSGradient alloc] initWithStartingColor:RGB(0, 0.45) endingColor:RGB(0, 0)] drawInRect:NSMakeRect(f.origin.x, f.origin.y, W * 0.05, H) angle:0];
        [[[NSGradient alloc] initWithStartingColor:RGB(0, 0.45) endingColor:RGB(0, 0)] drawInRect:NSMakeRect(NSMaxX(f) - W * 0.05, f.origin.y, W * 0.05, H) angle:180];
        // glass: a soft diagonal sheen and a bright lower edge
        NSBezierPath *sheen = [NSBezierPath bezierPath];
        [sheen moveToPoint:NSMakePoint(f.origin.x, NSMaxY(f))];
        [sheen lineToPoint:NSMakePoint(f.origin.x + W * 0.46, NSMaxY(f))];
        [sheen lineToPoint:NSMakePoint(f.origin.x + W * 0.16, f.origin.y)];
        [sheen lineToPoint:NSMakePoint(f.origin.x, f.origin.y)]; [sheen closePath];
        [[[NSGradient alloc] initWithStartingColor:RGB(0xffffff, 0.10) endingColor:RGB(0xffffff, 0.0)] drawInBezierPath:sheen angle:-20];
        [[[NSGradient alloc] initWithStartingColor:RGB(0xffffff, 0.0) endingColor:RGB(0xffffff, 0.06)] drawInRect:NSMakeRect(f.origin.x, f.origin.y, W, H * 0.5) angle:-90];
        // curved glass: a broad soft reflection of the room light and a thin streak near the top
        NSBezierPath *refl = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(f.origin.x - W * 0.2, NSMaxY(f) - H * 0.42, W * 1.4, H * 0.75)];
        CGContextSaveGState(g); [refl addClip];
        [[[NSGradient alloc] initWithStartingColor:RGB(0xffffff, 0.07) endingColor:RGB(0xffffff, 0.0)] drawInRect:NSMakeRect(f.origin.x, NSMaxY(f) - H * 0.42, W, H * 0.42) angle:-90];
        CGContextRestoreGState(g);
        NSBezierPath *streak = [NSBezierPath bezierPath];
        [streak moveToPoint:NSMakePoint(f.origin.x + W * 0.06, NSMaxY(f) - H * 0.07)];
        [streak curveToPoint:NSMakePoint(NSMaxX(f) - W * 0.3, NSMaxY(f) - H * 0.06) controlPoint1:NSMakePoint(f.origin.x + W * 0.25, NSMaxY(f) - H * 0.03) controlPoint2:NSMakePoint(NSMaxX(f) - W * 0.45, NSMaxY(f) - H * 0.03)];
        streak.lineWidth = MAX(1, H * 0.012); streak.lineCapStyle = NSLineCapStyleRound;
        [RGB(0xffffff, 0.16) setStroke]; [streak stroke];
        CGContextRestoreGState(g);
        // bezel: black frame around the window, rounded, lit from above
        NSBezierPath *outer = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(rb, 1, 1) xRadius:7 yRadius:7];
        NSBezierPath *win = [NSBezierPath bezierPathWithRoundedRect:f xRadius:5 yRadius:5];
        NSBezierPath *frame = [outer copy]; [frame appendBezierPath:[win bezierPathByReversingPath]];
        [[[NSGradient alloc] initWithColors:@[RGB(0x2a2b2d, 1), RGB(0x151617, 1), RGB(0x0c0c0d, 1)]] drawInBezierPath:frame angle:-90];
        CGContextSaveGState(g); [win addClip];                                  // inner lip of the window
        NSBezierPath *lip = [win copy]; lip.lineWidth = 3; [RGB(0x000000, 0.9) setStroke]; [lip stroke];
        CGContextRestoreGState(g);
        NSBezierPath *ol = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(rb, 1.5, 1.5) xRadius:6.5 yRadius:6.5];
        CGContextSaveGState(g); [ol addClip];
        [[[NSGradient alloc] initWithStartingColor:RGB(0xffffff, 0.16) endingColor:RGB(0xffffff, 0)] drawInRect:NSMakeRect(0, NSMaxY(rb) - 3, rb.size.width, 3) angle:-90];
        CGContextRestoreGState(g);
        [RGB(0x000000, 0.9) setStroke]; outer.lineWidth = 1; [outer stroke];
        // chamfer of the window opening: the lower edge faces the light
        NSBezierPath *ch = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(f, -1.5, -1.5) xRadius:6 yRadius:6]; ch.lineWidth = 1.2;
        CGContextSaveGState(g); CGContextAddPath(g, CGPathCreateWithRoundedRect(NSInsetRect(f, -1.5, -1.5), 6, 6, NULL)); CGContextSetLineWidth(g, 1.4); CGContextReplacePathWithStrokedPath(g); CGContextClip(g);
        [[[NSGradient alloc] initWithColors:@[RGB(0, 0.8), RGB(0x777777, 0.25), RGB(0xffffff, 0.28)]] drawInRect:NSInsetRect(f, -3, -3) angle:-90];
        CGContextRestoreGState(g); (void)ch;
        // four screws holding the meter in the panel
        CGFloat sm = fmin(f.origin.x, rb.size.height - NSMaxY(f)) / 2 + 1, sr = MAX(2.6, rb.size.height * 0.02);
        for (int i = 0; i < 4; i++) {
            CGFloat sx = (i & 1) ? rb.size.width - sm - 1 : sm + 1, sy = (i & 2) ? rb.size.height - sm - 1 : sm + 1;
            NSBezierPath *sc = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(sx - sr, sy - sr, 2 * sr, 2 * sr)];
            CGContextSaveGState(g); CGContextSetShadowWithColor(g, CGSizeMake(0.4, -0.8), 1, RGB(0, 0.9).CGColor);
            [[[NSGradient alloc] initWithStartingColor:RGB(0x8a8d90, 1) endingColor:RGB(0x2a2b2d, 1)] drawInBezierPath:sc angle:-60];
            CGContextRestoreGState(g);
            [RGB(0x0a0a0a, 0.95) setFill];
            CGContextSaveGState(g); CGContextTranslateCTM(g, sx, sy); CGContextRotateCTM(g, 0.4 + i * 0.7);
            FillOver(NSMakeRect(-sr * 0.75, -sr * 0.13, sr * 1.5, sr * 0.26)); FillOver(NSMakeRect(-sr * 0.13, -sr * 0.75, sr * 0.26, sr * 1.5));
            CGContextRestoreGState(g);
        }
        return YES;
    }];
}
- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    [self cache];
    CGFloat px = MAX(1, [self convertSizeToBacking:NSMakeSize(1, 1)].width);
    NSString *memoKey = [NSString stringWithFormat:@"%.0fx%.0f-%d-%d-%.2f", _cacheFor.width, _cacheFor.height, _cacheMode, _cacheLamp, px];
    if (_face && _over && !_memo[memoKey]) {                 // render the drawing handlers once into bitmaps at the real pixel scale
        _face = Rasterized(_face, px); _over = Rasterized(_over, px);
        _memo[memoKey] = @[_face, _over];
    }
    NSRect b = self.bounds, fr = self.faceRect;
    CGContextRef g = NSGraphicsContext.currentContext.CGContext;
    CGContextSaveGState(g); CGContextSetShadowWithColor(g, CGSizeMake(2, -4), 9, RGB(0, 0.7).CGColor);   // meter body on the panel
    [RGB(0x0c0c0d, 1) setFill]; [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 1, 1) xRadius:7 yRadius:7] fill];
    CGContextRestoreGState(g);
    [_face drawInRect:fr];
    _drawnX = _x;
    NSPoint pv = self.pivot; double an = (-kSweep + 2 * kSweep * _x) * M_PI / 180; CGFloat L = self.scaleR + fr.size.height * 0.07;
    CGContextSaveGState(g); CGContextClipToRect(g, fr);
    CGContextSetLineCap(g, kCGLineCapRound);
    CGContextSaveGState(g);                                                     // shadow of the needle on the scale
    CGContextSetShadowWithColor(g, CGSizeMake(fr.size.height * 0.035, -fr.size.height * 0.05), 2.2, RGB(0x000000, self.lamp ? 0.38 : 0.2).CGColor);
    {                                                                           // tapered needle: broad at the pivot, fine at the tip
        CGFloat w0 = MAX(1.6, fr.size.height * 0.022), w1 = MAX(0.7, fr.size.height * 0.007);
        CGFloat ux = sin(an), uy = cos(an), nx = -uy, ny = ux;
        CGContextMoveToPoint(g, pv.x + nx * w0 / 2, pv.y + ny * w0 / 2);
        CGContextAddLineToPoint(g, pv.x + ux * L + nx * w1 / 2, pv.y + uy * L + ny * w1 / 2);
        CGContextAddLineToPoint(g, pv.x + ux * L - nx * w1 / 2, pv.y + uy * L - ny * w1 / 2);
        CGContextAddLineToPoint(g, pv.x - nx * w0 / 2, pv.y - ny * w0 / 2);
        CGContextClosePath(g); CGContextSetFillColorWithColor(g, RGB(0x0d0d0d, 1).CGColor); CGContextFillPath(g);
    }
    CGContextRestoreGState(g);
    CGContextRestoreGState(g);
    [_over drawInRect:b];
}
@end

// ------------------------------------------------------------------ recessed display

@interface MKScreen : NSView
@property (copy) chain_params *(^params)(void);
@property (copy) void (^changed)(NSString *key, float v);
- (void)drawContent:(NSRect)r;
@end
@implementation MKScreen
- (BOOL)acceptsFirstMouse:(NSEvent *)e { (void)e; return YES; }
- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    NSRect b = self.bounds;
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 0.5, 0.5) xRadius:7 yRadius:7];
    [[[NSGradient alloc] initWithStartingColor:RGB(0x0c0d0e, 1) endingColor:RGB(0x060707, 1)] drawInBezierPath:p angle:-90];
    CGContextRef g = NSGraphicsContext.currentContext.CGContext;
    CGContextSaveGState(g); [p addClip];
    [self drawContent:NSInsetRect(b, 1, 1)];
    // set back behind glass: shadow of the frame, a soft diagonal sheen, the glass edge catching light
    [[[NSGradient alloc] initWithStartingColor:RGB(0, 0.6) endingColor:RGB(0, 0)] drawInRect:NSMakeRect(0, NSMaxY(b) - 10, b.size.width, 10) angle:-90];
    [[[NSGradient alloc] initWithStartingColor:RGB(0, 0.35) endingColor:RGB(0, 0)] drawInRect:NSMakeRect(0, 0, 8, b.size.height) angle:0];
    [[[NSGradient alloc] initWithStartingColor:RGB(0, 0.35) endingColor:RGB(0, 0)] drawInRect:NSMakeRect(b.size.width - 8, 0, 8, b.size.height) angle:180];
    NSBezierPath *sheen = [NSBezierPath bezierPath];
    [sheen moveToPoint:NSMakePoint(0, NSMaxY(b))]; [sheen lineToPoint:NSMakePoint(b.size.width * 0.42, NSMaxY(b))];
    [sheen lineToPoint:NSMakePoint(b.size.width * 0.22, 0)]; [sheen lineToPoint:NSMakePoint(0, 0)]; [sheen closePath];
    [[[NSGradient alloc] initWithStartingColor:RGB(0xffffff, 0.045) endingColor:RGB(0xffffff, 0.0)] drawInBezierPath:sheen angle:-25];
    [[[NSGradient alloc] initWithStartingColor:RGB(0xffffff, 0.035) endingColor:RGB(0xffffff, 0)] drawInRect:NSMakeRect(0, 0, b.size.width, b.size.height * 0.35) angle:90];
    CGContextRestoreGState(g);
    [RGB(0x000000, 0.9) setStroke]; p.lineWidth = 1; [p stroke];
    NSBezierPath *lip = [NSBezierPath bezierPath];
    [lip moveToPoint:NSMakePoint(7, 0.5)]; [lip lineToPoint:NSMakePoint(b.size.width - 7, 0.5)];
    [RGB(0xffffff, 0.07) setStroke]; lip.lineWidth = 1; [lip stroke];
}
- (void)drawContent:(NSRect)r { (void)r; }
@end

static double BQMag(const fx_biquad *f, double w) {
    double c1 = cos(w), s1 = sin(w), c2 = cos(2 * w), s2 = sin(2 * w);
    double nr = f->b0 + f->b1 * c1 + f->b2 * c2, ni = -(f->b1 * s1 + f->b2 * s2);
    double dr = 1 + f->a1 * c1 + f->a2 * c2, di = -(f->a1 * s1 + f->a2 * s2);
    return sqrt((nr * nr + ni * ni) / (dr * dr + di * di));
}

// ---- EQ display: 6 bands (own type, colour, dynamics) + high-pass and low-pass at the ends
// Index: 0..5 bands, 6 high-pass, 7 low-pass.
static NSColor *BandColor(int i) {
    static const uint32_t c[] = {0xe38b5b, 0xc9c35c, 0x5fbcaa, 0x6aa2e3, 0xa088e3, 0xe0708f, 0xdcd8cc, 0xdcd8cc};
    return RGB(c[i < 0 || i > 7 ? 7 : i], 1);
}
static NSString *BandName(int i) {
    if (i == 6) return @"HIGH-PASS";
    if (i == 7) return @"LOW-PASS";
    return [NSString stringWithFormat:@"BAND %d", i + 1];
}
static NSString *BandKey(int i, NSString *field) {
    if (i == 6) return [@"hpf." stringByAppendingString:field];
    if (i == 7) return [@"lpf." stringByAppendingString:field];
    return [NSString stringWithFormat:@"eq%d.%@", i + 1, field];
}
static float BandOn(const chain_params *p, int i) { return i == 6 ? p->hpf_on : i == 7 ? p->lpf_on : p->eq_on[i]; }

@interface MKEQ : MKScreen
@property (nonatomic) int sel;
@property float *spec, *hold; @property int specN; @property BOOL showSpec, showHold;
@property float *dyn;                // live dynamic gain change per band (dB), from the meters
@property (copy) void (^selChanged)(int i);
@end
@implementation MKEQ { int _drag, _hover; NSTrackingArea *_ta; }
- (instancetype)initWithFrame:(NSRect)f { if ((self = [super initWithFrame:f])) { _sel = 1; _drag = -1; _hover = -1; } return self; }
- (void)setSel:(int)s { _sel = s; [self setNeedsDisplay:YES]; }
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_ta) [self removeTrackingArea:_ta];
    _ta = [[NSTrackingArea alloc] initWithRect:self.bounds options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow owner:self userInfo:nil];
    [self addTrackingArea:_ta];
}
- (NSRect)plot { NSRect b = self.bounds; return NSMakeRect(34, 22, b.size.width - 46, b.size.height - 48); }
- (CGFloat)xOf:(double)hz { NSRect p = self.plot; return p.origin.x + log(hz / 16) / log(21000 / 16.0) * p.size.width; }
- (double)hzOf:(CGFloat)x { NSRect p = self.plot; return 16 * pow(21000 / 16.0, (x - p.origin.x) / p.size.width); }
- (CGFloat)yOf:(double)db { NSRect p = self.plot; return NSMidY(p) + db / 19.5 * p.size.height / 2; }
- (double)dbOf:(CGFloat)y { NSRect p = self.plot; return (y - NSMidY(p)) / (p.size.height / 2) * 19.5; }
- (float)liveDb:(int)i p:(chain_params *)p { return p->eq_db[i] + (self.dyn && p->eq_range[i] != 0 ? self.dyn[i] : 0); }
- (NSPoint)node:(int)i p:(chain_params *)p {
    if (i == 6) return NSMakePoint([self xOf:p->hpf_hz], [self yOf:0]);
    if (i == 7) return NSMakePoint([self xOf:p->lpf_hz], [self yOf:0]);
    return NSMakePoint([self xOf:p->eq_hz[i]], [self yOf:p->eq_db[i]]);
}
#define EQ_PTS 240
// Response of every stage at EQ_PTS+1 points: per band (dB), the whole static curve and the live one.
- (void)curves:(chain_params *)p band:(double (*)[EQ_PTS + 1])band total:(double *)tot live:(double *)live {
    double rate = 48000;
    fx_biquad hp[4], lp[4], bq[CHAIN_BANDS], bl[CHAIN_BANDS];
    int nh = chain_sections(p->hpf_slope), nl = chain_sections(p->lpf_slope);
    for (int k = 0; k < nh; k++) fx_highpass(&hp[k], rate, p->hpf_hz, chain_bw_q(nh, k));
    for (int k = 0; k < nl; k++) chain_lowpass(&lp[k], rate, fmin(p->lpf_hz, 0.45 * rate), chain_bw_q(nl, k));
    for (int b = 0; b < CHAIN_BANDS; b++) {
        int ty = (int)(p->eq_type[b] + 0.5f); double hz = fmin(p->eq_hz[b], 0.45 * rate);
        chain_band(&bq[b], rate, ty, hz, p->eq_q[b], p->eq_db[b]);
        chain_band(&bl[b], rate, ty, hz, p->eq_q[b], [self liveDb:b p:p]);
    }
    NSRect pl = self.plot;
    for (int i = 0; i <= EQ_PTS; i++) {
        double w = 2 * M_PI * [self hzOf:pl.origin.x + pl.size.width * i / EQ_PTS] / rate, t = 0, l = 0;
        if (p->hpf_on > 0.5f) for (int k = 0; k < nh; k++) t += 20 * log10(BQMag(&hp[k], w) + 1e-12);
        if (p->lpf_on > 0.5f) for (int k = 0; k < nl; k++) t += 20 * log10(BQMag(&lp[k], w) + 1e-12);
        l = t;
        for (int b = 0; b < CHAIN_BANDS; b++) {
            band[b][i] = 20 * log10(BQMag(&bq[b], w) + 1e-12);
            if (p->eq_on[b] > 0.5f) { t += band[b][i]; l += 20 * log10(BQMag(&bl[b], w) + 1e-12); }
        }
        tot[i] = t; live[i] = l;
    }
}
- (void)drawContent:(NSRect)r {
    (void)r;
    chain_params *p = self.params ? self.params() : NULL; if (!p) return;
    NSRect pl = self.plot;
    CGContextRef g = NSGraphicsContext.currentContext.CGContext;
    NSFont *gf = FM(9, NSFontWeightMedium);
    double fl[] = {20, 50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000};
    for (size_t i = 0; i < 10; i++) {
        CGFloat x = [self xOf:fl[i]];
        [RGB(0xffffff, 0.045) setFill]; FillOver(NSMakeRect(x, pl.origin.y, 1, pl.size.height));
        NSString *t = fl[i] >= 1000 ? [NSString stringWithFormat:@"%gk", fl[i] / 1000] : [NSString stringWithFormat:@"%g", fl[i]];
        Text(t, NSMakePoint(x, pl.origin.y - 15), gf, kFaint, 1, 0);
    }
    for (int db = -18; db <= 18; db += 6) {
        CGFloat y = [self yOf:db];
        [RGB(0xffffff, db ? 0.04 : 0.11) setFill]; FillOver(NSMakeRect(pl.origin.x, y, pl.size.width, 1));
        Text(db ? [NSString stringWithFormat:@"%+d", db] : @"0", NSMakePoint(pl.origin.x - 6, y - 5), gf, kFaint, 2, 0);
    }
    if (self.showSpec && self.spec && self.specN > 1) {                  // analyser
        NSBezierPath *s = [NSBezierPath bezierPath];
        [s moveToPoint:NSMakePoint(pl.origin.x, pl.origin.y)];
        for (int i = 0; i < self.specN; i++) {
            float v = fminf(fmaxf((self.spec[i] + 90) / 90, 0), 1);
            [s lineToPoint:NSMakePoint(pl.origin.x + pl.size.width * i / (self.specN - 1), pl.origin.y + v * pl.size.height * 0.94)];
        }
        [s lineToPoint:NSMakePoint(NSMaxX(pl), pl.origin.y)]; [s closePath];
        [[[NSGradient alloc] initWithStartingColor:RGB(0x8a9196, 0.55) endingColor:RGB(0x8a9196, 0.06)] drawInBezierPath:s angle:-90];
        if (self.showHold && self.hold) {
            NSBezierPath *h = [NSBezierPath bezierPath];
            for (int i = 0; i < self.specN; i++) {
                float v = fminf(fmaxf((self.hold[i] + 90) / 90, 0), 1);
                NSPoint q = NSMakePoint(pl.origin.x + pl.size.width * i / (self.specN - 1), pl.origin.y + v * pl.size.height * 0.94);
                if (i == 0) [h moveToPoint:q]; else [h lineToPoint:q];
            }
            [RGB(0xd8dcdf, 0.45) setStroke]; h.lineWidth = 1; [h stroke];
        }
    }
    static double band[CHAIN_BANDS][EQ_PTS + 1], tot[EQ_PTS + 1], live[EQ_PTS + 1];
    [self curves:p band:band total:tot live:live];
    BOOL off = p->on < 0.5f;
    CGFloat y0 = [self yOf:0];
    for (int b = 0; b < CHAIN_BANDS; b++) {                              // each band's share, in its colour
        if (p->eq_on[b] < 0.5f) continue;
        NSBezierPath *f = [NSBezierPath bezierPath];
        [f moveToPoint:NSMakePoint(pl.origin.x, y0)];
        for (int i = 0; i <= EQ_PTS; i++) [f lineToPoint:NSMakePoint(pl.origin.x + pl.size.width * i / EQ_PTS, [self yOf:fmax(fmin(band[b][i], 19.5), -19.5)])];
        [f lineToPoint:NSMakePoint(NSMaxX(pl), y0)]; [f closePath];
        [[BandColor(b) colorWithAlphaComponent:off ? 0.05 : (b == self.sel ? 0.30 : 0.16)] setFill]; [f fill];
    }
    NSBezierPath *(^path)(double *) = ^NSBezierPath *(double *v) {
        NSBezierPath *c = [NSBezierPath bezierPath];
        for (int i = 0; i <= EQ_PTS; i++) {
            NSPoint q = NSMakePoint(pl.origin.x + pl.size.width * i / EQ_PTS, [self yOf:fmax(fmin(v[i], 19.5), -19.8)]);
            if (i == 0) [c moveToPoint:q]; else [c lineToPoint:q];
        }
        return c;
    };
    BOOL anyDyn = NO;
    for (int i = 0; i <= EQ_PTS; i++) if (fabs(live[i] - tot[i]) > 0.05) { anyDyn = YES; break; }
    NSBezierPath *c = path(tot);
    CGContextSaveGState(g);
    if (!off) CGContextSetShadowWithColor(g, CGSizeZero, 6, RGB(0xefd9a3, 0.55).CGColor);
    [(off ? kFaint : kGold) setStroke]; c.lineWidth = 2; [c stroke];
    CGContextRestoreGState(g);
    if (anyDyn && !off) {                                                // what the dynamic bands do right now
        NSBezierPath *lc = path(live); lc.lineWidth = 1.4;
        [RGB(0xffffff, 0.85) setStroke]; [lc stroke];
    }
    for (int i = 7; i >= 0; i--) {                                       // nodes
        BOOL on = BandOn(p, i) > 0.5f, sel = i == self.sel, hov = i == _hover;
        NSPoint q = [self node:i p:p];
        NSColor *bc = BandColor(i);
        if (i < 6 && on && p->eq_range[i] != 0 && self.dyn) {            // live position of a dynamic band
            CGFloat ly = [self yOf:fmax(fmin([self liveDb:i p:p], 19.5), -19.5)];
            [[bc colorWithAlphaComponent:0.55] setStroke];
            NSBezierPath *ln = [NSBezierPath bezierPath]; [ln moveToPoint:q]; [ln lineToPoint:NSMakePoint(q.x, ly)]; ln.lineWidth = 2; [ln stroke];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(q.x - 3.5, ly - 3.5, 7, 7)] fill];
        }
        CGFloat rr = sel ? 10 : hov ? 9.5 : 8.5;
        NSBezierPath *o = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(q.x - rr, q.y - rr, 2 * rr, 2 * rr)];
        CGContextSaveGState(g);
        if (on && sel) CGContextSetShadowWithColor(g, CGSizeZero, 9, [bc colorWithAlphaComponent:0.8].CGColor);
        [(sel && on ? bc : RGB(0x0e0f10, 0.92)) setFill]; [o fill];
        CGContextRestoreGState(g);
        [(on ? bc : RGB(0x55595c, 1)) setStroke]; o.lineWidth = 1.8;
        if (!on) { CGFloat dash[] = {2, 2}; [o setLineDash:dash count:2 phase:0]; }
        [o stroke];
        NSString *t = i == 6 ? @"HP" : i == 7 ? @"LP" : [NSString stringWithFormat:@"%d", i + 1];
        Text(t, NSMakePoint(q.x, q.y - 6), F(i >= 6 ? 7.5 : 9.5, NSFontWeightBold), sel && on ? RGB(0x151515, 1) : on ? bc : kFaint, 1, 0);
    }
    int s = self.sel; NSString *ro;                                      // read-out of the selected band
    if (s >= 6) {
        float hz = s == 6 ? p->hpf_hz : p->lpf_hz, sl = s == 6 ? p->hpf_slope : p->lpf_slope;
        ro = [NSString stringWithFormat:@"%@ · %@ · %d dB/%@", BandName(s), Format(U_HZ, hz), (int)(chain_sections(sl) * 12), @"oct"];
    } else {
        NSArray *types = @[@"BELL", @"LOW SHELF", @"HIGH SHELF"];
        int ty = (int)(p->eq_type[s] + 0.5f);
        ro = [NSString stringWithFormat:@"%d · %@ · %@ · %@ · Q %.2f", s + 1, types[ty], Format(U_HZ, p->eq_hz[s]), Format(U_DB, p->eq_db[s]), p->eq_q[s]];
        if (p->eq_range[s] != 0) ro = [ro stringByAppendingFormat:@" · DYN %+.0f dB @ %.0f dB", p->eq_range[s], p->eq_thr[s]];
    }
    Text(ro, NSMakePoint(pl.origin.x + 2, NSMaxY(pl) + 7), FM(10, NSFontWeightSemibold), [BandColor(s) blendedColorWithFraction:0.35 ofColor:NSColor.whiteColor], 0, 0.8);
    NSString *hint = SS(@"тяни точки · колесо — ширина Q · двойной клик — вкл/выкл", @"drag points · wheel = Q · double-click = on/off");
    CGFloat roW = [ro sizeWithAttributes:@{NSFontAttributeName: FM(10, NSFontWeightSemibold), NSKernAttributeName: @0.8}].width;
    CGFloat hW = [hint sizeWithAttributes:@{NSFontAttributeName: F(9.5, NSFontWeightRegular)}].width;
    if (roW + hW + 30 < pl.size.width) Text(hint, NSMakePoint(NSMaxX(pl), NSMaxY(pl) + 7), F(9.5, NSFontWeightRegular), kFaint, 2, 0);
}
- (int)hit:(NSPoint)pt {
    chain_params *p = self.params ? self.params() : NULL; if (!p) return -1;
    int best = -1; CGFloat bd = 14;
    for (int i = 0; i < 8; i++) { NSPoint q = [self node:i p:p]; CGFloat d = hypot(q.x - pt.x, q.y - pt.y); if (d < bd) { bd = d; best = i; } }
    return best;
}
- (void)set:(NSString *)k v:(float)v { if (self.changed) self.changed(k, v); }
- (void)pick:(int)i { if (i != self.sel) { self.sel = i; if (self.selChanged) self.selChanged(i); } }
- (void)mouseDown:(NSEvent *)e {
    int h = [self hit:[self convertPoint:e.locationInWindow fromView:nil]];
    if (h < 0) return;
    [self pick:h]; _drag = h;
    if (e.clickCount == 2) { [self set:BandKey(h, @"on") v:BandOn(self.params(), h) > 0.5f ? 0 : 1]; _drag = -1; }
    [self setNeedsDisplay:YES];
}
- (void)mouseDragged:(NSEvent *)e {
    if (_drag < 0) return;
    NSPoint pt = [self convertPoint:e.locationInWindow fromView:nil];
    chain_params *p = self.params();
    int i = _drag;
    const chain_key *kh = KeyInfo(BandKey(i, @"hz"));
    float hz = ValOf(kh, U_HZ, FracOf(kh, U_HZ, (float)[self hzOf:pt.x]));
    if (BandOn(p, i) < 0.5f) [self set:BandKey(i, @"on") v:1];
    [self set:BandKey(i, @"hz") v:hz];
    if (i < 6) [self set:BandKey(i, @"db") v:roundf(fmaxf(fminf((float)[self dbOf:pt.y], 18), -18) * 10) / 10];
    [self setNeedsDisplay:YES];
}
- (void)mouseUp:(NSEvent *)e { (void)e; _drag = -1; }
- (void)mouseMoved:(NSEvent *)e {
    int h = [self hit:[self convertPoint:e.locationInWindow fromView:nil]];
    if (h != _hover) { _hover = h; [self setNeedsDisplay:YES]; }
}
- (void)mouseExited:(NSEvent *)e { (void)e; _hover = -1; [self setNeedsDisplay:YES]; }
- (void)scrollWheel:(NSEvent *)e {
    int i = _hover >= 0 ? _hover : self.sel;
    if (i < 0 || i > 5) return;
    chain_params *p = self.params();
    float q = p->eq_q[i] * expf(-(float)e.scrollingDeltaY * (e.hasPreciseScrollingDeltas ? 0.01f : 0.08f));
    if (p->eq_on[i] < 0.5f) [self set:BandKey(i, @"on") v:1];
    [self set:BandKey(i, @"q") v:roundf(fminf(fmaxf(q, 0.1f), 10) * 100) / 100];
    [self pick:i];
    [self setNeedsDisplay:YES];
}
@end

// ---- small segmented switch: one value out of a few (band type, slope, analyser options)
@interface MKSeg : NSView
@property (copy) NSString *key;               // chain key, or nil for a window setting
@property (strong) NSArray<NSString *> *titles;
@property (strong) NSArray<NSNumber *> *values, *icons;   // icon: 1 low shelf, 2 bell, 3 high shelf, 0 text
@property (nonatomic) float value;
@property uint32_t tint;
@property (copy) void (^changed)(NSString *key, float v);
@end
@implementation MKSeg
- (instancetype)initKey:(NSString *)k titles:(NSArray *)t values:(NSArray *)v {
    if (!(self = [super initWithFrame:NSZeroRect])) return nil;
    _key = k; _titles = t; _values = v; _tint = 0xf3dca0;
    CGFloat w = 0;
    for (NSString *s in t) w += MAX(28, ceil([s sizeWithAttributes:@{NSFontAttributeName: F(9, NSFontWeightBold), NSKernAttributeName: @0.5}].width) + 14);
    [self setFrameSize:NSMakeSize(w, 20)];
    return self;
}
- (void)setValue:(float)v { if (_value != v) { _value = v; [self setNeedsDisplay:YES]; } }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { (void)e; return YES; }
- (NSRect)seg:(NSUInteger)i {
    CGFloat w = self.bounds.size.width / self.titles.count;
    return NSMakeRect(round(i * w), 0, round((i + 1) * w) - round(i * w), self.bounds.size.height);
}
static void SegIcon(int kind, NSRect r, NSColor *c) {
    NSBezierPath *p = [NSBezierPath bezierPath];
    CGFloat x0 = NSMinX(r) + 5, x1 = NSMaxX(r) - 5, lo = NSMidY(r) - 4, hi = NSMidY(r) + 4, m = NSMidX(r);
    if (kind == 1) { [p moveToPoint:NSMakePoint(x0, hi)]; [p curveToPoint:NSMakePoint(x1, lo + 2) controlPoint1:NSMakePoint(m, hi) controlPoint2:NSMakePoint(m - 2, lo + 2)]; }
    else if (kind == 3) { [p moveToPoint:NSMakePoint(x0, lo + 2)]; [p curveToPoint:NSMakePoint(x1, hi) controlPoint1:NSMakePoint(m + 2, lo + 2) controlPoint2:NSMakePoint(m, hi)]; }
    else { [p moveToPoint:NSMakePoint(x0, lo)]; [p curveToPoint:NSMakePoint(m, hi) controlPoint1:NSMakePoint(m - 3, lo) controlPoint2:NSMakePoint(m - 3, hi)];
           [p curveToPoint:NSMakePoint(x1, lo) controlPoint1:NSMakePoint(m + 3, hi) controlPoint2:NSMakePoint(m + 3, lo)]; }
    [c setStroke]; p.lineWidth = 1.6; p.lineCapStyle = NSLineCapStyleRound; [p stroke];
}
- (void)drawRect:(NSRect)r {
    (void)r;
    NSRect b = self.bounds;
    NSBezierPath *slot = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 0.5, 0.5) xRadius:5 yRadius:5];
    [[[NSGradient alloc] initWithStartingColor:RGB(0x0c0d0e, 1) endingColor:RGB(0x151618, 1)] drawInBezierPath:slot angle:-90];
    [RGB(0x000000, 0.8) setStroke]; slot.lineWidth = 1; [slot stroke];
    for (NSUInteger i = 0; i < self.titles.count; i++) {
        NSRect sr = NSInsetRect([self seg:i], 1.5, 1.5);
        BOOL on = fabsf(self.values[i].floatValue - self.value) < 0.01f;
        if (on) {
            NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:sr xRadius:4 yRadius:4];
            [[[NSGradient alloc] initWithStartingColor:RGB(0x45484b, 1) endingColor:RGB(0x2e3033, 1)] drawInBezierPath:bp angle:-90];
            [RGB(0xffffff, 0.10) setStroke]; bp.lineWidth = 0.8; [bp stroke];
        } else if (i) { [RGB(0x000000, 0.6) setFill]; FillOver(NSMakeRect(sr.origin.x - 1.5, sr.origin.y + 3, 1, sr.size.height - 6)); }
        NSColor *c = on ? RGB(self.tint, 1) : kDim;
        int icon = self.icons ? self.icons[i].intValue : 0;
        if (icon) SegIcon(icon, sr, c);
        else Text(self.titles[i], NSMakePoint(NSMidX(sr), NSMidY(sr) - 6), F(9, NSFontWeightBold), c, 1, 0.5);
    }
}
- (void)mouseDown:(NSEvent *)e {
    NSPoint pt = [self convertPoint:e.locationInWindow fromView:nil];
    for (NSUInteger i = 0; i < self.titles.count; i++)
        if (NSPointInRect(pt, [self seg:i])) { self.value = self.values[i].floatValue; if (self.changed) self.changed(self.key, self.value); return; }
}
@end

// ---- a button that acts only while held (solo)
@interface MKHold : NSView
@property (copy) NSString *title;
@property (nonatomic) BOOL down;
@property (copy) void (^began)(void), (^ended)(void);
@end
@implementation MKHold
- (BOOL)acceptsFirstMouse:(NSEvent *)e { (void)e; return YES; }
- (void)setDown:(BOOL)d { _down = d; [self setNeedsDisplay:YES]; }
- (void)drawRect:(NSRect)r {
    (void)r;
    NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, 0.5, 0.5) xRadius:5 yRadius:5];
    CGContextRef g = NSGraphicsContext.currentContext.CGContext;
    if (self.down) {
        CGContextSaveGState(g); CGContextSetShadowWithColor(g, CGSizeZero, 8, RGB(0xf7d58a, 0.7).CGColor);
        [RGB(0xf7d58a, 1) setFill]; [bp fill]; CGContextRestoreGState(g);
    } else [[[NSGradient alloc] initWithStartingColor:RGB(0x3a3d40, 1) endingColor:RGB(0x26282a, 1)] drawInBezierPath:bp angle:-90];
    [RGB(0x000000, 0.8) setStroke]; bp.lineWidth = 1; [bp stroke];
    Text(self.title, NSMakePoint(NSMidX(self.bounds), NSMidY(self.bounds) - 6), F(9, NSFontWeightBold), self.down ? RGB(0x1a1a1a, 1) : kText, 1, 0.6);
}
- (void)mouseDown:(NSEvent *)e { (void)e; self.down = YES; if (self.began) self.began(); }
- (void)mouseUp:(NSEvent *)e { (void)e; self.down = NO; if (self.ended) self.ended(); }
@end

// ---- tabs of the EQ bands: HP, 1..6, LP; the colour and a dot for "on"
@interface MKBandTabs : NSView
@property (copy) chain_params *(^params)(void);
@property (nonatomic) int sel;
@property (copy) void (^pick)(int i), (^toggle)(int i);
@end
@implementation MKBandTabs
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { (void)e; return YES; }
- (void)setSel:(int)s { _sel = s; [self setNeedsDisplay:YES]; }
- (int)order:(int)k { return k == 0 ? 6 : k == 7 ? 7 : k - 1; }   // display order: HP, 1..6, LP
- (NSRect)tab:(int)k { CGFloat w = (self.bounds.size.width - 7 * 6) / 8; return NSMakeRect(round(k * (w + 6)), 0, round(w), self.bounds.size.height - 4); }
- (void)drawRect:(NSRect)r {
    (void)r;
    chain_params *p = self.params ? self.params() : NULL; if (!p) return;
    for (int k = 0; k < 8; k++) {
        int i = [self order:k]; NSRect t = [self tab:k];
        BOOL on = BandOn(p, i) > 0.5f, sel = i == self.sel;
        NSColor *bc = BandColor(i);
        NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(t, 0.5, 0.5) xRadius:5 yRadius:5];
        [[[NSGradient alloc] initWithStartingColor:sel ? RGB(0x34373a, 1) : RGB(0x1d1e20, 1) endingColor:sel ? RGB(0x26282b, 1) : RGB(0x151618, 1)] drawInBezierPath:bp angle:-90];
        [[bc colorWithAlphaComponent:on ? 0.9 : 0.3] setStroke]; bp.lineWidth = sel ? 1.6 : 1; [bp stroke];
        NSString *lab = i == 6 ? @"HPF" : i == 7 ? @"LPF" : [NSString stringWithFormat:@"%d", i + 1];
        Text(lab, NSMakePoint(NSMidX(t) + 4, NSMidY(t) - 7), F(i >= 6 ? 9 : 11, NSFontWeightBold), on ? bc : [bc colorWithAlphaComponent:0.45], 1, 0.4);
        NSRect dot = NSMakeRect(t.origin.x + 7, NSMidY(t) - 3, 6, 6);
        [(on ? bc : RGB(0x2a2c2e, 1)) setFill]; [[NSBezierPath bezierPathWithOvalInRect:dot] fill];
        if (sel) { [bc setFill]; FillOver(NSMakeRect(t.origin.x + 8, NSMaxY(t) + 1.5, t.size.width - 16, 2)); }
    }
}
- (void)mouseDown:(NSEvent *)e {
    NSPoint pt = [self convertPoint:e.locationInWindow fromView:nil];
    for (int k = 0; k < 8; k++) if (NSPointInRect(pt, [self tab:k])) {
        int i = [self order:k];
        if (e.clickCount == 2 && self.toggle) self.toggle(i); else if (self.pick) self.pick(i);
        return;
    }
}
@end

// ---- compressor transfer curve with the live operating point
// Compressor display, laid out like the level display of FabFilter Pro-C 2: the last ~4 s scroll from
// right to left — input level as a dark grey area, output as a light grey area with a light edge, gain
// reduction as a red line hanging from the top — on one dB scale (0 at the top, -60 at the bottom),
// with the threshold dashed. The transfer curve sits in a small window in the bottom-right corner on
// the same scale, with a dot at the current level.
static BOOL gDemoSignal;                               // tests: snapshots show a speech-like signal on every meter
#define TR_N 240                                       // history points, 60 per second
@interface MKTransfer : MKScreen
@property float inDb, grDb; @property BOOL live, frozen;   // frozen: tests keep a demo history
- (void)feedIn:(float)inDb out:(float)outDb gr:(float)gr live:(BOOL)live;
- (void)clearHistory;
- (void)demoFill;                                      // tests: speech-like history through the current curve
@property (readonly) int historyCount;
@end
@implementation MKTransfer { float _in[TR_N], _out[TR_N], _gr[TR_N]; int _head, _count; double _acc, _last; float _mIn, _mOut, _mGr; }
- (void)clearHistory { _count = 0; _head = 0; [self setNeedsDisplay:YES]; }
- (int)historyCount { return _count; }
- (void)demoFill {
    chain_params *p = self.params ? self.params() : NULL; if (!p) return;
    float t = p->comp_thr, ra = p->comp_ratio, k = p->comp_knee, mk = p->comp_makeup;
    uint32_t seed = 7;
    float env = -60;
    for (int i = 0; i < TR_N; i++) {
        seed = seed * 1664525u + 1013904223u;
        float syl = sinf(i * 0.21f) * 0.5f + 0.5f, word = (i % 70) < 52 ? 1 : 0;   // syllables inside words, short pauses
        float target = word ? -34 + 26 * syl + (float)(seed >> 28) - 6 : -58;
        env = target > env ? env + (target - env) * 0.6f : env + (target - env) * 0.18f;
        float o = env - t, gr = 0;
        if (o > k / 2) gr = o * (1 - 1 / ra); else if (k > 0 && o > -k / 2) { float q = o + k / 2; gr = (1 - 1 / ra) * q * q / (2 * k); }
        _in[i] = env; _gr[i] = gr; _out[i] = env - gr + mk;
    }
    _head = 0; _count = TR_N; self.inDb = env; self.grDb = _gr[TR_N - 1]; self.live = YES;
    [self setNeedsDisplay:YES];
}
- (void)feedIn:(float)inDb out:(float)outDb gr:(float)gr live:(BOOL)live {
    if (self.frozen) return;
    double now = CACurrentMediaTime(), dt = _last > 0 ? fmin(now - _last, 0.5) : 0; _last = now;
    self.inDb = inDb; self.grDb = gr; self.live = live;
    // Silence keeps scrolling: the history moves on with empty points instead of being wiped.
    if (!live) { inDb = outDb = -120; gr = 0; }
    // the loudest value since the last point, so short peaks are not lost between points
    _mIn = fmaxf(_mIn, inDb); _mOut = fmaxf(_mOut, outDb); _mGr = fmaxf(_mGr, gr);
    _acc += dt;
    if (_acc < 1 / 60.0) return;
    for (int n = 0; _acc >= 1 / 60.0 && n < 30; n++, _acc -= 1 / 60.0) {
        _in[_head] = _mIn; _out[_head] = _mOut; _gr[_head] = _mGr;
        _head = (_head + 1) % TR_N; if (_count < TR_N) _count++;
    }
    _mIn = _mOut = -120; _mGr = 0;
    [self setNeedsDisplay:YES];
}
- (void)drawContent:(NSRect)r {
    chain_params *p = self.params ? self.params() : NULL; if (!p) return;
    CGContextRef g = NSGraphicsContext.currentContext.CGContext;
    NSRect box = NSInsetRect(r, 8, 8);
    NSRect pl = NSMakeRect(box.origin.x, box.origin.y, box.size.width, box.size.height - 20);   // a strip on top for the read-outs
    const float lo = -60;
    CGFloat (^Y)(float) = ^CGFloat(float db) { return pl.origin.y + pl.size.height * (fmaxf(fminf(db, 0), lo) - lo) / -lo; };
    BOOL on = p->comp_on > 0.5f && p->on > 0.5f;
    float t = p->comp_thr, ra = p->comp_ratio, k = p->comp_knee;
    // scale: lines every 12 dB, numbers on the right
    for (int db = -12; db > lo; db -= 12) {
        [RGB(0xffffff, 0.05) setFill]; FillOver(NSMakeRect(pl.origin.x, round(Y(db)), pl.size.width, 1));
    }
    // history, newest at the right edge
    if (_count > 1) {
        CGFloat step = pl.size.width / (TR_N - 1), x0 = NSMaxX(pl) - step * (_count - 1);
        float *series[2] = {_in, _out};
        for (int s = 0; s < 2; s++) {
            NSBezierPath *area = [NSBezierPath bezierPath], *edge = [NSBezierPath bezierPath];
            [area moveToPoint:NSMakePoint(x0, pl.origin.y)];
            for (int i = 0; i < _count; i++) {
                int idx = (_head - _count + i + TR_N) % TR_N;
                NSPoint q = NSMakePoint(x0 + step * i, Y(series[s][idx]));
                [area lineToPoint:q];
                if (i == 0) [edge moveToPoint:q]; else [edge lineToPoint:q];
            }
            [area lineToPoint:NSMakePoint(NSMaxX(pl), pl.origin.y)]; [area closePath];
            if (s == 0) { [RGB(0x3b3e42, on ? 0.95 : 0.6) setFill]; [area fill]; }
            else if (on) {
                [RGB(0xd8d3c4, 0.22) setFill]; [area fill];
                [RGB(0xf4efe2, 0.85) setStroke]; edge.lineWidth = 1; [edge stroke];
            }
        }
        if (on) {                                                         // gain reduction from the top, same dB per pixel
            NSBezierPath *gl = [NSBezierPath bezierPath];
            for (int i = 0; i < _count; i++) {
                int idx = (_head - _count + i + TR_N) % TR_N;
                NSPoint q = NSMakePoint(x0 + step * i, NSMaxY(pl) - pl.size.height * fminf(_gr[idx], -lo) / -lo);
                if (i == 0) [gl moveToPoint:q]; else [gl lineToPoint:q];
            }
            CGContextSaveGState(g); CGContextSetShadowWithColor(g, CGSizeZero, 4, RGB(0xe0544a, 0.7).CGColor);
            [RGB(0xe8574c, 1) setStroke]; gl.lineWidth = 1.6; [gl stroke];
            CGContextRestoreGState(g);
        }
    }
    for (int db = -12; db > lo; db -= 12)                                 // scale numbers over the graph
        Text([NSString stringWithFormat:@"%d", db], NSMakePoint(NSMaxX(pl) - 2, Y(db) + 2), F(8, NSFontWeightSemibold), RGB(0xb9b4a6, 0.9), 2, 1);
    // threshold
    NSBezierPath *th = [NSBezierPath bezierPath];
    [th moveToPoint:NSMakePoint(pl.origin.x, round(Y(t)) + 0.5)]; [th lineToPoint:NSMakePoint(NSMaxX(pl), round(Y(t)) + 0.5)];
    CGFloat dash[] = {4, 3}; [th setLineDash:dash count:2 phase:0];
    [RGB(0xefd9a3, on ? 0.55 : 0.2) setStroke]; [th stroke];
    // transfer curve in the bottom-right corner, same scale
    float (^out)(float) = ^float(float i) {
        float o = i - t;
        if (o > k / 2) return i - o * (1 - 1 / ra);
        if (k > 0 && o > -k / 2) { float q = o + k / 2; return i - (1 - 1 / ra) * q * q / (2 * k); }
        return i;
    };
    CGFloat ks = floor(fmin(pl.size.width, pl.size.height) * 0.42);
    NSRect kr = NSMakeRect(NSMaxX(pl) - ks - 22, pl.origin.y + 4, ks, ks);
    NSBezierPath *kb = [NSBezierPath bezierPathWithRoundedRect:kr xRadius:4 yRadius:4];
    [RGB(0x0d0e0f, 0.88) setFill]; [kb fill]; [RGB(0xffffff, 0.12) setStroke]; kb.lineWidth = 1; [kb stroke];
    NSRect ki = NSInsetRect(kr, 5, 5);
    NSBezierPath *dg = [NSBezierPath bezierPath]; [dg moveToPoint:ki.origin]; [dg lineToPoint:NSMakePoint(NSMaxX(ki), NSMaxY(ki))];
    CGFloat dd[] = {2, 3}; [dg setLineDash:dd count:2 phase:0]; [RGB(0xffffff, 0.12) setStroke]; [dg stroke];
    NSBezierPath *c = [NSBezierPath bezierPath];
    for (int i = 0; i <= 60; i++) {
        float in = lo + -lo * i / 60.0f, o = on ? out(in) : in;
        NSPoint q = NSMakePoint(ki.origin.x + ki.size.width * i / 60, ki.origin.y + ki.size.height * (fmaxf(o, lo) - lo) / -lo);
        if (i == 0) [c moveToPoint:q]; else [c lineToPoint:q];
    }
    CGContextSaveGState(g); if (on) CGContextSetShadowWithColor(g, CGSizeZero, 4, RGB(0xefd9a3, 0.6).CGColor);
    [(on ? kGold : kFaint) setStroke]; c.lineWidth = 1.6; [c stroke]; CGContextRestoreGState(g);
    if (on && self.live && self.inDb > lo) {
        float in = fminf(self.inDb, 0);
        NSPoint q = NSMakePoint(ki.origin.x + ki.size.width * (in - lo) / -lo, ki.origin.y + ki.size.height * (fmaxf(out(in), lo) - lo) / -lo);
        CGContextSaveGState(g); CGContextSetShadowWithColor(g, CGSizeZero, 6, RGB(0xfff1c8, 1).CGColor);
        [RGB(0xfff1c8, 1) setFill]; [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(q.x - 3, q.y - 3, 6, 6)] fill];
        CGContextRestoreGState(g);
    }
    // read-outs: legend and gain reduction in the top strip, threshold and ratio in the curve window
    [RGB(0xffffff, 0.06) setFill]; FillOver(NSMakeRect(box.origin.x, NSMaxY(pl), box.size.width, 1));
    CGFloat ly = NSMaxY(box) - 14, lx = box.origin.x + 2;
    NSArray *legend = @[@[@"IN", RGB(0x5a5d62, 1)], @[@"OUT", RGB(0xf4efe2, 0.9)], @[@"GR", RGB(0xe8574c, 1)]];
    for (NSArray *l in legend) {
        [(NSColor *)l[1] setFill]; FillOver(NSMakeRect(lx, ly + 4, 8, 3)); lx += 11;
        Text(l[0], NSMakePoint(lx, ly), F(8.5, NSFontWeightSemibold), kDim, 0, 1);
        lx += [(NSString *)l[0] sizeWithAttributes:@{NSFontAttributeName: F(8.5, NSFontWeightSemibold)}].width + 9;
    }
    Text(on ? [NSString stringWithFormat:@"GR %.1f dB", self.grDb > 0.05f ? -self.grDb : 0.0f] : @"OFF", NSMakePoint(NSMaxX(box) - 2, ly - 1),
         FM(11, NSFontWeightBold), on && self.grDb > 0.3f ? RGB(0xe8574c, 1) : kFaint, 2, 0.5);
    Text([NSString stringWithFormat:@"%.0f dB · %.1f:1", t, ra], NSMakePoint(ki.origin.x, NSMaxY(ki) - 9), FM(8.5, NSFontWeightMedium), kDim, 0, 0.3);
}
@end

// ---- small displays for the time effects
@interface MKFxViz : MKScreen
@property int kind;                  // 0 chorus, 1 delay, 2 reverb, 3 pitch, 4 lo-fi
@end
@implementation MKFxViz
- (void)drawContent:(NSRect)r {
    chain_params *p = self.params ? self.params() : NULL; if (!p) return;
    NSRect pl = NSInsetRect(r, 12, 12);
    CGContextRef g = NSGraphicsContext.currentContext.CGContext;
    float ons[] = {p->cho_on, p->dly_on, p->rev_on, p->pitch_on, p->lofi_on};
    BOOL on = ons[self.kind] > 0.5f && p->on > 0.5f;
    NSColor *ink = on ? kGold : kFaint;
    CGContextSaveGState(g); if (on) CGContextSetShadowWithColor(g, CGSizeZero, 5, RGB(0xefd9a3, 0.45).CGColor);
    if (self.kind == 1) {                                                    // echo taps over 2 s
        float ms = p->dly_ms, fb = p->dly_fb, mix = p->dly_mix;
        [RGB(0xece6d2, 0.5) setFill];
        FillOver(NSMakeRect(pl.origin.x, pl.origin.y, 3, pl.size.height * (1 - mix * 0.5f)));
        float a = mix;
        for (int n = 1; n < 60 && n * ms <= 2000 && a > 0.01f; n++, a *= fb) {
            CGFloat x = pl.origin.x + pl.size.width * n * ms / 2000;
            [[ink colorWithAlphaComponent:0.35 + 0.65 * fminf(a / fmaxf(mix, 0.01f), 1)] setFill];
            FillOver(NSMakeRect(x, pl.origin.y, 3, pl.size.height * a));
        }
        Text(Format(U_MS, ms), NSMakePoint(NSMaxX(pl), NSMaxY(pl) - 11), FM(10, NSFontWeightSemibold), kSilk, 2, 0.6);
    } else if (self.kind == 2) {                                             // reverb envelope
        double T = 1356.0 / 44100, fb = p->rev_size * 0.28 + 0.7, rt = fmin(-3 * T / log10(fb), 12), pre = p->rev_pre / 1000.0;
        NSBezierPath *e = [NSBezierPath bezierPath]; [e moveToPoint:pl.origin];
        srand48(3);
        for (int i = 0; i <= 300; i++) {
            double t = 4.0 * i / 300, v = 0;
            if (t >= pre) { double tt = t - pre; v = exp(-6.9 * tt / rt) * (0.75 + 0.25 * drand48()) * fmin(tt / 0.02, 1) * (1 - 0.35 * p->rev_damp * fmin(tt / rt, 1)); }
            [e lineToPoint:NSMakePoint(pl.origin.x + pl.size.width * i / 300, pl.origin.y + pl.size.height * v * (0.3 + 0.7 * p->rev_mix))];
        }
        [e lineToPoint:NSMakePoint(NSMaxX(pl), pl.origin.y)]; [e closePath];
        [[ink colorWithAlphaComponent:0.25] setFill]; [e fill];
        [ink setStroke]; e.lineWidth = 1; [e stroke];
        Text([NSString stringWithFormat:@"RT60 ≈ %.1f s", rt], NSMakePoint(NSMaxX(pl), NSMaxY(pl) - 11), FM(10, NSFontWeightSemibold), kSilk, 2, 0.6);
    } else if (self.kind == 0) {                                             // modulated delay time
        NSBezierPath *s = [NSBezierPath bezierPath];
        for (int i = 0; i <= 200; i++) {
            double t = 4.0 * i / 200, v = 0.5 + 0.5 * sin(2 * M_PI * p->cho_rate * t) * (p->cho_depth / 10);
            NSPoint q = NSMakePoint(pl.origin.x + pl.size.width * i / 200, pl.origin.y + pl.size.height * (0.1 + 0.8 * v));
            if (i == 0) [s moveToPoint:q]; else [s lineToPoint:q];
        }
        [ink setStroke]; s.lineWidth = 1.6 + 2 * p->cho_fb; [s stroke];
    } else if (self.kind == 4) {                                             // staircase sine
        NSBezierPath *s = [NSBezierPath bezierPath];
        double q = pow(2, p->lofi_bits - 1), stepN = fmax(8, fmin(400, p->lofi_hz / 60));
        for (int i = 0; i <= 400; i++) {
            double t = i / 400.0, th = floor(t * stepN) / stepN, v = round(sin(2 * M_PI * 2 * th) * q) / q;
            NSPoint pt = NSMakePoint(pl.origin.x + pl.size.width * t, NSMidY(pl) + v * pl.size.height * 0.45);
            if (i == 0) [s moveToPoint:pt]; else [s lineToPoint:pt];
        }
        [ink setStroke]; s.lineWidth = 1.6; [s stroke];
    } else {                                                                 // pitch: before and after
        for (int w = 0; w < 2; w++) {
            NSBezierPath *s = [NSBezierPath bezierPath]; double f = w ? pow(2, p->pitch_st / 12) : 1;
            for (int i = 0; i <= 300; i++) {
                double t = i / 300.0; NSPoint pt = NSMakePoint(pl.origin.x + pl.size.width * t, NSMidY(pl) + sin(2 * M_PI * 3 * f * t) * pl.size.height * 0.4);
                if (i == 0) [s moveToPoint:pt]; else [s lineToPoint:pt];
            }
            [(w ? ink : RGB(0xffffff, 0.12)) setStroke]; s.lineWidth = w ? 2 : 1; [s stroke];
        }
        Text(@"≈ 20 ms latency", NSMakePoint(NSMaxX(pl), NSMaxY(pl) - 11), F(9.5, NSFontWeightMedium), kFaint, 2, 0);
    }
    CGContextRestoreGState(g);
}
@end

// ------------------------------------------------------------------ panel (faceplate)

// A small momentary push button on the faceplate (DEFAULT): dark bezel, engraved label, lights while pressed.
@interface MKPush : NSView
@property (copy) NSString *label;
@property (copy) void (^pressed)(void);
@end
@implementation MKPush { BOOL _down; }
- (instancetype)initWithLabel:(NSString *)l {
    NSFont *f = F(8.5, NSFontWeightBold);
    CGFloat w = ceil([l sizeWithAttributes:@{NSFontAttributeName: f, NSKernAttributeName: @0.8}].width) + 14;
    if ((self = [super initWithFrame:NSMakeRect(0, 0, w, 18)])) _label = [l copy];
    return self;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { (void)e; return YES; }
- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    NSRect b = NSInsetRect(self.bounds, 1, 1.5);
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:b xRadius:4 yRadius:4];
    CGContextRef g = NSGraphicsContext.currentContext.CGContext;
    CGContextSaveGState(g); CGContextSetShadowWithColor(g, CGSizeMake(0, _down ? 0 : -1.2), _down ? 1 : 2.5, RGB(0, 0.8).CGColor);
    [[[NSGradient alloc] initWithColors:_down ? @[RGB(0x18191b, 1), RGB(0x222426, 1)] : @[RGB(0x3a3c3f, 1), RGB(0x232527, 1)]] drawInBezierPath:p angle:90];
    CGContextRestoreGState(g);
    [RGB(0x08090a, 1) setStroke]; p.lineWidth = 1; [p stroke];
    if (!_down) { [RGB(0xffffff, 0.1) setFill]; FillOver(NSMakeRect(b.origin.x + 4, b.origin.y + 1, b.size.width - 8, 1)); }
    Text(self.label, NSMakePoint(NSMidX(b), NSMidY(b) - 6 + (_down ? 0.5 : 0)), F(8.5, NSFontWeightBold), _down ? RGB(0xf3dca0, 1) : kSilk, 1, 0.8);
}
- (void)mouseDown:(NSEvent *)e { (void)e; _down = YES; [self setNeedsDisplay:YES]; }
- (void)mouseUp:(NSEvent *)e {
    BOOL in = NSPointInRect([self convertPoint:e.locationInWindow fromView:nil], self.bounds);
    _down = NO; [self setNeedsDisplay:YES];
    if (in && self.pressed) self.pressed();
}
@end

@interface MKPanel : NSView
@property (copy) NSString *title, *subtitle;
@property (strong) MKLed *power;
- (CGFloat)titleEnd;
@end
@implementation MKPanel
- (CGFloat)titleEnd {                      // right edge of the printed title
    CGFloat x = self.power ? NSMaxX(self.power.frame) + 10 : 24;
    NSDictionary *ta = @{NSFontAttributeName: F(11, NSFontWeightSemibold), NSKernAttributeName: @0.9};
    return x + (self.title.length ? ceil([Silk(self.title) sizeWithAttributes:ta].width) : 0);
}
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    NSRect b = NSInsetRect(self.bounds, 1, 1);
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:b xRadius:4 yRadius:4];
    CGContextRef g = NSGraphicsContext.currentContext.CGContext;
    CGContextSaveGState(g); CGContextSetShadowWithColor(g, CGSizeMake(0, -2), 5, RGB(0, 0.7).CGColor);
    [[[NSGradient alloc] initWithColors:@[RGB(0x333537, 1), RGB(0x2c2e30, 1), RGB(0x27292b, 1)]] drawInBezierPath:p angle:-90];
    CGContextRestoreGState(g);
    CGContextSaveGState(g); [p addClip]; [NoiseColor() setFill]; NSRectFillUsingOperation(b, NSCompositingOperationSourceOver);
    // painted steel lit from above: a broad pool of light at the top, falling off toward the bottom corners
    [[[NSGradient alloc] initWithColors:@[RGB(0xffffff, 0.045), RGB(0xffffff, 0)]]
        drawFromCenter:NSMakePoint(NSMidX(b), b.origin.y - b.size.height * 0.2) radius:0 toCenter:NSMakePoint(NSMidX(b), b.origin.y - b.size.height * 0.2) radius:MAX(b.size.width, b.size.height) * 0.9 options:0];
    [[[NSGradient alloc] initWithStartingColor:RGB(0, 0) endingColor:RGB(0, 0.18)] drawInRect:NSMakeRect(b.origin.x, NSMaxY(b) - 36, b.size.width, 36) angle:90];
    CGContextRestoreGState(g);
    [RGB(0x0a0b0c, 1) setStroke]; p.lineWidth = 1.4; [p stroke];
    // folded edge of the faceplate: bright top and left, dark bottom and right
    [RGB(0xffffff, 0.085) setFill];
    NSRectFillUsingOperation(NSMakeRect(b.origin.x + 1.5, b.origin.y + 4, 1, b.size.height - 8), NSCompositingOperationSourceOver);
    NSRectFillUsingOperation(NSMakeRect(b.origin.x + 4, b.origin.y + 1.5, b.size.width - 8, 1), NSCompositingOperationSourceOver);
    [RGB(0, 0.4) setFill];
    NSRectFillUsingOperation(NSMakeRect(NSMaxX(b) - 2.5, b.origin.y + 4, 1, b.size.height - 8), NSCompositingOperationSourceOver);
    NSRectFillUsingOperation(NSMakeRect(b.origin.x + 4, NSMaxY(b) - 2.5, b.size.width - 8, 1), NSCompositingOperationSourceOver);
    CGFloat W = self.bounds.size.width, H = self.bounds.size.height;
    ScrewBlack(9, 9, 3.6); ScrewBlack(W - 9, 9, 3.6); ScrewBlack(9, H - 9, 3.6); ScrewBlack(W - 9, H - 9, 3.6);
    CGFloat x = self.power ? NSMaxX(self.power.frame) + 10 : 24;
    if (self.title.length) {
        NSDictionary *ta = @{NSFontAttributeName: F(11, NSFontWeightSemibold), NSKernAttributeName: @0.9, NSForegroundColorAttributeName: kSilk};
        NSSize s = [Silk(self.title) sizeWithAttributes:ta];
        DrawAt(Silk(self.title), NSMakePoint(x, 12), ta);
        if (self.subtitle.length && x + s.width + 10 + 120 < W / 2 - 10)
            DrawAt(self.subtitle, NSMakePoint(x + s.width + 10, 12.5), @{NSFontAttributeName: F(10.5, NSFontWeightRegular), NSForegroundColorAttributeName: kDim});
    }
}
@end

// ------------------------------------------------------------------ chain strip and sidebar

typedef struct { const char *title; const char *key; int tab; } ChipDef;    // tab: fx tab index, -1 none
static const ChipDef kChips[] = {
    {"Гейт|Gate", "gate.on", -1}, {"Тон|Pitch", "pitch.on", 3}, {"Срез|HPF", "hpf.on", -1}, {"Эквалайзер|EQ", "eq", -1},
    {"Де-эссер|De-esser", "deess.on", -1}, {"Компрессор|Comp", "comp.on", -1}, {"Лампа|Tube", "tube.model", -1},
    {"Лоу-фай|Lo-fi", "lofi.on", 4}, {"Хорус|Chorus", "chorus.on", 0}, {"Дилей|Delay", "delay.on", 1}, {"Реверб|Reverb", "reverb.on", 2},
};
#define NCHIPS (sizeof kChips / sizeof *kChips)
static NSString *Two(const char *s) { NSArray *a = [[NSString stringWithUTF8String:s] componentsSeparatedByString:@"|"]; return a[1]; }   // pro terms in English, as on the gear

@interface MKChain : NSView
@property (copy) chain_params *(^params)(void);
@property (copy) void (^toggle)(NSString *key, float v);
@property (copy) void (^select)(int tab);
@end
@implementation MKChain { NSMutableArray<NSValue *> *_rects; }
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { (void)e; return YES; }
- (BOOL)chipOn:(size_t)i p:(chain_params *)p {
    if (!strcmp(kChips[i].key, "eq")) { for (int b = 0; b < CHAIN_BANDS; b++) if (p->eq_on[b] > 0.5f) return YES; return NO; }
    if (!strcmp(kChips[i].key, "tube.model")) return p->tube_model >= 1;
    return chain_get(p, kChips[i].key) > 0.5f;
}
- (void)drawRect:(NSRect)r {
    (void)r;
    chain_params *p = self.params ? self.params() : NULL; if (!p) return;
    _rects = [NSMutableArray array];
    NSFont *f = F(11.5, NSFontWeightMedium);
    CGFloat total = 0, gap = 18; NSMutableArray *ws = [NSMutableArray array];
    for (size_t i = 0; i < NCHIPS; i++) { CGFloat w = [Two(kChips[i].title) sizeWithAttributes:@{NSFontAttributeName: f}].width + 34; [ws addObject:@(w)]; total += w; }
    total += gap * (NCHIPS - 1);
    CGFloat scale = total > self.bounds.size.width ? self.bounds.size.width / total : 1, x = 0;
    CGContextRef g = NSGraphicsContext.currentContext.CGContext;
    for (size_t i = 0; i < NCHIPS; i++) {
        CGFloat w = [ws[i] doubleValue] * scale;
        NSRect c = NSMakeRect(x, 4, w, self.bounds.size.height - 8);
        [_rects addObject:[NSValue valueWithRect:c]];
        BOOL on = [self chipOn:i p:p] && p->on > 0.5f;
        NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:c xRadius:7 yRadius:7];
        [[[NSGradient alloc] initWithStartingColor:on ? RGB(0x3a3d40, 1) : RGB(0x26282a, 1) endingColor:on ? RGB(0x2f3134, 1) : RGB(0x1d1e20, 1)] drawInBezierPath:bp angle:-90];
        [(on ? RGB(0x5b5f62, 1) : RGB(0x2f3234, 1)) setStroke]; bp.lineWidth = 1; [bp stroke];
        NSRect led = NSMakeRect(c.origin.x + 10, NSMidY(c) - 3.5, 7, 7);
        CGContextSaveGState(g);
        if (on) CGContextSetShadowWithColor(g, CGSizeZero, 6, RGB(0xffb54a, 1).CGColor);
        [(on ? RGB(0xf7d58a, 1) : RGB(0x3b3426, 1)) setFill]; [[NSBezierPath bezierPathWithOvalInRect:led] fill];
        CGContextRestoreGState(g);
        DrawAt(Two(kChips[i].title), NSMakePoint(c.origin.x + 23, NSMidY(c) - 8), @{NSFontAttributeName: f, NSForegroundColorAttributeName: on ? kText : kFaint});
        if (i + 1 < NCHIPS) Text(@"›", NSMakePoint(NSMaxX(c) + gap * scale / 2, NSMidY(c) - 9), F(13, NSFontWeightRegular), RGB(0x55595c, 1), 1, 0);
        x += w + gap * scale;
    }
}
- (void)mouseDown:(NSEvent *)e {
    NSPoint pt = [self convertPoint:e.locationInWindow fromView:nil];
    chain_params *p = self.params ? self.params() : NULL; if (!p) return;
    for (NSUInteger i = 0; i < _rects.count; i++) {
        if (!NSPointInRect(pt, _rects[i].rectValue)) continue;
        const char *k = kChips[i].key;
        if (!strcmp(k, "eq")) {
            BOOL any = [self chipOn:i p:p];
            for (int b = 0; b < CHAIN_BANDS; b++) if (any || b == 0 || b == 3 || b == 4) self.toggle([NSString stringWithFormat:@"eq%d.on", b + 1], any ? 0 : 1);
        } else if (!strcmp(k, "tube.model")) self.toggle(@"tube.model", p->tube_model >= 1 ? 0 : TUBE_MU_WARM);
        else self.toggle([NSString stringWithUTF8String:k], chain_get(p, k) > 0.5f ? 0 : 1);
        if (kChips[i].tab >= 0 && self.select) self.select(kChips[i].tab);
        [self setNeedsDisplay:YES];
        return;
    }
}
@end

// ------------------------------------------------------------------ the user's Audio Unit plugins
// The bridge plays its own instance of each plugin. The window opens a second instance with the
// plugin's own editor: its parameter moves go to the bridge at once (meters.bin command ring),
// the whole state is saved to plugins/<id>.plist when the editor rests or closes.

static NSString *PlugKey(uint32_t t, uint32_t s, uint32_t m) { return [NSString stringWithFormat:@"%08x %08x %08x", t, s, m]; }
static NSMutableDictionary<NSString *, NSString *> *gPlugNames;
static NSString *PlugName(uint32_t t, uint32_t s, uint32_t m) {
    if (!gPlugNames) gPlugNames = [NSMutableDictionary dictionary];
    NSString *k = PlugKey(t, s, m), *n = gPlugNames[k];
    if (n) return n;
    AudioComponentDescription d = {t, s, m, 0, 0};
    AudioComponent c = AudioComponentFindNext(NULL, &d);
    CFStringRef cn = NULL;
    if (c && !AudioComponentCopyName(c, &cn) && cn) n = (__bridge_transfer NSString *)cn;
    if (!n) n = SS(@"не установлен", @"not installed");
    NSRange r = [n rangeOfString:@": "];                 // "Maker: Name" -> "Name"
    if (r.location != NSNotFound) n = [n substringFromIndex:NSMaxRange(r)];
    gPlugNames[k] = n;
    return n;
}

@interface MKPlugEditor : NSObject <NSWindowDelegate>
@property (strong) NSWindow *window;
@property uint32_t pid;
@property (copy) void (^closed)(uint32_t pid);
- (BOOL)openPlug:(chain_plug)pl;
- (void)saveState;
@end
@implementation MKPlugEditor { AudioUnit _u; AUEventListenerRef _l; BOOL _dirty; double _lastMove; NSTimer *_t; }
static void PlugEvent(void *ref, void *obj, const AudioUnitEvent *ev, UInt64 host, AudioUnitParameterValue v) {
    (void)obj; (void)host;
    MKPlugEditor *e = (__bridge MKPlugEditor *)ref;
    if (ev->mEventType != kAudioUnitEvent_ParameterValueChange) return;
    const AudioUnitParameter *p = &ev->mArgument.mParameter;
    mm_send_param(e.pid, p->mParameterID, p->mScope, p->mElement, v);
    [e moved];
}
- (void)moved { _dirty = YES; _lastMove = CACurrentMediaTime(); }
- (BOOL)openPlug:(chain_plug)pl {
    self.pid = pl.id;
    AudioComponentDescription d = {pl.type, pl.sub, pl.manu, 0, 0};
    AudioComponent c = AudioComponentFindNext(NULL, &d);
    if (!c || AudioComponentInstanceNew(c, &_u)) { _u = NULL; return NO; }
    AudioStreamBasicDescription f = {48000, kAudioFormatLinearPCM, kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved, 4, 1, 4, 2, 32, 0};
    AudioUnitSetProperty(_u, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &f, sizeof f);
    AudioUnitSetProperty(_u, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &f, sizeof f);
    AudioUnitInitialize(_u);
    char path[1200]; ph_state_path(pl.id, path, sizeof path);       // the state the bridge plays
    NSData *data = [NSData dataWithContentsOfFile:@(path)];
    if (data) {
        id plist = [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:nil];
        if (plist) { CFPropertyListRef r = (__bridge CFPropertyListRef)plist; AudioUnitSetProperty(_u, kAudioUnitProperty_ClassInfo, kAudioUnitScope_Global, 0, &r, sizeof r); }
    }
    NSView *view = nil;                                                // the plugin's own editor, else a generic one
    UInt32 sz = 0; Boolean wr = 0;
    if (!AudioUnitGetPropertyInfo(_u, kAudioUnitProperty_CocoaUI, kAudioUnitScope_Global, 0, &sz, &wr) && sz >= sizeof(AudioUnitCocoaViewInfo)) {
        AudioUnitCocoaViewInfo *vi = malloc(sz);
        if (!AudioUnitGetProperty(_u, kAudioUnitProperty_CocoaUI, kAudioUnitScope_Global, 0, vi, &sz)) {
            NSBundle *b = [NSBundle bundleWithURL:(__bridge NSURL *)vi->mCocoaAUViewBundleLocation];
            Class cls = [b classNamed:(__bridge NSString *)vi->mCocoaAUViewClass[0]];
            if (cls && [cls instancesRespondToSelector:@selector(uiViewForAudioUnit:withSize:)]) {
                id<AUCocoaUIBase> fac = [cls new];
                view = [fac uiViewForAudioUnit:_u withSize:NSZeroSize];
            }
            CFRelease(vi->mCocoaAUViewBundleLocation);
            for (UInt32 i = 0; i < (sz - sizeof(CFURLRef)) / sizeof(CFStringRef); i++) CFRelease(vi->mCocoaAUViewClass[i]);
        }
        free(vi);
    }
    if (!view) { AUGenericView *g = [[AUGenericView alloc] initWithAudioUnit:_u]; g.showsExpertParameters = YES; view = g; }
    AUEventListenerCreate(PlugEvent, (__bridge void *)self, CFRunLoopGetMain(), kCFRunLoopDefaultMode, 0.005f, 0.005f, &_l);
    UInt32 psz = 0;
    if (!AudioUnitGetPropertyInfo(_u, kAudioUnitProperty_ParameterList, kAudioUnitScope_Global, 0, &psz, NULL) && psz) {
        AudioUnitParameterID *ids = malloc(psz);
        AudioUnitGetProperty(_u, kAudioUnitProperty_ParameterList, kAudioUnitScope_Global, 0, ids, &psz);
        for (UInt32 i = 0; i < psz / sizeof *ids; i++) {
            AudioUnitEvent ev = {.mEventType = kAudioUnitEvent_ParameterValueChange};
            ev.mArgument.mParameter = (AudioUnitParameter){_u, ids[i], kAudioUnitScope_Global, 0};
            AUEventListenerAddEventType(_l, (__bridge void *)self, &ev);
        }
        free(ids);
    }
    NSSize vs = view.frame.size; if (vs.width < 200) vs = NSMakeSize(480, 320);
    self.window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, vs.width, vs.height)
                                              styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable backing:NSBackingStoreBuffered defer:NO];
    self.window.releasedWhenClosed = NO;
    self.window.title = PlugName(pl.type, pl.sub, pl.manu);
    self.window.contentView = view;
    self.window.delegate = self;
    view.postsFrameChangedNotifications = YES;
    __weak NSWindow *ww = self.window;
    [[NSNotificationCenter defaultCenter] addObserverForName:NSViewFrameDidChangeNotification object:view queue:nil usingBlock:^(NSNotification *n) {
        NSView *v = n.object; if (ww && !NSEqualSizes(ww.contentView.frame.size, v.frame.size)) [ww setContentSize:v.frame.size];
    }];
    [self.window center];
    [self.window makeKeyAndOrderFront:nil];
    __weak MKPlugEditor *we = self;
    _t = [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *t) { (void)t; [we idle]; }];
    return YES;
}
- (void)idle { if (_dirty && CACurrentMediaTime() - _lastMove > 2.0) [self saveState]; }
- (void)saveState {
    if (!_u) return;
    _dirty = NO;
    CFPropertyListRef pl = NULL; UInt32 sz = sizeof pl;
    if (AudioUnitGetProperty(_u, kAudioUnitProperty_ClassInfo, kAudioUnitScope_Global, 0, &pl, &sz) || !pl) return;
    NSData *d = [NSPropertyListSerialization dataWithPropertyList:(__bridge id)pl format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    CFRelease(pl);
    char path[1200]; ph_state_path(self.pid, path, sizeof path);
    NSString *p = @(path);
    [[NSFileManager defaultManager] createDirectoryAtPath:p.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    [d writeToFile:p atomically:YES];
}
- (void)windowWillClose:(NSNotification *)n {
    (void)n;
    [self saveState];
    [_t invalidate]; _t = nil;
    if (_l) { AUListenerDispose(_l); _l = NULL; }
    self.window.contentView = nil;
    if (_u) { AudioUnitUninitialize(_u); AudioComponentInstanceDispose(_u); _u = NULL; }
    if (self.closed) self.closed(self.pid);
}
@end

// The plugin strip: lamp = on/off, name = open the editor, × = remove, "+ Plugin" = pick one.
// Move plugin `from` to position `to`, the others keep their order.
static void PlugMove(chain_entry *e, int from, int to) {
    if (from < 0 || to < 0 || from >= e->nplug || to >= e->nplug || from == to) return;
    chain_plug pl = e->plug[from];
    if (to > from) memmove(&e->plug[from], &e->plug[from + 1], (size_t)(to - from) * sizeof pl);
    else memmove(&e->plug[to + 1], &e->plug[to], (size_t)(from - to) * sizeof pl);
    e->plug[to] = pl;
}

@interface MKPlugs : NSView
@property CGFloat hintEnd;                       // the hint text stops here (app switches sit to the right); 0 = full width
@property (copy) chain_entry *(^entry)(void);
@property (copy) void (^willChange)(void);      // before the list is edited (undo)
@property (copy) void (^changed)(void);
@property (copy) void (^open)(chain_plug pl);
@property (copy) void (^removed)(uint32_t pid);
@end
@implementation MKPlugs { NSMutableArray<NSArray<NSValue *> *> *_hits; NSRect _add; int _press, _drop; CGFloat _pressX, _dragX; BOOL _moving; }
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { (void)e; return YES; }
- (void)drawRect:(NSRect)r {
    (void)r;
    chain_entry *e = self.entry ? self.entry() : NULL; if (!e) return;
    _hits = [NSMutableArray array];
    CGContextRef g = NSGraphicsContext.currentContext.CGContext;
    NSFont *f = F(11.5, NSFontWeightMedium);
    CGFloat h = self.bounds.size.height - 8, x = 0;
    Text(Silk(@"Plugins"), NSMakePoint(0, 6 + (h - 12) / 2), F(10, NSFontWeightSemibold), kDim, 0, 0.9);
    x = 86;
    for (int i = 0; i < e->nplug; i++) {
        chain_plug *pl = &e->plug[i];
        NSString *name = PlugName(pl->type, pl->sub, pl->manu);
        CGFloat w = MIN([name sizeWithAttributes:@{NSFontAttributeName: f}].width + 56, 220);
        if (x + w > self.bounds.size.width - 120) break;
        NSRect c = NSMakeRect(x, 4, w, h);
        BOOL on = pl->on;
        NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:c xRadius:7 yRadius:7];
        [[[NSGradient alloc] initWithStartingColor:on ? RGB(0x3a3d40, 1) : RGB(0x26282a, 1) endingColor:on ? RGB(0x2f3134, 1) : RGB(0x1d1e20, 1)] drawInBezierPath:bp angle:-90];
        [(on ? RGB(0x5b5f62, 1) : RGB(0x2f3234, 1)) setStroke]; bp.lineWidth = 1; [bp stroke];
        NSRect led = NSMakeRect(c.origin.x + 10, NSMidY(c) - 3.5, 7, 7);
        CGContextSaveGState(g);
        if (on) CGContextSetShadowWithColor(g, CGSizeZero, 6, RGB(0xffb54a, 1).CGColor);
        [(on ? RGB(0xf7d58a, 1) : RGB(0x3b3426, 1)) setFill]; [[NSBezierPath bezierPathWithOvalInRect:led] fill];
        CGContextRestoreGState(g);
        NSRect nameR = NSMakeRect(c.origin.x + 23, c.origin.y, w - 23 - 24, h);
        NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new]; ps.lineBreakMode = NSLineBreakByTruncatingTail;
        [name drawInRect:NSMakeRect(nameR.origin.x, NSMidY(c) - 8, nameR.size.width, 16) withAttributes:@{NSFontAttributeName: f, NSForegroundColorAttributeName: on ? kText : kFaint, NSParagraphStyleAttributeName: ps}];
        NSRect xr = NSMakeRect(NSMaxX(c) - 22, c.origin.y, 22, h);
        Text(@"×", NSMakePoint(NSMidX(xr), NSMidY(c) - 9), F(14, NSFontWeightRegular), kDim, 1, 0);
        [_hits addObject:@[[NSValue valueWithRect:NSMakeRect(c.origin.x, c.origin.y, 22, h)], [NSValue valueWithRect:nameR], [NSValue valueWithRect:xr]]];
        Text(@"›", NSMakePoint(NSMaxX(c) + 9, NSMidY(c) - 9), F(13, NSFontWeightRegular), RGB(0x55595c, 1), 1, 0);
        x += w + 18;
    }
    if (_moving && _press >= 0 && _press < (int)_hits.count) {           // dragged chip and where it lands
        NSRect c = NSUnionRect(_hits[_press][0].rectValue, _hits[_press][2].rectValue);
        NSRect m = NSOffsetRect(c, _dragX - _pressX, -2);
        NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:m xRadius:7 yRadius:7];
        CGContextSaveGState(g); CGContextSetShadowWithColor(g, CGSizeMake(0, 4), 8, RGB(0, 0.7).CGColor);
        [RGB(0x45484b, 0.95) setFill]; [bp fill]; CGContextRestoreGState(g);
        [RGB(0xf7d58a, 0.9) setStroke]; bp.lineWidth = 1.2; [bp stroke];
        chain_plug *pl = &e->plug[_press];
        Text(PlugName(pl->type, pl->sub, pl->manu), NSMakePoint(NSMidX(m), NSMidY(m) - 8), f, kText, 1, 0);
        CGFloat lx = _drop < (int)_hits.count ? NSMinX(_hits[_drop][0].rectValue) - 9 : NSMaxX(_hits.lastObject[2].rectValue) + 9;
        [RGB(0xf7d58a, 1) setFill]; FillOver(NSMakeRect(lx - 1, 2, 2, h + 4));
    }
    NSString *add = @"+ PLUGIN";
    CGFloat w = [add sizeWithAttributes:@{NSFontAttributeName: f}].width + 26;
    _add = e->nplug < CHAIN_PLUGS ? NSMakeRect(x, 4, w, h) : NSZeroRect;
    if (!NSIsEmptyRect(_add)) {
        NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(_add, 0.5, 0.5) xRadius:7 yRadius:7];
        CGFloat dash[] = {3, 3}; [bp setLineDash:dash count:2 phase:0];
        [RGB(0x6a6e71, 1) setStroke]; bp.lineWidth = 1; [bp stroke];
        Text(add, NSMakePoint(NSMidX(_add), NSMidY(_add) - 8), f, kDim, 1, 0);
    }
    if (!e->nplug) {                                     // the longest hint that fits before the app switches, or none
        CGFloat end = self.hintEnd > 0 ? self.hintEnd : self.bounds.size.width, hx = NSMaxX(_add) + 14;
        for (NSString *h in @[SS(@"эффекты, установленные на Маке (Audio Unit), — после встроенной обработки", @"effects installed on this Mac (Audio Unit), after the built-in processing"),
                              SS(@"эффекты Audio Unit с Мака", @"Audio Unit effects from this Mac")]) {
            if (hx + [h sizeWithAttributes:@{NSFontAttributeName: F(10.5, NSFontWeightRegular)}].width <= end) {
                Text(h, NSMakePoint(hx, NSMidY(_add) - 7), F(10.5, NSFontWeightRegular), kFaint, 0, 0);
                break;
            }
        }
    }
}
- (void)mouseDown:(NSEvent *)ev {
    NSPoint pt = [self convertPoint:ev.locationInWindow fromView:nil];
    chain_entry *e = self.entry ? self.entry() : NULL; if (!e) return;
    for (NSUInteger i = 0; i < _hits.count && (int)i < e->nplug; i++) {
        if (NSPointInRect(pt, _hits[i][0].rectValue)) { if (self.willChange) self.willChange(); e->plug[i].on = !e->plug[i].on; self.changed(); [self setNeedsDisplay:YES]; return; }
        if (NSPointInRect(pt, _hits[i][1].rectValue)) { _press = (int)i; _pressX = _dragX = pt.x; _moving = NO; return; }   // click opens, drag moves
        if (NSPointInRect(pt, _hits[i][2].rectValue)) {
            if (self.willChange) self.willChange();
            uint32_t pid = e->plug[i].id;
            memmove(&e->plug[i], &e->plug[i + 1], (size_t)(e->nplug - (int)i - 1) * sizeof(chain_plug));
            e->nplug--;
            self.changed(); self.removed(pid); [self setNeedsDisplay:YES]; return;
        }
    }
    _press = -1;
    if (NSPointInRect(pt, _add)) [[self pluginMenu] popUpMenuPositioningItem:nil atLocation:NSMakePoint(_add.origin.x, NSMaxY(_add) + 4) inView:self];
}
- (void)mouseDragged:(NSEvent *)ev {
    if (_press < 0) return;
    NSPoint pt = [self convertPoint:ev.locationInWindow fromView:nil];
    if (!_moving && fabs(pt.x - _pressX) < 5) return;
    _moving = YES; _dragX = pt.x;
    _drop = 0;                                                      // where it would land: before the first chip whose middle is right of the mouse
    for (NSUInteger i = 0; i < _hits.count; i++) {
        NSRect c = NSUnionRect(_hits[i][0].rectValue, _hits[i][2].rectValue);
        if (pt.x > NSMidX(c)) _drop = (int)i + 1;
    }
    [[NSCursor closedHandCursor] set];
    [self setNeedsDisplay:YES];
}
- (void)mouseUp:(NSEvent *)ev {
    (void)ev;
    chain_entry *e = self.entry ? self.entry() : NULL;
    int from = _press; _press = -1;
    if (!e || from < 0 || from >= e->nplug) return;
    if (!_moving) { self.open(e->plug[from]); return; }
    _moving = NO; [[NSCursor arrowCursor] set];
    int to = _drop > from ? _drop - 1 : _drop;
    if (to != from && to >= 0 && to < e->nplug) {
        if (self.willChange) self.willChange();
        PlugMove(e, from, to);
        self.changed();
    }
    [self setNeedsDisplay:YES];
}
- (NSMenu *)pluginMenu {
    NSMutableDictionary<NSString *, NSMutableArray *> *byMaker = [NSMutableDictionary dictionary];
    const OSType types[2] = {kAudioUnitType_Effect, kAudioUnitType_MusicEffect};
    for (int ti = 0; ti < 2; ti++) {
        AudioComponentDescription d = {types[ti], 0, 0, 0, 0};
        for (AudioComponent c = AudioComponentFindNext(NULL, &d); c; c = AudioComponentFindNext(c, &d)) {
            AudioComponentDescription cd; AudioComponentGetDescription(c, &cd);
            CFStringRef cn = NULL; if (AudioComponentCopyName(c, &cn) || !cn) continue;
            NSString *full = (__bridge_transfer NSString *)cn, *maker = @"—", *name = full;
            NSRange r = [full rangeOfString:@": "];
            if (r.location != NSNotFound) { maker = [full substringToIndex:r.location]; name = [full substringFromIndex:NSMaxRange(r)]; }
            if (!byMaker[maker]) byMaker[maker] = [NSMutableArray array];
            [byMaker[maker] addObject:@{@"name": name, @"d": [NSValue valueWithBytes:&cd objCType:@encode(AudioComponentDescription)]}];
        }
    }
    NSMenu *m = [NSMenu new]; m.autoenablesItems = NO;
    if (!byMaker.count) [m addItemWithTitle:SS(@"Плагинов Audio Unit не найдено", @"No Audio Unit plugins found") action:nil keyEquivalent:@""].enabled = NO;
    for (NSString *maker in [byMaker.allKeys sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)]) {
        NSMenuItem *mi = [m addItemWithTitle:maker action:nil keyEquivalent:@""];
        NSMenu *sub = [NSMenu new];
        for (NSDictionary *p in [byMaker[maker] sortedArrayUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"name" ascending:YES selector:@selector(localizedCaseInsensitiveCompare:)]]]) {
            NSMenuItem *it = [sub addItemWithTitle:p[@"name"] action:@selector(addPlug:) keyEquivalent:@""];
            it.target = self; it.representedObject = p[@"d"];
        }
        mi.submenu = sub;
    }
    return m;
}
- (void)addPlug:(NSMenuItem *)it {
    chain_entry *e = self.entry ? self.entry() : NULL; if (!e || e->nplug >= CHAIN_PLUGS) return;
    AudioComponentDescription d; [it.representedObject getValue:&d];
    if (self.willChange) self.willChange();
    chain_plug pl = {arc4random() | 1, d.componentType, d.componentSubType, d.componentManufacturer, 1};
    e->plug[e->nplug++] = pl;
    self.changed(); [self setNeedsDisplay:YES];
    self.open(pl);
}
@end

@interface MKSidebar : NSView
@property (strong) NSArray<NSDictionary *> *rows;    // key, name, sub, icon, fx
@property (nonatomic, copy) NSString *selected;
@property (strong) NSMutableDictionary<NSString *, NSNumber *> *levels;   // key -> dB
@property (copy) void (^pick)(NSString *key);
@property NSInteger draws;                       // tests: how many times it was drawn
@end
@implementation MKSidebar
- (BOOL)isFlipped { return YES; }
// The highlight must move with the click: before, the list showed it only on its next redraw (levels, app list).
- (void)setSelected:(NSString *)s { if ([_selected isEqual:s]) return; _selected = [s copy]; [self setNeedsDisplay:YES]; }
- (void)drawRect:(NSRect)r {
    self.draws++;
    (void)r;
    NSRect b = self.bounds;
    [RGB(0x1b1c1e, 1) setFill]; FillOver(b);
    [NoiseColor() setFill]; NSRectFillUsingOperation(b, NSCompositingOperationSourceOver);
    [RGB(0x0c0d0e, 1) setFill]; FillOver(NSMakeRect(NSMaxX(b) - 1, 0, 1, b.size.height));
    [[NSApp applicationIconImage] drawInRect:NSMakeRect(18, 40, 36, 36) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
    DrawAt(@"Mona", NSMakePoint(62, 39), @{NSFontAttributeName: F(17, NSFontWeightBold), NSForegroundColorAttributeName: kText});
    DrawAt(SS(@"звук и эффекты", @"sound and effects"), NSMakePoint(62, 60), @{NSFontAttributeName: F(11, NSFontWeightRegular), NSForegroundColorAttributeName: kDim});
    CGFloat y = 96;
    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new]; ps.lineBreakMode = NSLineBreakByTruncatingTail;
    for (NSUInteger i = 0; i < self.rows.count; i++) {
        NSDictionary *row = self.rows[i];
        if (row[@"section"]) {
            DrawAt(Silk(row[@"section"]), NSMakePoint(22, y + 6), @{NSFontAttributeName: F(9.5, NSFontWeightBold), NSKernAttributeName: @1.5, NSForegroundColorAttributeName: kFaint});
            y += 26;
        }
        NSRect rr = NSMakeRect(10, y, b.size.width - 20, 44);
        if ([row[@"key"] isEqual:self.selected]) {
            NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:rr xRadius:9 yRadius:9];
            [[[NSGradient alloc] initWithStartingColor:RGB(0x37393c, 1) endingColor:RGB(0x2c2e31, 1)] drawInBezierPath:p angle:0];
            [RGB(0x4a4d50, 1) setStroke]; [p stroke];
        }
        NSImage *icon = row[@"icon"];
        if (icon.size.width > 0) [icon drawInRect:NSMakeRect(rr.origin.x + 10, y + 9, 26, 26) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
        [row[@"name"] drawInRect:NSMakeRect(rr.origin.x + 44, y + 6, rr.size.width - 44 - 50, 17)
                  withAttributes:@{NSFontAttributeName: F(13, NSFontWeightMedium), NSForegroundColorAttributeName: kText, NSParagraphStyleAttributeName: ps}];
        [row[@"sub"] drawInRect:NSMakeRect(rr.origin.x + 44, y + 24, rr.size.width - 44 - 54, 14)
                 withAttributes:@{NSFontAttributeName: F(10.5, [row[@"live"] boolValue] ? NSFontWeightSemibold : NSFontWeightRegular),
                                  NSForegroundColorAttributeName: [row[@"live"] boolValue] ? RGB(0xf3dca0, 1) : kDim, NSParagraphStyleAttributeName: ps}];
        int fx = [row[@"fx"] intValue];
        if (fx) {
            NSRect br = NSMakeRect(NSMaxX(rr) - 46, y + 7, 38, 15);
            NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:br xRadius:4 yRadius:4];
            [RGB(0x4d4630, 1) setStroke]; [bp stroke];
            Text([NSString stringWithFormat:@"%d fx", fx], NSMakePoint(NSMidX(br), y + 8), FM(9.5, NSFontWeightSemibold), kGold, 1, 0);
        }
        float lv = [self.levels[row[@"key"]] floatValue];
        for (int s = 0; s < 8; s++) {                                    // small LED level
            float db = -48 + 51.0f * (s + 1) / 8; BOOL lit = self.levels[row[@"key"]] && lv >= db - 3;
            uint32_t c = db > -3 ? 0xe0735a : db > -12 ? 0xe9c46a : 0x93b56f;
            [RGB(c, lit ? 1 : 0.12) setFill];
            FillOver(NSMakeRect(NSMaxX(rr) - 45 + s * 4.5, y + 29, 3, 6));
        }
        y += 48;
    }
    NSString *help = SS(@"Ручки: тяни вверх-вниз или крути колесом, с ⇧ — точнее. Двойной клик по ручке — по умолчанию, по числу — ввести значение.",
                        @"Knobs: drag up/down or scroll, ⇧ for fine. Double-click a knob to reset, the number to type a value.");
    [help drawInRect:NSMakeRect(20, b.size.height - 80, b.size.width - 40, 66) withAttributes:@{NSFontAttributeName: F(10, NSFontWeightRegular), NSForegroundColorAttributeName: kFaint}];
}
- (void)mouseDown:(NSEvent *)e {
    NSPoint pt = [self convertPoint:e.locationInWindow fromView:nil];
    CGFloat y = 96;
    for (NSUInteger i = 0; i < self.rows.count; i++) {
        if (self.rows[i][@"section"]) y += 26;
        if (pt.y >= y && pt.y < y + 44) { if (self.pick) self.pick(self.rows[i][@"key"]); return; }
        y += 48;
    }
}
@end

@interface MKRoot : NSView
@property (copy) void (^onLayout)(void);
@end
@implementation MKRoot
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)r { [kBg setFill]; FillOver(r); [NoiseColor() setFill]; NSRectFillUsingOperation(r, NSCompositingOperationSourceOver); }
// The panel is designed at 1440 x 900. A bigger window zooms the whole panel evenly (like a larger photo of
// the same unit) instead of stretching modules apart: knobs, meters and text keep their proportions.
- (void)fitScale {
    NSSize f = self.frame.size;
    CGFloat k = MIN(2.0, MAX(1.0, MIN(f.width / 1440.0, f.height / 900.0)));
    NSSize b = NSMakeSize(floor(f.width / k), floor(f.height / k));
    if (!NSEqualRects(self.bounds, (NSRect){NSZeroPoint, b})) [self setBounds:(NSRect){NSZeroPoint, b}];
}
// AppKit keeps the old zoom when the frame changes, so the zoom is set again on every resize.
- (void)setFrameSize:(NSSize)s { [super setFrameSize:s]; [self fitScale]; if (self.onLayout) self.onLayout(); }
- (void)resizeSubviewsWithOldSize:(NSSize)s { [super resizeSubviewsWithOldSize:s]; if (self.onLayout) self.onLayout(); }
@end

// ------------------------------------------------------------------ the window

// Apps sent into the Mona mic: "bundle,dest,gainDb;..." (dest m / s / ms), the same spec the menu writes.
static NSMutableDictionary<NSString *, NSArray *> *AppSpecMap(void) {
    NSMutableDictionary *m = [NSMutableDictionary dictionary];
    for (NSString *e in [[NSString stringWithUTF8String:mona_apps() ?: ""] componentsSeparatedByString:@";"]) {
        NSArray *f = [e componentsSeparatedByString:@","];
        if (f.count >= 2 && [f[1] length]) m[f[0]] = @[f[1], f.count > 2 ? @([f[2] doubleValue]) : @(-6)];
    }
    return m;
}
static void SaveAppSpecMap(NSDictionary<NSString *, NSArray *> *m) {
    NSMutableArray *parts = [NSMutableArray array];
    for (NSString *k in [m.allKeys sortedArrayUsingSelector:@selector(compare:)])
        [parts addObject:[NSString stringWithFormat:@"%@,%@,%.0f", k, m[k][0], [m[k][1] doubleValue]]];
    mona_set_apps([parts componentsJoinedByString:@";"].UTF8String);
}
// Launch Services lookups are slow and an icon is a new object each time (the sidebar then redrew every
// refresh): both are kept per bundle ID.
static NSString *NameOfApp(NSString *bundle) {
    static NSMutableDictionary *memo; if (!memo) memo = [NSMutableDictionary dictionary];
    NSString *hit = memo[bundle]; if (hit) return hit;
    NSURL *u = [[NSWorkspace sharedWorkspace] URLForApplicationWithBundleIdentifier:bundle];
    NSString *n = u ? [[NSFileManager defaultManager] displayNameAtPath:u.path] : nil;
    return memo[bundle] = n.length ? [n stringByDeletingPathExtension] : bundle;
}
static NSImage *IconOfApp(NSString *bundle) {
    static NSMutableDictionary *memo; if (!memo) memo = [NSMutableDictionary dictionary];
    NSImage *hit = memo[bundle]; if (hit) return hit;
    NSURL *u = [[NSWorkspace sharedWorkspace] URLForApplicationWithBundleIdentifier:bundle];
    return memo[bundle] = u ? [[NSWorkspace sharedWorkspace] iconForFile:u.path] : [NSImage new];
}
static int CountFx(const chain_params *p) {
    if (p->on < 0.5f) return 0;
    int n = 0; float on[] = {p->gate_on, p->hpf_on, p->ds_on, p->comp_on, p->pitch_on, p->lofi_on, p->cho_on, p->dly_on, p->rev_on};
    for (size_t i = 0; i < sizeof on / sizeof *on; i++) n += on[i] > 0.5f;
    for (int b = 0; b < CHAIN_BANDS; b++) n += p->eq_on[b] > 0.5f;
    return n + (p->tube_model >= 1);
}
static float DB(float lin) { return 20 * log10f(lin + 1e-9f); }

static void Row(NSArray<NSView *> *views, CGFloat x0, CGFloat x1, CGFloat yTop) {   // spread evenly in a flipped parent
    CGFloat tw = 0; for (NSView *v in views) tw += v.frame.size.width;
    CGFloat gap = views.count > 1 ? (x1 - x0 - tw) / (views.count - 1) : 0, x = views.count > 1 ? x0 : (x0 + x1 - tw) / 2;
    if (gap > 22) { x += (gap - 22) * (views.count - 1) / 2; gap = 22; }
    for (NSView *v in views) { [v setFrameOrigin:NSMakePoint(round(x), round(yTop))]; x += v.frame.size.width + gap; }
}

@interface MonaSettings : NSObject <NSWindowDelegate>
@property (strong) NSWindow *window;
@property (strong) MKRoot *root;
@property (copy) NSString *target;
@property (strong) MKSidebar *side;
@property (strong) NSTextField *heading, *sub, *inLabel, *outLabel;
@property (strong) NSPopUpButton *preset;
@property (strong) NSButton *reset, *undoBtn, *redoBtn;
@property (strong) NSMutableArray<NSData *> *undoStack, *redoStack;
@property (copy) NSString *userPreset;     // user preset last loaded (until the next edit)
@property (strong) id keyMonitor;
@property (strong) MKLed *bypass, *vuGR, *vuOut, *gateOpen, *dsPower;
@property (strong) MKMeter *inMeter, *outMeter, *compGR, *dsGR;
@property (strong) MKKnob *outKnob, *model;
@property (strong) MKChain *chain;
@property (strong) MKPlugs *plugs;
@property (strong) NSMutableDictionary<NSNumber *, MKPlugEditor *> *editors;
@property (strong) MKPanel *eqPanel, *compPanel, *dynPanel, *tubePanel, *fxPanel;
@property (strong) MKEQ *eq;
@property (strong) MKTransfer *transfer;
@property (strong) MKVU *vu;
@property (strong) NSMutableArray<MKKnob *> *knobs;
@property (strong) NSMutableArray<MKLed *> *leds, *bandLeds, *fxTabs;
@property (strong) MKBandTabs *bandTabs;
@property (strong) MKLed *bandPower, *fxPower;
@property (strong) MKSeg *bandType, *slopeSeg;
@property (strong) NSMutableArray<MKSeg *> *segs, *rtaSegs;
@property (strong) NSArray<MKKnob *> *bandKnobs;
@property (strong) MKHold *solo;
@property (strong) NSTextField *rtaLabel;
@property (strong) NSMutableArray<NSView *> *fxPages;
@property (strong) NSMutableArray<MKFxViz *> *fxViz;
@property (strong) NSMutableArray<NSArray<MKKnob *> *> *fxKnobs;
@property (strong) NSArray<MKKnob *> *compKnobs, *gateKnobs, *dsKnobs, *tubeKnobs;
@property int fxTab;
@property (strong) MKLed *toMic, *muteLed;
@property (strong) NSView *setupView;
@property (strong) NSArray<NSDictionary *> *lastApps;   // AudioApps(), refreshed off the main thread
@property (strong) MKPanel *inPanel, *monPanel, *recPanel, *appsPanel, *toolsPanel;
@property (strong) NSPopUpButton *inPop, *chPop, *mixPop, *monPop, *routePop;
@property (strong) MKSeg *destSeg;
@property (strong) MKKnob *micKnob, *gainKnob;
@property (strong) MKLed *loopLed, *recLed, *limLed, *stereoLed;
@property (strong) MKMeter *bigIn;
@property (strong) NSTextField *recTime, *inNote, *monNote, *recNote, *appsNote, *routeLabel;
@property (strong) MKPush *filesBtn, *resetAppsBtn, *scopeBtn, *webBtn;
@property (strong) NSMutableDictionary<NSString *, NSNumber *> *pendingCfg;
@property int loopChannel;
@property (strong) MKKnob *volKnob;
@property (strong) MKPush *eqDef, *compDef, *gateDef, *dsDef, *tubeDef, *fxDef;
@property (strong) NSTimer *timer;
@property (strong) id link;          // CADisplayLink on macOS 14+: frames at the display rate (120 Hz on ProMotion)
- (chain_entry *)E;
- (void)bench;
- (void)openPlug:(chain_plug)pl;
@end

@implementation MonaSettings {
    chain_file _f;
    int64_t _mtime;
    BOOL _dirty; double _lastFlush, _lastPoll, _lastList;
    FFTSetup _fft; float _spec[256], _hold[256], _holdT[256]; float _win[4096];
    float _eqDyn[6];
    BOOL _gesture; NSString *_lastKey; double _lastSetT;
}

// ---- model

- (NSString *)chainTarget { return [self.target isEqual:@"setup"] ? @"voice" : self.target; }
- (chain_params *)P { return chain_find(&_f, self.chainTarget.UTF8String, true); }
- (chain_entry *)E { return chain_entry_find(&_f, self.chainTarget.UTF8String, true); }
- (void)reload { mona_chains_load(&_f); _mtime = mona_chains_mtime(); }
- (void)flush {
    if (!_dirty) return;
    chain_entry mine = *[self E];
    mona_chains_load(&_f);                                  // other targets stay as the file has them
    *[self E] = mine;
    mona_chains_save(&_f);
    _mtime = mona_chains_mtime(); _dirty = NO; _lastFlush = CACurrentMediaTime();
}
// ---- history: up to 100 steps, each a copy of one target's settings before the change
typedef struct { char target[256]; chain_entry e; } UndoStep;
- (NSData *)snapshot {
    UndoStep st; memset(&st, 0, sizeof st);
    snprintf(st.target, sizeof st.target, "%s", self.target.UTF8String);
    st.e = *[self E];
    return [NSData dataWithBytes:&st length:sizeof st];
}
- (void)record {
    if (!self.target) return;
    if (!self.undoStack) { self.undoStack = [NSMutableArray array]; self.redoStack = [NSMutableArray array]; }
    [self.undoStack addObject:[self snapshot]];
    if (self.undoStack.count > 100) [self.undoStack removeObjectAtIndex:0];
    [self.redoStack removeAllObjects];
    self.userPreset = nil;
    [self updateHistoryButtons];
}
- (void)restore:(NSData *)d pushTo:(NSMutableArray *)other {
    const UndoStep *st = d.bytes;
    NSString *t = [NSString stringWithUTF8String:st->target];
    if (![t isEqual:self.target]) [self pick:t];
    [other addObject:[self snapshot]];
    if (other.count > 100) [other removeObjectAtIndex:0];
    *[self E] = st->e;
    [self E]->p.eq_solo = 0;
    _dirty = YES; [self flush]; [self sync];
    [self.plugs setNeedsDisplay:YES];
    [self updateHistoryButtons];
}
// MONA_SELFTEST=1: history, presets and plugin order, run against the real window code (scratch HOME only).
// MONA_LAYOUTCHECK=1: draw the window at several sizes and sources, report text that overlaps other text or
// controls, runs out of its view, or is cut short in a label.
- (void)collectControls:(NSView *)v into:(NSMutableArray *)out {
    if (v.hidden || v.alphaValue < 0.05) return;
    if ([v isKindOfClass:[NSTextField class]]) {
        NSTextField *t = (NSTextField *)v;
        if (t.stringValue.length) {
            NSSize is = t.attributedStringValue.size; NSRect f = t.bounds;
            CGFloat w = MIN(is.width, f.size.width), x = t.alignment == NSTextAlignmentCenter ? (f.size.width - w) / 2 : t.alignment == NSTextAlignmentRight ? f.size.width - w : 0;
            [gLCText addObject:@{@"t": t.stringValue, @"r": [NSValue valueWithRect:[t convertRect:NSMakeRect(x + 2, (f.size.height - is.height) / 2, w - 2, is.height) toView:nil]],
                                 @"clip": [NSValue valueWithRect:[t.superview convertRect:t.superview.visibleRect toView:nil]], @"v": t,
                                 @"cut": @(!t.editable && (t.cell.wraps ? [t.cell cellSizeForBounds:NSMakeRect(0, 0, f.size.width, 1e4)].height > f.size.height + 0.5
                                                                        : is.width > f.size.width + 0.5))}];
        }
        return;
    }
    if ([v isKindOfClass:[NSButton class]] || [v isKindOfClass:[NSPopUpButton class]] || [v isKindOfClass:[MKSeg class]] || [v isKindOfClass:[MKLed class]] || [v isKindOfClass:[MKPush class]] || [v isKindOfClass:[MKMeter class]])
        [out addObject:v];
    for (NSView *c in v.subviews) [self collectControls:c into:out];
}
- (int)layoutCheckNamed:(NSString *)name {
    NSView *root = self.window.contentView;
    [root layoutSubtreeIfNeeded];
    if (getenv("MONA_LAYOUTCHECK_V")) printf("%s frame %s bounds %s\n", name.UTF8String, NSStringFromRect(root.frame).UTF8String, NSStringFromRect(root.bounds).UTF8String);
    gLCText = [NSMutableArray array]; gLC = YES;
    NSBitmapImageRep *rep = [root bitmapImageRepForCachingDisplayInRect:root.bounds];
    [root cacheDisplayInRect:root.bounds toBitmapImageRep:rep];
    gLC = NO;
    NSMutableArray<NSView *> *controls = [NSMutableArray array];
    [self collectControls:root into:controls];
    NSMutableSet *seen = [NSMutableSet set]; NSMutableArray *T = [NSMutableArray array];
    for (NSDictionary *d in gLCText) {
        NSString *k = [NSString stringWithFormat:@"%@|%@", d[@"t"], NSStringFromRect(NSIntegralRect([d[@"r"] rectValue]))];
        if (![seen containsObject:k]) { [seen addObject:k]; [T addObject:d]; }
    }
    int bad = 0;
    for (NSDictionary *a in T) {
        NSRect r = NSInsetRect([a[@"r"] rectValue], 0.5, 1.5);           // glyph boxes carry some air above and below
        if ([a[@"cut"] boolValue]) { printf("  [%s] cut short: \"%s\"\n", name.UTF8String, [a[@"t"] UTF8String]); bad++; }
        NSRect clip = [a[@"clip"] rectValue];
        if (!NSContainsRect(NSInsetRect(clip, -1, -1), r) && !NSIsEmptyRect(NSIntersectionRect(clip, r))) {
            printf("  [%s] runs out of its view: \"%s\" %s\n", name.UTF8String, [a[@"t"] UTF8String], NSStringFromRect(r).UTF8String); bad++;
        }
        for (NSDictionary *b in T) {
            if (a == b || (__bridge void *)a > (__bridge void *)b) continue;
            NSRect q = NSInsetRect([b[@"r"] rectValue], 0.5, 1.5), x = NSIntersectionRect(r, q);
            if (x.size.width > 1 && x.size.height > 1) {
                printf("  [%s] text over text: \"%s\" / \"%s\"\n", name.UTF8String, [a[@"t"] UTF8String], [b[@"t"] UTF8String]); bad++;
            }
        }
        NSView *av = a[@"v"];
        for (NSView *c in controls) {
            if (av == c || [av isDescendantOf:c]) continue;
            NSRect cf = [c convertRect:c.bounds toView:nil];
            if ([c isKindOfClass:[MKLed class]]) cf = NSInsetRect(cf, 2, 2);
            NSRect x = NSIntersectionRect(r, cf);
            if (x.size.width > 1 && x.size.height > 1) {
                NSString *cn = [c isKindOfClass:[NSButton class]] ? ((NSButton *)c).title : [c isKindOfClass:[MKLed class]] ? ((MKLed *)c).title : NSStringFromClass(c.class);
                printf("  [%s] text over a control: \"%s\" / %s \"%s\"\n", name.UTF8String, [a[@"t"] UTF8String], NSStringFromClass(c.class).UTF8String, cn.UTF8String); bad++;
            }
        }
    }
    return bad;
}
- (BOOL)layoutCheck {
    int bad = 0;
    NSArray *sizes = @[@[@1320, @820], @[@1440, @900], @[@1920, @1080], @[@2514, @1355], @[@2560, @1440]];
    NSMutableArray *targets = [NSMutableArray arrayWithObjects:@"voice", @"setup", nil];
    for (NSDictionary *row in self.side.rows) if (![targets containsObject:row[@"key"]]) { [targets addObject:row[@"key"]]; break; }
    for (NSString *t in targets) {
        [self pick:t];
        for (NSArray *sz in sizes) {
            [self.window setContentSize:NSMakeSize([sz[0] doubleValue], [sz[1] doubleValue])];
            for (int tab = 0; tab < ([t isEqual:@"setup"] ? 1 : (int)self.fxTabs.count); tab++) {
                [self showTab:tab];
                NSString *name = [NSString stringWithFormat:@"%@ %@x%@ fx%d", [t isEqual:@"voice"] || [t isEqual:@"setup"] ? t : @"app", sz[0], sz[1], tab];
                bad += [self layoutCheckNamed:name];
            }
        }
    }
    printf("%s (%d)\n", bad ? "layout problems found" : "layout clean", bad);
    return bad == 0;
}
- (BOOL)selfTest {
    int fails = 0;
    #define CHECK(c, msg) do { if (c) printf("ok   %s\n", msg); else { printf("FAIL %s\n", msg); fails++; } } while (0)
    [self pick:@"voice"];
    chain_defaults([self P]); [self.undoStack removeAllObjects]; [self.redoStack removeAllObjects];
    _gesture = NO; _lastKey = nil;
    float d0 = [self P]->comp_thr;
    [self set:@"comp.thr" value:-40]; _lastKey = nil;
    [self set:@"comp.ratio" value:8]; _lastKey = nil;
    [self set:@"eq3.db" value:6];
    CHECK(self.undoStack.count == 3, "three edits = three steps");
    [self set:@"eq3.db" value:7]; [self set:@"eq3.db" value:8];          // a quick burst on one control
    CHECK(self.undoStack.count == 3, "a burst on one control is one step");
    [self undo:nil];
    CHECK([self P]->eq_db[2] == 0 && [self P]->comp_ratio == 8, "undo restores the EQ band, keeps the rest");
    [self undo:nil]; [self undo:nil];
    CHECK([self P]->comp_thr == d0, "undo back to the start");
    [self redo:nil];
    CHECK([self P]->comp_thr == -40 && [self P]->comp_ratio != 8, "redo one step");
    [self redo:nil]; [self redo:nil];
    CHECK([self P]->eq_db[2] == 8, "redo to the end");
    for (int i = 0; i < 130; i++) { _lastKey = nil; [self set:@"out.db" value:(float)(i % 12)]; }
    CHECK(self.undoStack.count == 100, "history keeps 100 steps");
    [self resetAll:nil];
    CHECK([self P]->eq_db[2] == 0, "reset");
    [self undo:nil];
    CHECK([self P]->eq_db[2] == 8, "reset can be undone");
    // DEFAULT of one module
    [self P]->comp_thr = -45; [self P]->eq_db[1] = 5; [self P]->hpf_hz = 200; [self P]->gate_thr = -20;
    [self defaults:@[@"comp."]];
    CHECK([self P]->comp_thr == -22 && [self P]->eq_db[1] == 5 && [self P]->gate_thr == -20, "compressor DEFAULT leaves the other modules");
    [self defaults:@[@"eq", @"hpf.", @"lpf."]];
    CHECK([self P]->eq_db[1] != 5 && [self P]->hpf_hz == 80 && [self P]->gate_thr == -20, "EQ DEFAULT resets bands and cuts");
    [self undo:nil];
    CHECK([self P]->eq_db[1] == 5 && [self P]->hpf_hz == 200, "module DEFAULT can be undone");
    self.fxTab = 1; [self P]->dly_mix = 0.9f; [self P]->rev_mix = 0.9f;
    self.fxDef.pressed();
    CHECK([self P]->dly_mix != 0.9f && [self P]->rev_mix == 0.9f, "effects DEFAULT resets only the open effect");
    // an app into the mic (writes config.json of this HOME only)
    {
        NSString *app = nil;
        for (NSDictionary *row in self.side.rows) if (![row[@"key"] isEqual:@"voice"] && ![row[@"key"] isEqual:@"setup"]) { app = row[@"key"]; break; }
        if (app) {
            NSString *before = [NSString stringWithUTF8String:mona_apps()], *beforeR = [NSString stringWithUTF8String:mona_routes()];
            [self pick:app];
            CHECK(!self.toMic.hidden && !self.destSeg.hidden && !self.micKnob.hidden && !self.routePop.hidden, "app page shows TO MIC, where, mic level and output");
            [self sendAppToMic:YES];
            CHECK(AppSpecMap()[app] != nil, "TO MIC on adds the app");
            [self set:@"app.dest" value:0]; [self flushUI];
            CHECK([AppSpecMap()[app][0] isEqual:@"m"], "where: MONO");
            [self set:@"app.mic" value:-12]; [self flushUI];
            CHECK([AppSpecMap()[app][1] intValue] == -12 && [AppSpecMap()[app][0] isEqual:@"m"], "mic level keeps where");
            [self sendAppToMic:NO];
            CHECK(AppSpecMap()[app] == nil, "TO MIC off removes it");
            [self set:@"app.dest" value:1]; [self flushUI];
            CHECK([AppSpecMap()[app][0] isEqual:@"s"], "choosing where turns TO MIC on");
            mona_set_apps(before.UTF8String);
            if (self.routePop.numberOfItems > 1) {
                [self.routePop selectItemAtIndex:1]; [self pickRoute:self.routePop];
                CHECK([[NSString stringWithUTF8String:mona_routes()] containsString:[app stringByAppendingString:@"="]], "output: app heard on a chosen device");
                [self.routePop selectItemAtIndex:0]; [self pickRoute:self.routePop];
                CHECK(![[NSString stringWithUTF8String:mona_routes()] containsString:[app stringByAppendingString:@"="]], "output: back to usual");
            }
            mona_set_routes(beforeR.UTF8String);
            [self pick:@"voice"];
            CHECK(self.toMic.hidden, "no TO MIC on the mic page");
            [self.transfer demoFill];
            int h0 = self.transfer.historyCount;
            for (int i = 0; i < 4; i++) { [self.transfer feedIn:-120 out:-120 gr:0 live:NO]; usleep(20000); }
            CHECK(h0 > 0 && self.transfer.historyCount == h0, "compressor history keeps scrolling through silence");
            [self.side.layer displayIfNeeded];
            [self pick:@"setup"];
            CHECK(self.side.layer.needsDisplay && [self.side.selected isEqual:@"setup"], "sidebar highlight redraws on the click");
            CHECK(!self.setupView.hidden && self.eqPanel.hidden && self.toMic.hidden && self.preset.hidden, "input & output page shows only its panels");
            CHECK([self P] == chain_find(&_f, "voice", false) && !chain_find(&_f, "setup", false), "input & output page makes no chain entry");
            double g0 = mona_gain();
            [self set:@"cfg.gain" value:(float)g0 + 6]; [self flushUI];
            CHECK(fabs(mona_gain() - (g0 + 6)) < 0.5, "gain knob writes the bridge setting");
            NSUInteger u0 = self.undoStack.count;
            mona_set_gain(g0); mona_ui_poll();
            CHECK(self.undoStack.count == u0, "bridge settings stay out of the chain history");
            [self pick:@"voice"];
        }
    }
    // presets
    chain_entry *e = [self E];
    e->nplug = 3;
    for (int i = 0; i < 3; i++) { e->plug[i] = (chain_plug){0x100 + (uint32_t)i, 'aufx', 'dely', 'appl', 1}; }
    [@"<plist>x</plist>" writeToFile:PluginStatePath(0x101) atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [self P]->comp_thr = -33;
    [self writePreset:@"Test preset"];
    CHECK([[self userPresets] containsObject:@"Test preset"], "preset saved");
    [self P]->comp_thr = -10; e->nplug = 0;
    [self loadPreset:@"Test preset"];
    e = [self E];
    CHECK([self P]->comp_thr == -33 && e->nplug == 3, "preset loads settings and plugins");
    CHECK(e->plug[1].id != 0x101 && [[NSFileManager defaultManager] fileExistsAtPath:PluginStatePath(e->plug[1].id)], "plugin state copied with a new id");
    CHECK([self.preset.selectedItem.title hasSuffix:@"Test preset"], "menu shows the loaded preset");
    [self undo:nil];
    CHECK([self P]->comp_thr == -10 && [self E]->nplug == 0, "loading a preset can be undone");
    [self redo:nil];
    // plugin order
    e = [self E];
    uint32_t a = e->plug[0].id, b = e->plug[1].id, c = e->plug[2].id;
    PlugMove(e, 0, 2);
    CHECK(e->plug[0].id == b && e->plug[1].id == c && e->plug[2].id == a, "move first to last");
    PlugMove(e, 2, 0);
    CHECK(e->plug[0].id == a && e->plug[1].id == b && e->plug[2].id == c, "move last to first");
    // (deletePreset: moves files to the real Trash, so the test removes them directly)
    [[NSFileManager defaultManager] removeItemAtPath:[PresetDir() stringByAppendingPathComponent:@"Test preset.conf"] error:nil];
    [[NSFileManager defaultManager] removeItemAtPath:[PresetDir() stringByAppendingPathComponent:@"Test preset.plugins"] error:nil];
    [self fillPresets];
    CHECK(![[self userPresets] containsObject:@"Test preset"] && ![self.preset.menu itemWithTitle:@"★ Test preset"], "preset removed from the menu");
    printf("%s\n", fails ? "selftest FAILED" : "all selftest checks passed");
    return fails == 0;
    #undef CHECK
}
- (void)undo:(id)s { (void)s; if (!self.undoStack.count) { NSBeep(); return; } NSData *d = self.undoStack.lastObject; [self.undoStack removeLastObject]; [self restore:d pushTo:self.redoStack]; }
- (void)redo:(id)s { (void)s; if (!self.redoStack.count) { NSBeep(); return; } NSData *d = self.redoStack.lastObject; [self.redoStack removeLastObject]; [self restore:d pushTo:self.undoStack]; }
- (void)updateHistoryButtons {
    self.undoBtn.enabled = self.undoStack.count > 0; self.redoBtn.enabled = self.redoStack.count > 0;
    self.undoBtn.toolTip = [NSString stringWithFormat:@"Отменить (⌘Z) · шагов: %lu", (unsigned long)self.undoStack.count];
    self.redoBtn.toolTip = [NSString stringWithFormat:@"Повторить (⇧⌘Z) · шагов: %lu", (unsigned long)self.redoStack.count];
}
// One drag of a knob or an EQ point is one step; so is a burst of wheel turns on the same control.
- (void)noteEdit:(NSString *)key {
    if ([key isEqual:@"eq.solo"]) return;
    double now = CACurrentMediaTime();
    BOOL mouse = NSEvent.pressedMouseButtons != 0;
    BOOL same = (mouse && _gesture) || (!mouse && [key isEqual:_lastKey] && now - _lastSetT < 0.6);
    if (!same) [self record];
    _gesture = mouse; _lastKey = key; _lastSetT = now;
}

- (void)set:(NSString *)key value:(float)v {
    if (IsUIKey(key)) { [self setUI:key value:v]; return; }
    [self noteEdit:key];
    chain_set([self P], key.UTF8String, v);
    _dirty = YES;
    if (CACurrentMediaTime() - _lastFlush > 0.03) [self flush];
    [self sync];
}

// ---- building

// What each control does, in plain words (tooltip).
static NSString *KnobHelp(NSString *key) {
    NSDictionary *exact = @{
        @"out.db": @"Общая громкость после всей обработки — так тебя слышат в Discord, OBS и других программах",
        @"comp.ratio": @"Степень сжатия: при 4:1 на каждые 4 dB сверх порога на выход идёт 1 dB",
        @"comp.knee": @"Мягкость перехода у порога: 0 — резко, больше — плавно",
        @"comp.makeup": @"Вернуть громкость после сжатия",
        @"gate.hold": @"Сколько держать гейт открытым после того, как ты замолчал",
        @"deess.hz": @"С какой частоты искать шипящие («с», «ш»)",
        @"tube.model": @"Модель лампового компрессора; OFF — выключен",
        @"tube.drive": @"Насколько сильно гнать лампу: больше — теплее и плотнее",
        @"reverb.size": @"Размер помещения", @"reverb.damp": @"Глушение верхов в хвосте", @"reverb.pre": @"Пауза перед началом хвоста",
        @"delay.ms": @"Время между повторами", @"delay.fb": @"Сколько повторов (обратная связь)", @"delay.tone": @"Срез верхов у повторов: меньше — темнее",
        @"chorus.rate": @"Скорость качания", @"chorus.depth": @"Глубина качания", @"chorus.fb": @"Обратная связь: больше — ближе к фленжеру",
        @"pitch.st": @"Сдвиг высоты голоса в полутонах", @"lofi.bits": @"Разрядность: меньше — грязнее", @"lofi.hz": @"Частота дискретизации: меньше — глуше и «цифровее»",
    };
    if (exact[key]) return exact[key];
    NSString *f = [key componentsSeparatedByString:@"."].lastObject;
    NSDictionary *byField = @{
        @"thr": @"Порог: уровень, выше которого модуль начинает работать",
        @"att": @"Атака: как быстро срабатывает", @"rel": @"Восстановление: как быстро отпускает",
        @"hz": @"Частота", @"q": @"Ширина полосы (Q): больше — уже", @"db": @"Усиление полосы: вверх — громче, вниз — тише",
        @"range": @"Динамика: на сколько полоса меняется, когда её частоты громче порога (0 — статично)",
        @"mix": @"Смесь: сколько обработанного звука подмешать к исходному",
    };
    return byField[f];
}

- (MKKnob *)knob:(NSString *)k title:(NSString *)t unit:(Unit)u dia:(CGFloat)d in:(NSView *)v {
    MKKnob *kn = [[MKKnob alloc] initKey:k title:t unit:u dia:d labels:nil];
    __weak MonaSettings *w = self;
    kn.changed = ^(NSString *key, float val) { [w set:key value:val]; };
    [v addSubview:kn]; [self.knobs addObject:kn];
    kn.toolTip = KnobHelp(k);
    return kn;
}
- (MKLed *)led:(NSString *)k title:(NSString *)t in:(NSView *)v {
    MKLed *l = [[MKLed alloc] initKey:k title:t];
    __weak MonaSettings *w = self;
    l.changed = ^(NSString *key, BOOL on) { [w set:key value:on ? 1 : 0]; };
    [v addSubview:l]; [self.leds addObject:l];
    return l;
}
- (MKPanel *)panel:(NSString *)title sub:(NSString *)sub power:(NSString *)key {
    MKPanel *p = [MKPanel new]; p.title = title; p.subtitle = sub;
    if (key) { p.power = [self led:key title:nil in:p]; p.power.stateText = YES; [p.power setFrameOrigin:NSMakePoint(18, 10)]; }
    [self.root addSubview:p];
    return p;
}
- (id)screen:(MKScreen *)s in:(NSView *)v {
    __weak MonaSettings *w = self;
    s.params = ^chain_params *{ return [w P]; };
    s.changed = ^(NSString *key, float val) { [w set:key value:val]; };
    [v addSubview:s];
    return s;
}

- (void)build {
    self.knobs = [NSMutableArray array]; self.leds = [NSMutableArray array]; self.bandLeds = [NSMutableArray array];
    self.window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 1440, 900)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskFullSizeContentView
        backing:NSBackingStoreBuffered defer:NO];
    self.window.title = SS(@"Mona — звук", @"Mona — Sound");
    self.window.titlebarAppearsTransparent = YES; self.window.titleVisibility = NSWindowTitleHidden;
    self.window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    self.window.backgroundColor = kBg; self.window.releasedWhenClosed = NO; self.window.delegate = self;
    self.window.contentMinSize = NSMakeSize(1320, 820);
    // test modes never read or write the user's saved window frame
    BOOL testRun = getenv("MONA_SNAPSHOT") || getenv("MONA_SELFTEST") || getenv("MONA_LAYOUTCHECK") || getenv("MONA_BENCH");
    if (testRun || ![self.window setFrameUsingName:@"MonaSoundWindow"]) [self.window center];
    if (!testRun) self.window.frameAutosaveName = @"MonaSoundWindow";
    self.root = [[MKRoot alloc] initWithFrame:self.window.contentView.bounds];
    self.window.contentView = self.root;
    __weak MonaSettings *w = self;

    self.side = [MKSidebar new]; self.side.levels = [NSMutableDictionary dictionary];
    self.side.pick = ^(NSString *k) { [w pick:k]; };
    [self.root addSubview:self.side];

    // header
    self.heading = [NSTextField labelWithString:@""]; self.heading.font = F(22, NSFontWeightBold); self.heading.textColor = kText;
    self.sub = [NSTextField labelWithString:@""]; self.sub.font = F(12, NSFontWeightRegular); self.sub.textColor = kDim;
    [self.root addSubview:self.heading]; [self.root addSubview:self.sub];
    self.preset = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [self.preset addItemsWithTitles:@[SS(@"Пресет: Выкл.", @"Preset: Off"), SS(@"Пресет: Натурально", @"Preset: Natural"), SS(@"Пресет: Стрим", @"Preset: Stream"),
                                      SS(@"Пресет: Подкаст", @"Preset: Podcast"), SS(@"Пресет: Радио", @"Preset: Radio"), SS(@"Своя настройка", @"Custom")]];
    self.preset.autoenablesItems = NO;
    self.preset.target = self; self.preset.action = @selector(presetChanged:);
    [self fillPresets];
    [self.root addSubview:self.preset];
    self.reset = [NSButton buttonWithTitle:SS(@"Сбросить", @"Reset") target:self action:@selector(resetAll:)];
    [self.root addSubview:self.reset];
    self.reset.toolTip = SS(@"Сбросить все настройки этого источника (можно отменить ⌘Z). Одну ручку — двойной клик по ней", @"Reset everything for this source (⌘Z undoes it). One knob: double-click it");
    self.undoBtn = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"arrow.uturn.backward" accessibilityDescription:@"Undo"] target:self action:@selector(undo:)];
    self.redoBtn = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"arrow.uturn.forward" accessibilityDescription:@"Redo"] target:self action:@selector(redo:)];
    for (NSButton *b in @[self.undoBtn, self.redoBtn]) { b.bezelStyle = NSBezelStyleRounded; [self.root addSubview:b]; }
    [self updateHistoryButtons];
    __weak MonaSettings *ws = self;
    self.keyMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *e) {
        MonaSettings *me = ws;
        if (!me || e.window != me.window || !(e.modifierFlags & NSEventModifierFlagCommand)) return e;
        if ([me.window.firstResponder isKindOfClass:[NSTextView class]]) return e;   // typing a value: the field's own undo
        if ([e.charactersIgnoringModifiers.lowercaseString isEqual:@"z"]) {
            if (e.modifierFlags & NSEventModifierFlagShift) [me redo:nil]; else [me undo:nil];
            return nil;
        }
        return e;
    }];
    self.bypass = [self led:@"on" title:@"Processing" in:self.root]; self.bypass.stateText = YES;
    self.toMic = [[MKLed alloc] initKey:@"" title:@"To mic"]; self.toMic.stateText = YES;    // app page: send this app into the Mona mic
    self.toMic.toolTip = @"Отправлять звук этой программы в микрофон Mona (Mona Mono и Mona Stereo) — его услышат в Discord, OBS и т. п.";
    __weak MonaSettings *wm = self;
    self.toMic.changed = ^(NSString *k, BOOL on) { (void)k; [wm sendAppToMic:on]; };
    [self.root addSubview:self.toMic];
    // app page: its volume on the Mac's output (speakers / headphones), and mute
    self.volKnob = [self knob:@"vol" title:@"Volume" unit:U_PCT dia:28 in:self.root]; self.volKnob.alwaysValue = YES;
    self.volKnob.toolTip = @"Громкость этой программы в колонках или наушниках Мака: 100 % — как играет сама программа, до 200 % — громче. Не меняет звук, который идёт в микрофон";
    self.muteLed = [self led:@"mute" title:@"Mute" in:self.root]; self.muteLed.stateText = YES;
    self.muteLed.toolTip = @"Заглушить программу в колонках или наушниках Мака (в микрофон звук идёт как прежде)";
    self.inMeter = [MKMeter new]; self.outMeter = [MKMeter new];
    [self.root addSubview:self.inMeter]; [self.root addSubview:self.outMeter];
    self.inLabel = [NSTextField labelWithString:@""]; self.outLabel = [NSTextField labelWithString:@""];
    for (NSTextField *t in @[self.inLabel, self.outLabel]) { t.font = FM(9.5, NSFontWeightSemibold); t.textColor = kDim; [self.root addSubview:t]; }
    self.outKnob = [self knob:@"out.db" title:@"Output" unit:U_DB dia:28 in:self.root]; self.outKnob.alwaysValue = YES;

    // chain strip
    self.chain = [MKChain new];
    self.chain.params = ^chain_params *{ return [w P]; };
    self.chain.toggle = ^(NSString *k, float v) { [w set:k value:v]; };
    self.chain.select = ^(int tab) { [w showTab:tab]; };
    [self.root addSubview:self.chain];
    self.plugs = [MKPlugs new];
    self.editors = [NSMutableDictionary dictionary];
    self.plugs.entry = ^chain_entry *{ return [w E]; };
    self.plugs.willChange = ^{ [w record]; };
    self.plugs.changed = ^{ [w plugsChanged]; };
    self.plugs.open = ^(chain_plug pl) { [w openPlug:pl]; };
    self.plugs.removed = ^(uint32_t pid) {
        MKPlugEditor *ed = w.editors[@(pid)]; [ed.window close];   // its state file stays: undo brings it back as it was
    };
    [self.root addSubview:self.plugs];

    // EQ
    self.eqPanel = [self panel:@"Equalizer" sub:nil power:nil];
    self.eq = [self screen:[MKEQ new] in:self.eqPanel];
    self.eq.dyn = _eqDyn; self.eq.hold = _hold;
    self.eq.selChanged = ^(int i) { [w selectBand:i]; };
    self.segs = [NSMutableArray array]; self.rtaSegs = [NSMutableArray array];
    // analyser options (window settings, not part of the sound)
    self.rtaLabel = [NSTextField labelWithString:@"ANALYSER"];
    self.rtaLabel.font = F(9, NSFontWeightBold); self.rtaLabel.textColor = kDim; [self.eqPanel addSubview:self.rtaLabel];
    NSArray *rta = @[@[@"eqRTA", @[@"post", @"pre", @"off"]],
                     @[@"eqResp", @[@"peak", @"avg"]],
                     @[@"eqSpeed", @[@"fast", @"slow"]],
                     @[@"eqHold", @[@"no hold", @"hold"]]];
    for (NSArray *o in rta) {
        NSMutableArray *vals = [NSMutableArray array]; for (NSUInteger i = 0; i < [o[1] count]; i++) [vals addObject:@(i)];
        NSMutableArray *ups = [NSMutableArray array]; for (NSString *t in o[1]) [ups addObject:Silk(t)];
        MKSeg *sg = [[MKSeg alloc] initKey:o[0] titles:ups values:vals];
        sg.value = (float)[[NSUserDefaults standardUserDefaults] integerForKey:o[0]];
        sg.changed = ^(NSString *k, float v) { [[NSUserDefaults standardUserDefaults] setInteger:(NSInteger)v forKey:k]; [w applyRTA]; };
        [self.eqPanel addSubview:sg]; [self.rtaSegs addObject:sg];
    }
    // band tabs and the strip of the selected band
    self.bandTabs = [MKBandTabs new];
    self.bandTabs.params = ^chain_params *{ return [w P]; };
    self.bandTabs.pick = ^(int i) { [w selectBand:i]; };
    self.bandTabs.toggle = ^(int i) { [w set:BandKey(i, @"on") value:BandOn([w P], i) > 0.5f ? 0 : 1]; };
    [self.eqPanel addSubview:self.bandTabs];
    self.bandPower = [self led:@"eq2.on" title:@"Band 2" in:self.eqPanel]; self.bandPower.stateText = YES;
    self.bandType = [[MKSeg alloc] initKey:@"eq2.type" titles:@[@"", @"", @""] values:@[@(EQ_LOWSHELF), @(EQ_BELL), @(EQ_HIGHSHELF)]];
    self.bandType.icons = @[@1, @2, @3]; [self.bandType setFrameSize:NSMakeSize(102, 22)];
    self.slopeSeg = [[MKSeg alloc] initKey:@"hpf.slope" titles:@[@"12", @"24", @"48"] values:@[@12, @24, @48]]; [self.slopeSeg setFrameSize:NSMakeSize(102, 22)];
    for (MKSeg *sg in @[self.bandType, self.slopeSeg]) {
        sg.changed = ^(NSString *k, float v) { [w set:k value:v]; };
        [self.eqPanel addSubview:sg]; [self.segs addObject:sg];
    }
    self.bandType.toolTip = SS(@"Тип полосы: полка снизу · колокол · полка сверху", @"Band type: low shelf · bell · high shelf");
    self.slopeSeg.toolTip = SS(@"Крутизна среза, дБ на октаву", @"Slope, dB per octave");
    self.solo = [MKHold new]; self.solo.title = @"SOLO"; [self.solo setFrameSize:NSMakeSize(102, 22)];
    self.solo.toolTip = SS(@"Пока держишь — слышно только эту полосу", @"Hold to hear only this band");
    self.solo.began = ^{ [w soloOn:YES]; }; self.solo.ended = ^{ [w soloOn:NO]; };
    [self.eqPanel addSubview:self.solo];
    self.bandKnobs = @[[self knob:@"eq2.hz" title:@"Freq" unit:U_HZ dia:32 in:self.eqPanel],
                       [self knob:@"eq2.q" title:@"Q" unit:U_Q dia:32 in:self.eqPanel],
                       [self knob:@"eq2.db" title:@"Gain" unit:U_DB dia:32 in:self.eqPanel],
                       [self knob:@"eq2.range" title:@"Range" unit:U_DB dia:32 in:self.eqPanel],
                       [self knob:@"eq2.thr" title:@"Threshold" unit:U_DB dia:32 in:self.eqPanel],
                       [self knob:@"eq2.att" title:@"Attack" unit:U_MS dia:32 in:self.eqPanel],
                       [self knob:@"eq2.rel" title:@"Release" unit:U_MS dia:32 in:self.eqPanel]];
    for (MKKnob *k in self.bandKnobs) k.alwaysValue = YES;
    self.bandKnobs[3].toolTip = SS(@"Динамика: на сколько полоса меняется, когда её частоты громче порога (0 — статично)", @"Dynamics: how far the band moves when its frequencies are above the threshold (0 = static)");

    // compressor
    self.compPanel = [self panel:@"Compressor" sub:nil power:@"comp.on"];
    self.transfer = [self screen:[MKTransfer new] in:self.compPanel];
    self.compGR = [MKMeter new]; self.compGR.vertical = YES; self.compGR.gr = YES; self.compGR.hi = 20;
    [self.compPanel addSubview:self.compGR];
    self.compKnobs = @[[self knob:@"comp.thr" title:@"Threshold" unit:U_DB dia:38 in:self.compPanel],
                       [self knob:@"comp.ratio" title:@"Ratio" unit:U_RATIO dia:38 in:self.compPanel],
                       [self knob:@"comp.att" title:@"Attack" unit:U_MS dia:38 in:self.compPanel],
                       [self knob:@"comp.rel" title:@"Release" unit:U_MS dia:38 in:self.compPanel],
                       [self knob:@"comp.knee" title:@"Knee" unit:U_DB dia:38 in:self.compPanel],
                       [self knob:@"comp.makeup" title:@"Makeup" unit:U_DB dia:38 in:self.compPanel]];

    // gate + de-esser
    self.dynPanel = [self panel:@"Gate" sub:nil power:@"gate.on"];
    self.gateOpen = [[MKLed alloc] initKey:@"" title:@"Open"]; self.gateOpen.indicator = YES; self.gateOpen.color = 0xa6e07a;
    [self.dynPanel addSubview:self.gateOpen];
    self.gateOpen.toolTip = @"Индикатор, не кнопка: горит, когда гейт открыт — ты говоришь громче порога и звук проходит. Погас — тишина, фоновый шум отрезан";
    self.gateKnobs = @[[self knob:@"gate.thr" title:@"Threshold" unit:U_DB dia:38 in:self.dynPanel],
                       [self knob:@"gate.hold" title:@"Hold" unit:U_MS dia:38 in:self.dynPanel],
                       [self knob:@"gate.rel" title:@"Release" unit:U_MS dia:38 in:self.dynPanel]];
    self.dsPower = [self led:@"deess.on" title:@"De-esser" in:self.dynPanel]; self.dsPower.stateText = YES;
    self.dsKnobs = @[[self knob:@"deess.hz" title:@"Frequency" unit:U_HZ dia:38 in:self.dynPanel],
                     [self knob:@"deess.thr" title:@"Threshold" unit:U_DB dia:38 in:self.dynPanel]];
    self.dsGR = [MKMeter new]; self.dsGR.gr = YES; self.dsGR.hi = 12; [self.dynPanel addSubview:self.dsGR];
    self.dsGR.toolTip = @"Индикатор де-эссера: насколько сейчас приглушаются шипящие («с», «ш»)";

    // tube
    self.tubePanel = [self panel:@"Tube compressor" sub:nil power:nil];
    self.vu = [MKVU new]; self.vu.caption = @"GAIN REDUCTION"; [self.tubePanel addSubview:self.vu];
    self.vuGR = [[MKLed alloc] initKey:@"" title:@"GR"]; self.vuOut = [[MKLed alloc] initKey:@"" title:@"Output"];
    self.vuGR.on = YES;
    self.vuGR.changed = ^(NSString *k, BOOL on) { (void)k; (void)on; [w vuMode:0]; };
    self.vuOut.changed = ^(NSString *k, BOOL on) { (void)k; (void)on; [w vuMode:1]; };
    [self.tubePanel addSubview:self.vuGR]; [self.tubePanel addSubview:self.vuOut];
    self.model = [[MKKnob alloc] initKey:@"tube.model" title:@"Model" unit:U_BITS dia:46
                                  labels:@[@"OFF", @"OPTO", @"OPTO LIM", @"MU WARM", @"MU AIR", @"DRIVE"]];
    self.model.changed = ^(NSString *k, float v) { [w set:k value:v]; };
    [self.tubePanel addSubview:self.model]; [self.knobs addObject:self.model];
    self.model.toolTip = KnobHelp(@"tube.model");
    self.tubeKnobs = @[[self knob:@"tube.drive" title:@"Drive" unit:U_DB dia:42 in:self.tubePanel],
                       [self knob:@"tube.mix" title:@"Mix" unit:U_PCT dia:42 in:self.tubePanel]];

    // time effects, tabbed
    self.fxPanel = [self panel:@"Effects" sub:nil power:nil];
    self.fxPages = [NSMutableArray array]; self.fxTabs = [NSMutableArray array]; self.fxViz = [NSMutableArray array]; self.fxKnobs = [NSMutableArray array];
    NSArray *tabs = @[@[@"chorus.on", @"Chorus"], @[@"delay.on", @"Delay"], @[@"reverb.on", @"Reverb"],
                      @[@"pitch.on", @"Pitch"], @[@"lofi.on", @"Lo-fi"]];
    NSArray *pages = @[
        @[@[@"chorus.rate", @"Rate", @(U_HZ)], @[@"chorus.depth", @"Depth", @(U_MS)], @[@"chorus.fb", @"Feedback", @(U_PCT)], @[@"chorus.mix", @"Mix", @(U_PCT)]],
        @[@[@"delay.ms", @"Time", @(U_MS)], @[@"delay.fb", @"Feedback", @(U_PCT)], @[@"delay.tone", @"Tone", @(U_HZ)], @[@"delay.mix", @"Mix", @(U_PCT)]],
        @[@[@"reverb.size", @"Size", @(U_PCT)], @[@"reverb.damp", @"Damping", @(U_PCT)], @[@"reverb.pre", @"Pre-delay", @(U_MS)], @[@"reverb.mix", @"Mix", @(U_PCT)]],
        @[@[@"pitch.st", @"Shift", @(U_ST)]],
        @[@[@"lofi.bits", @"Bits", @(U_BITS)], @[@"lofi.hz", @"Rate", @(U_HZ)]],
    ];
    for (NSUInteger i = 0; i < tabs.count; i++) {
        MKLed *t = [self led:tabs[i][0] title:tabs[i][1] in:self.fxPanel];
        t.momentary = YES;                       // the tab only opens the page; its lamp shows "on"
        [self.fxTabs addObject:t];
        __block int idx = (int)i;
        t.changed = ^(NSString *key, BOOL on) { (void)key; (void)on; [w showTab:idx]; };
        MKFlip *page = [MKFlip new];
        [self.fxPanel addSubview:page]; [self.fxPages addObject:page];
        MKFxViz *v = [self screen:[MKFxViz new] in:page]; v.kind = (int)i; [self.fxViz addObject:v];
        NSMutableArray *ks = [NSMutableArray array];
        for (NSArray *k in pages[i]) [ks addObject:[self knob:k[0] title:k[1] unit:(Unit)[k[2] intValue] dia:(i == 3 ? 54 : 42) in:page]];
        [self.fxKnobs addObject:ks];
    }

    self.fxPower = [self led:@"reverb.on" title:nil in:self.fxPanel]; self.fxPower.stateText = YES;
    self.chain.toolTip = SS(@"Щелчок по ступени — вкл./выкл.", @"Click a stage to switch it on or off");
    self.plugs.toolTip = SS(@"Лампа — вкл./выкл. · имя — окно плагина · × — убрать", @"Lamp = on/off · name = plugin window · × = remove");

    // spectrum analyser
    _fft = vDSP_create_fftsetup(12, kFFTRadix2);
    vDSP_hann_window(_win, 4096, vDSP_HANN_NORM);
    for (int i = 0; i < 256; i++) _spec[i] = _hold[i] = -120;
    self.eq.spec = _spec; self.eq.specN = 256;
    self.root.onLayout = ^{ [w layout]; };
    [self showTab:2];
    [self buildSetup];
    __weak MonaSettings *wdev = self;
    gDevicesChanged = ^{ [wdev fillSetup]; };
    __weak MonaSettings *wd = self;
    self.eqDef = [self defaultButtonIn:self.eqPanel what:@"эквалайзер (все полосы и срезы)" prefixes:^NSArray *{ return @[@"eq", @"hpf.", @"lpf."]; }];
    self.compDef = [self defaultButtonIn:self.compPanel what:@"компрессор" prefixes:^NSArray *{ return @[@"comp."]; }];
    self.gateDef = [self defaultButtonIn:self.dynPanel what:@"гейт" prefixes:^NSArray *{ return @[@"gate."]; }];
    self.dsDef = [self defaultButtonIn:self.dynPanel what:@"де-эссер" prefixes:^NSArray *{ return @[@"deess."]; }];
    self.tubeDef = [self defaultButtonIn:self.tubePanel what:@"ламповый компрессор" prefixes:^NSArray *{ return @[@"tube."]; }];
    self.fxDef = [self defaultButtonIn:self.fxPanel what:@"открытый эффект" prefixes:^NSArray *{
        NSArray *names = @[@"chorus.", @"delay.", @"reverb.", @"pitch.", @"lofi."];
        int t = wd.fxTab; return @[names[t >= 0 && t < (int)names.count ? t : 0]];
    }];
    [self selectBand:1];
    [self applyRTA];
}
- (void)applyRTA {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    self.eq.showHold = [d integerForKey:@"eqHold"] == 1;
    self.eq.showSpec = [self.target isEqual:@"voice"] && [d integerForKey:@"eqRTA"] != 2;
    for (int i = 0; i < 256; i++) _hold[i] = -120;
    [self.eq setNeedsDisplay:YES];
}
// The strip below the display follows the selected band (0..5), high-pass (6) or low-pass (7).
- (void)selectBand:(int)i {
    self.eq.sel = i; self.bandTabs.sel = i;
    BOOL cut = i >= 6;
    self.bandPower.key = BandKey(i, @"on");
    [self.bandPower setTitleText:cut ? (i == 6 ? @"HPF" : @"LPF") : [NSString stringWithFormat:@"Band %d", i + 1]];
    self.bandPower.color = Hex([BandColor(i) blendedColorWithFraction:0.35 ofColor:NSColor.whiteColor]);
    self.bandType.key = BandKey(i, @"type"); self.slopeSeg.key = BandKey(i, @"slope");
    self.bandType.hidden = cut; self.solo.hidden = cut; self.slopeSeg.hidden = !cut;
    NSArray *f = @[@"hz", @"q", @"db", @"range", @"thr", @"att", @"rel"];
    for (NSUInteger k = 0; k < self.bandKnobs.count; k++) {
        self.bandKnobs[k].key = BandKey(i, f[k]);
        self.bandKnobs[k].toolTip = KnobHelp(BandKey(i, f[k]));
        self.bandKnobs[k].hidden = cut && k > 0;
        self.bandKnobs[k].value = NAN;
    }
    [self layout];
    if (self.target) [self sync];
}
- (void)soloOn:(BOOL)on {
    int i = self.eq.sel;
    [self set:@"eq.solo" value:on && i < 6 ? i + 1 : 0];
    [self flush];
}

// DEFAULT on a module: every key of that module back to its factory value, as one undoable step.
- (void)defaults:(NSArray<NSString *> *)prefixes {
    [self record];
    chain_params *p = [self P];
    for (size_t i = 0; i < CHAIN_NKEYS; i++)
        for (NSString *px in prefixes)
            if (!strncmp(kChainKeys[i].key, px.UTF8String, px.length)) { *chain_field(p, &kChainKeys[i]) = kChainKeys[i].def; break; }
    p->eq_solo = 0;
    _dirty = YES; [self flush]; [self sync];
}
- (MKPush *)defaultButtonIn:(NSView *)v what:(NSString *)what prefixes:(NSArray *(^)(void))px {
    MKPush *b = [[MKPush alloc] initWithLabel:@"DEFAULT"];
    __weak MonaSettings *w = self;
    b.pressed = ^{ [w defaults:px()]; };
    b.toolTip = [NSString stringWithFormat:@"Вернуть %@ к заводским настройкам (⌘Z — отменить)", what];
    [v addSubview:b];
    return b;
}
// ---- window settings that live in config.json (bridge) and the app spec
- (float)getKey:(NSString *)k {
    NSNumber *pend = self.pendingCfg[k]; if (pend) return pend.floatValue;
    if ([k isEqual:@"cfg.gain"]) return (float)mona_gain();
    if ([k isEqual:@"cfg.limiter"]) return mona_limiter();
    if ([k isEqual:@"cfg.stereo"]) return mona_stereo_voice();
    if ([k isEqual:@"cfg.loop"]) return self.loopChannel && mona_mix_channel() == self.loopChannel;
    if ([k isEqual:@"cfg.rec"]) return mona_recording();
    NSArray *e = self.target ? AppSpecMap()[self.target] : nil;
    if ([k isEqual:@"app.mic"]) return e ? [e[1] floatValue] : -6;
    if ([k isEqual:@"app.dest"]) { NSString *d = e[0]; return [d isEqual:@"m"] ? 0 : [d isEqual:@"s"] ? 1 : 2; }
    return 0;
}
// Bridge settings are written when the mouse is up: a gain change restarts the bridge, so not on every step of a drag.
- (void)setUI:(NSString *)k value:(float)v {
    if (!self.pendingCfg) self.pendingCfg = [NSMutableDictionary dictionary];
    self.pendingCfg[k] = @(v);
    if (NSEvent.pressedMouseButtons == 0) [self flushUI];
    [self sync];
}
- (void)flushUI {
    if (!self.pendingCfg.count) return;
    NSDictionary *d = [self.pendingCfg copy]; [self.pendingCfg removeAllObjects];
    [d enumerateKeysAndObjectsUsingBlock:^(NSString *k, NSNumber *n, BOOL *stop) {
        (void)stop; float v = n.floatValue;
        if ([k isEqual:@"cfg.gain"]) mona_set_gain(round(v));
        else if ([k isEqual:@"cfg.limiter"]) mona_set_limiter(v > 0.5f);
        else if ([k isEqual:@"cfg.stereo"]) mona_set_stereo_voice(v > 0.5f);
        else if ([k isEqual:@"cfg.loop"]) mona_set_mix(v > 0.5f ? self.loopChannel : 0);
        else if ([k isEqual:@"cfg.rec"]) mona_set_recording(v > 0.5f);
        else if ([k hasPrefix:@"app."] && self.target && ![self.target isEqual:@"voice"] && ![self.target isEqual:@"setup"]) {
            NSMutableDictionary *m = AppSpecMap();
            NSArray *e = m[self.target] ?: @[@"ms", @(-6)];
            if ([k isEqual:@"app.mic"]) e = @[e[0], @(round(v))];
            else { int i = (int)lroundf(v); e = @[i == 0 ? @"m" : i == 1 ? @"s" : @"ms", e[1]]; }   // choosing where also turns TO MIC on
            m[self.target] = e; SaveAppSpecMap(m);
        }
    }];
    mona_ui_poll();
    [self fillTargets]; [self sync];
}
- (NSTextField *)caption:(NSString *)t in:(NSView *)v {
    NSTextField *l = [NSTextField labelWithString:Silk(t)];
    l.font = F(9.5, NSFontWeightSemibold); l.textColor = kSilk;
    NSMutableAttributedString *a = [[NSMutableAttributedString alloc] initWithString:l.stringValue attributes:@{NSFontAttributeName: l.font, NSForegroundColorAttributeName: kSilk, NSKernAttributeName: @0.9}];
    l.attributedStringValue = a; [l sizeToFit];
    [v addSubview:l]; return l;
}
- (NSTextField *)note:(NSString *)t in:(NSView *)v {
    NSTextField *l = [NSTextField wrappingLabelWithString:t];
    l.font = F(10.5, NSFontWeightRegular); l.textColor = kDim; l.selectable = NO;
    [v addSubview:l]; return l;
}
- (NSPopUpButton *)popupIn:(NSView *)v action:(SEL)a {
    NSPopUpButton *b = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    b.target = self; b.action = a; b.autoenablesItems = NO;
    [v addSubview:b]; return b;
}
- (void)buildSetup {
    self.setupView = [MKFlip new];
    [self.root addSubview:self.setupView];
    __weak MonaSettings *w = self;
    MKPanel *(^panel)(NSString *) = ^MKPanel *(NSString *t) { MKPanel *p = [w panel:t sub:nil power:nil]; [p removeFromSuperview]; [w.setupView addSubview:p]; return p; };
    self.inPanel = panel(@"Input");
    [self caption:@"Interface" in:self.inPanel].tag = 1;
    self.inPop = [self popupIn:self.inPanel action:@selector(pickInput:)];
    [self caption:@"Voice channel" in:self.inPanel].tag = 2;
    self.chPop = [self popupIn:self.inPanel action:@selector(pickChannel:)];
    [self caption:@"Mix in" in:self.inPanel].tag = 4;
    self.mixPop = [self popupIn:self.inPanel action:@selector(pickMixChannel:)];
    self.mixPop.toolTip = @"Второй канал той же карты, подмешанный к голосу: например, гитара или петля (весь звук Мака)";
    self.gainKnob = [self knob:@"cfg.gain" title:@"Gain" unit:U_DB dia:44 in:self.inPanel]; self.gainKnob.alwaysValue = YES;
    self.gainKnob.toolTip = @"Усиление микрофона до всей обработки (на карте или Маке может быть своё). Меняется, когда отпускаешь ручку";
    self.limLed = [self led:@"cfg.limiter" title:@"Limiter" in:self.inPanel]; self.limLed.stateText = YES;
    self.limLed.toolTip = @"Защита от перегруза: громкие пики не хрипят";
    self.stereoLed = [self led:@"cfg.stereo" title:@"Voice to Mona Stereo" in:self.inPanel]; self.stereoLed.stateText = YES;
    self.stereoLed.toolTip = @"Голос идёт и в Mona Stereo (для OBS и записи), не только в Mona Mono";
    [self caption:@"Input level" in:self.inPanel].tag = 3;
    self.bigIn = [MKMeter new]; [self.inPanel addSubview:self.bigIn];
    self.inNote = [self note:@"Выбери карту и канал, в который подключён микрофон. Уровень должен доходить до жёлтого, когда говоришь" in:self.inPanel];

    self.monPanel = panel(@"Monitor");
    [self caption:@"Hear yourself on" in:self.monPanel].tag = 1;
    self.monPop = [self popupIn:self.monPanel action:@selector(pickMonitor:)];
    self.monNote = [self note:@"Слышать свой голос со всей обработкой в наушниках — чтобы настраивать на слух. Лучше в наушники, а не в колонки: иначе будет эхо" in:self.monPanel];

    self.recPanel = panel(@"Recorder");
    self.recLed = [self led:@"cfg.rec" title:@"Rec" in:self.recPanel]; self.recLed.stateText = YES; self.recLed.color = 0xe0735a;
    self.recTime = [NSTextField labelWithString:@"0:00"]; self.recTime.font = FM(20, NSFontWeightSemibold); self.recTime.textColor = kText;
    [self.recPanel addSubview:self.recTime];
    self.filesBtn = [[MKPush alloc] initWithLabel:@"SHOW FILES"]; [self.recPanel addSubview:self.filesBtn];
    self.filesBtn.pressed = ^{ char d[1024]; mona_record_dir(d, sizeof d); [[NSFileManager defaultManager] createDirectoryAtPath:[NSString stringWithUTF8String:d] withIntermediateDirectories:YES attributes:nil error:nil];
                               [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:[NSString stringWithUTF8String:d]]]; };
    self.recNote = [self note:@"Пишет Mona Stereo (голос и программы, как их слышат в OBS) в папку «Музыка → Mona»" in:self.recPanel];

    self.appsPanel = panel(@"Apps");
    self.loopLed = [self led:@"cfg.loop" title:@"All Mac sound to voice" in:self.appsPanel]; self.loopLed.stateText = YES;
    self.loopLed.toolTip = @"Весь звук Мака через петлю (loopback) звуковой карты подмешивается в голос";
    self.appsNote = [self note:@"" in:self.appsPanel];
    self.resetAppsBtn = [[MKPush alloc] initWithLabel:@"RESET ALL APPS"]; [self.appsPanel addSubview:self.resetAppsBtn];
    self.resetAppsBtn.toolTip = @"Убрать все программы из микрофона и все выводы программ на другие устройства";
    self.resetAppsBtn.pressed = ^{ mona_set_apps(""); mona_set_routes(""); if (w.loopChannel && mona_mix_channel() == w.loopChannel) mona_set_mix(0); mona_ui_poll(); [w fillTargets]; [w fillSetup]; [w sync]; };

    self.toolsPanel = panel(@"Tools");
    self.scopeBtn = [[MKPush alloc] initWithLabel:@"OSCILLOSCOPE"]; [self.toolsPanel addSubview:self.scopeBtn];
    self.scopeBtn.pressed = ^{ mona_show_scope(); };
    self.scopeBtn.toolTip = @"Окно-осциллограф: голос и звук в виде фигуры на экране";
    NSString *home = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"MonaHomepage"];
    if (home.length) {
        self.webBtn = [[MKPush alloc] initWithLabel:@"WEBSITE & HELP"]; [self.toolsPanel addSubview:self.webBtn];
        self.webBtn.pressed = ^{ [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:home]]; };
    }

    // app page: where it goes in the mic, how loud, and where it is heard
    self.destSeg = [[MKSeg alloc] initKey:@"app.dest" titles:@[@"MONO", @"STEREO", @"BOTH"] values:@[@0, @1, @2]];
    [self.destSeg setFrameSize:NSMakeSize(150, 22)];
    self.destSeg.changed = ^(NSString *k, float v) { [w set:k value:v]; };
    self.destSeg.toolTip = @"Куда идёт звук программы в микрофоне: Mona Mono (Discord, звонки), Mona Stereo (OBS, запись) или в оба";
    [self.root addSubview:self.destSeg]; [self.segs addObject:self.destSeg];
    self.micKnob = [self knob:@"app.mic" title:@"Mic level" unit:U_DB dia:28 in:self.root]; self.micKnob.alwaysValue = YES;
    self.micKnob.toolTip = @"Громкость этой программы в микрофоне (относительно твоего голоса)";
    self.routeLabel = [self caption:@"Heard on" in:self.root];
    self.routePop = [self popupIn:self.root action:@selector(pickRoute:)];
    self.routePop.toolTip = @"Где слышно программу на Маке: как обычно, или только на выбранном устройстве (например, в наушниках)";
}
// Audio devices for the Input & output page, cached: asking Core Audio goes to coreaudiod and took most of
// a page switch. The cache is dropped when macOS reports a change in the device list.
static mona_input gIns[32], gOuts[32];
static int gNIns = -1, gNOuts = 0;
static NSMutableDictionary<NSString *, NSString *> *gChanNames;
static void (^gDevicesChanged)(void);
static void DevicesLoad(void) {
    if (gNIns >= 0) return;
    static BOOL listening;
    if (!listening) {
        listening = YES;
        AudioObjectPropertyAddress a = {kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
        AudioObjectAddPropertyListenerBlock(kAudioObjectSystemObject, &a, dispatch_get_main_queue(), ^(UInt32 n, const AudioObjectPropertyAddress *ad) {
            (void)n; (void)ad; gNIns = -1; if (gDevicesChanged) gDevicesChanged();
        });
    }
    gNIns = mona_list_inputs(gIns, 32); gNOuts = mona_list_outputs(gOuts, 32);
    gChanNames = [NSMutableDictionary dictionary];
}
static NSString *ChanName(NSString *uid, int c) {
    NSString *k = [NSString stringWithFormat:@"%@#%d", uid, c];
    NSString *v = gChanNames[k];
    if (!v) { char nm[128] = ""; mona_input_channel_name(uid.UTF8String, c, nm, sizeof nm); v = gChanNames[k] = [NSString stringWithUTF8String:nm]; }
    return v;
}
- (void)fillSetup {
    mona_ui_poll();
    NSString *cur = [NSString stringWithUTF8String:mona_source_uid()];
    DevicesLoad();
    mona_input *ins = gIns; int n = gNIns, chans = 0;
    [self.inPop removeAllItems];
    for (int i = 0; i < n; i++) {
        NSString *uid = [NSString stringWithUTF8String:ins[i].uid];
        NSMenuItem *it = [self.inPop.menu addItemWithTitle:[NSString stringWithUTF8String:ins[i].name] action:nil keyEquivalent:@""];
        it.representedObject = uid; it.enabled = ins[i].float32;
        if ([uid isEqual:cur]) { [self.inPop selectItem:it]; chans = ins[i].channels; }
    }
    if (!n) [self.inPop addItemWithTitle:SS(@"Нет устройств ввода", @"No input devices")];
    [self.chPop removeAllItems];
    self.loopChannel = 0;
    for (int c = 1; c <= MAX(1, chans) && c <= 64; c++) {
        const char *nm = chans > 1 ? ChanName(cur, c).UTF8String : "";
        if (!self.loopChannel && strcasestr(nm, "loop")) self.loopChannel = c;
        NSMenuItem *it = [self.chPop.menu addItemWithTitle:nm[0] ? [NSString stringWithFormat:@"%d — %s", c, nm] : [NSString stringWithFormat:@"%d", c] action:nil keyEquivalent:@""];
        it.tag = c; if (c == mona_channel()) [self.chPop selectItem:it];
    }
    self.chPop.enabled = chans > 1;
    [self.mixPop removeAllItems];
    [self.mixPop addItemWithTitle:SS(@"Выкл.", @"Off")]; self.mixPop.lastItem.tag = 0;
    for (int c = 1; c <= chans && c <= 64; c++) {
        if (c == mona_channel()) continue;
        const char *nm = ChanName(cur, c).UTF8String;
        NSMenuItem *it = [self.mixPop.menu addItemWithTitle:nm[0] ? [NSString stringWithFormat:@"%d — %s", c, nm] : [NSString stringWithFormat:@"%d", c] action:nil keyEquivalent:@""];
        it.tag = c;
    }
    [self.mixPop selectItemWithTag:mona_mix_channel()];
    if (self.mixPop.indexOfSelectedItem < 0) [self.mixPop selectItemAtIndex:0];
    self.mixPop.enabled = chans > 1;
    mona_input *outs = gOuts; int no = gNOuts;
    NSString *mon = [NSString stringWithUTF8String:mona_monitor()];
    [self.monPop removeAllItems];
    [self.monPop addItemWithTitle:SS(@"Выкл.", @"Off")]; self.monPop.lastItem.representedObject = @"";
    for (int i = 0; i < no; i++) {
        NSString *uid = [NSString stringWithUTF8String:outs[i].uid];
        NSMenuItem *it = [self.monPop.menu addItemWithTitle:[NSString stringWithUTF8String:outs[i].name] action:nil keyEquivalent:@""];
        it.representedObject = uid; if ([uid isEqual:mon]) [self.monPop selectItem:it];
    }
    if (!mon.length) [self.monPop selectItemAtIndex:0];
    // app route
    NSMutableDictionary *routes = [NSMutableDictionary dictionary];
    for (NSString *r in [[NSString stringWithUTF8String:mona_routes() ?: ""] componentsSeparatedByString:@";"]) {
        NSRange eq = [r rangeOfString:@"="]; if (eq.location != NSNotFound) routes[[r substringToIndex:eq.location]] = [r substringFromIndex:eq.location + 1];
    }
    NSString *to = self.target ? routes[self.target] : nil;
    [self.routePop removeAllItems];
    [self.routePop addItemWithTitle:SS(@"Как обычно (выход Мака)", @"As usual (Mac output)")]; self.routePop.lastItem.representedObject = @"";
    for (int i = 0; i < no; i++) {
        NSString *uid = [NSString stringWithUTF8String:outs[i].uid];
        NSMenuItem *it = [self.routePop.menu addItemWithTitle:[NSString stringWithUTF8String:outs[i].name] action:nil keyEquivalent:@""];
        it.representedObject = uid; if ([uid isEqual:to]) [self.routePop selectItem:it];
    }
    if (!to.length) [self.routePop selectItemAtIndex:0];
    self.loopLed.hidden = !self.loopChannel;
    self.appsNote.stringValue = self.loopChannel
        ? SS(@"Программы по отдельности — в их страницах слева (TO MIC, громкость, где слышно)", @"Single apps: on their pages on the left")
        : SS(@"Программы по отдельности — в их страницах слева: TO MIC, громкость, где слышно", @"Single apps: on their pages on the left");
}
- (void)pickInput:(NSPopUpButton *)b { NSString *u = b.selectedItem.representedObject; if (u.length) mona_set_source(u.UTF8String); [self fillSetup]; }
- (void)pickChannel:(NSPopUpButton *)b { mona_set_channel((int)b.selectedItem.tag); [self fillSetup]; }
- (void)pickMixChannel:(NSPopUpButton *)b { mona_set_mix((int)b.selectedItem.tag); [self fillSetup]; [self sync]; }
- (void)pickMonitor:(NSPopUpButton *)b { mona_set_monitor([b.selectedItem.representedObject ?: @"" UTF8String]); [self fillSetup]; }
- (void)pickRoute:(NSPopUpButton *)b {
    if (!self.target || [self.target isEqual:@"voice"] || [self.target isEqual:@"setup"]) return;
    NSMutableArray *keep = [NSMutableArray array];
    for (NSString *r in [[NSString stringWithUTF8String:mona_routes() ?: ""] componentsSeparatedByString:@";"])
        if (r.length && ![r hasPrefix:[self.target stringByAppendingString:@"="]]) [keep addObject:r];
    NSString *uid = b.selectedItem.representedObject;
    if (uid.length) [keep addObject:[NSString stringWithFormat:@"%@=%@", self.target, uid]];
    mona_set_routes([keep componentsJoinedByString:@";"].UTF8String);
    [self fillSetup];
}
- (void)layoutSetup:(NSRect)area {
    self.setupView.frame = area;
    CGFloat W = area.size.width, H = area.size.height, gap = 14;
    CGFloat r1 = MIN(232, floor((H - gap) * 0.56)), r2 = MIN(168, H - gap - r1), inW = floor(W * 0.6), thirdW = floor((W - 2 * gap) / 3);
    self.inPanel.frame = NSMakeRect(0, 0, inW, r1);
    self.monPanel.frame = NSMakeRect(inW + gap, 0, W - inW - gap, r1);
    self.recPanel.frame = NSMakeRect(0, r1 + gap, thirdW, r2);
    self.appsPanel.frame = NSMakeRect(thirdW + gap, r1 + gap, thirdW, r2);
    self.toolsPanel.frame = NSMakeRect(2 * (thirdW + gap), r1 + gap, W - 2 * (thirdW + gap), r2);
    // input
    NSView *c1 = [self.inPanel viewWithTag:1], *c2 = [self.inPanel viewWithTag:2], *c3 = [self.inPanel viewWithTag:3], *c4 = [self.inPanel viewWithTag:4];
    CGFloat popW = MIN(260, floor((inW - 44 - 32 - self.gainKnob.frame.size.width - 20) / 3));
    [c1 setFrameOrigin:NSMakePoint(24, 46)]; self.inPop.frame = NSMakeRect(20, 62, popW, 28);
    [c2 setFrameOrigin:NSMakePoint(24 + popW + 16, 46)]; self.chPop.frame = NSMakeRect(20 + popW + 16, 62, popW, 28);
    [c4 setFrameOrigin:NSMakePoint(24 + 2 * (popW + 16), 46)]; self.mixPop.frame = NSMakeRect(20 + 2 * (popW + 16), 62, popW, 28);
    [self.gainKnob setFrameOrigin:NSMakePoint(inW - self.gainKnob.frame.size.width - 20, 40)];
    [self.limLed setFrameOrigin:NSMakePoint(22, 108)];
    [self.stereoLed setFrameOrigin:NSMakePoint(NSMaxX(self.limLed.frame) + 26, 108)];
    [c3 setFrameOrigin:NSMakePoint(24, 146)];
    self.bigIn.frame = NSMakeRect(24, 162, inW - 48, 12);
    self.inNote.frame = NSMakeRect(24, 184, inW - 48, MAX(16, r1 - 184 - 14));
    // monitor
    NSView *m1 = [self.monPanel viewWithTag:1];
    [m1 setFrameOrigin:NSMakePoint(24, 46)];
    self.monPop.frame = NSMakeRect(20, 62, MIN(320, self.monPanel.frame.size.width - 44), 28);
    self.monNote.frame = NSMakeRect(24, 104, self.monPanel.frame.size.width - 48, MAX(16, r1 - 104 - 14));
    // recorder
    [self.recLed setFrameOrigin:NSMakePoint(22, 46)];
    [self.recTime sizeToFit]; [self.recTime setFrameOrigin:NSMakePoint(NSMaxX(self.recLed.frame) + 18, 40)];
    [self.filesBtn setFrameOrigin:NSMakePoint(thirdW - self.filesBtn.frame.size.width - 22, 46)];
    self.recNote.frame = NSMakeRect(24, 84, thirdW - 48, MAX(16, r2 - 84 - 14));
    // apps
    [self.loopLed setFrameOrigin:NSMakePoint(22, 46)];
    CGFloat ay = self.loopLed.hidden ? 46 : 80;
    [self.resetAppsBtn setFrameOrigin:NSMakePoint(22, ay)];
    self.appsNote.frame = NSMakeRect(24, ay + 32, thirdW - 48, MAX(16, r2 - ay - 32 - 14));
    // tools
    [self.scopeBtn setFrameOrigin:NSMakePoint(22, 46)];
    if (self.webBtn) [self.webBtn setFrameOrigin:NSMakePoint(NSMaxX(self.scopeBtn.frame) + 14, 46)];
}
- (void)sendAppToMic:(BOOL)on {
    if (!self.target || [self.target isEqual:@"voice"]) return;
    NSMutableDictionary *m = AppSpecMap();
    if (on) m[self.target] = @[@"ms", m[self.target][1] ?: @(-6)]; else [m removeObjectForKey:self.target];
    SaveAppSpecMap(m);
    [self fillTargets];
}
- (void)showTab:(int)t {
    self.fxTab = t;
    NSArray *fk = @[@"chorus.on", @"delay.on", @"reverb.on", @"pitch.on", @"lofi.on"];
    if (self.fxPower) {
        self.fxPower.key = fk[t]; [self.fxPower setTitleText:self.fxTabs[t].title];
        self.fxPower.on = chain_get([self P], [fk[t] UTF8String]) > 0.5f;
        [self.fxPower setFrameOrigin:NSMakePoint(self.fxPanel.frame.size.width - self.fxPower.frame.size.width - 16, 10)];
    }
    for (NSUInteger i = 0; i < self.fxPages.count; i++) self.fxPages[i].hidden = (int)i != t;
    for (NSUInteger i = 0; i < self.fxTabs.count; i++) self.fxTabs[i].alphaValue = (int)i == t ? 1 : 0.75;
    [self.fxPanel setNeedsDisplay:YES];
    [self layout];
}
- (void)vuMode:(int)m {
    self.vu.mode = m; self.vuGR.on = m == 0; self.vuOut.on = m == 1; self.vu.lamp = YES;
    self.vu.caption = m == 0 ? @"GAIN REDUCTION" : @"OUTPUT";
}

- (void)layout {
    NSSize S = self.root.bounds.size;
    if (S.width < 100) return;
    CGFloat sw = 236, x0 = sw + 20, W = S.width - x0 - 20;
    self.side.frame = NSMakeRect(0, 0, sw, S.height);
    // header
    // The heading and its subtitle take what they need on the left; the controls on the right give way
    // in turn (meters narrow, then the preset menu), and only then the subtitle is cut with "…".
    CGFloat needL = ceil(MAX(self.heading.attributedStringValue.size.width, self.sub.attributedStringValue.size.width + 2)) + 24;
    CGFloat fixedR = self.outKnob.frame.size.width + 8 + 18 + 22 + self.bypass.frame.size.width + 20 + 108 + 40 + 44
                   + ((self.target && ![self.target isEqual:@"voice"] && ![self.target isEqual:@"setup"]) ? self.volKnob.frame.size.width + self.micKnob.frame.size.width + 16 : 0)
                   - ([self.target isEqual:@"setup"] ? 108 + 40 + 44 + self.bypass.frame.size.width + 20 + self.outKnob.frame.size.width + 8 : 0);
    CGFloat room = S.width - 20 - x0 - fixedR;                                   // for both meters, the menu and the text
    CGFloat mw = 150, pw = 210;
    if (room - 2 * mw - pw < needL) mw = MAX(60, floor((room - pw - needL) / 2));
    if (room - 2 * mw - pw < needL) pw = MAX(120, room - 2 * mw - needL);
    CGFloat leftW = room - 2 * mw - pw - 16;
    self.heading.frame = NSMakeRect(x0, 34, MAX(120, leftW + 12), 30);
    self.sub.frame = NSMakeRect(x0 + 2, 66, MAX(120, leftW), 18);
    self.heading.lineBreakMode = self.sub.lineBreakMode = NSLineBreakByTruncatingTail;
    self.sub.toolTip = self.sub.attributedStringValue.size.width > self.sub.frame.size.width ? self.sub.stringValue : nil;
    CGFloat rx = S.width - 20;
    [self.outKnob setFrameOrigin:NSMakePoint(rx - self.outKnob.frame.size.width, 12)]; rx -= self.outKnob.frame.size.width + 8;
    BOOL appH = self.target && ![self.target isEqual:@"voice"] && ![self.target isEqual:@"setup"];
    self.micKnob.hidden = !appH;
    if (appH) {
        [self.volKnob setFrameOrigin:NSMakePoint(rx - self.volKnob.frame.size.width, 12)]; rx -= self.volKnob.frame.size.width + 8;
        [self.micKnob setFrameOrigin:NSMakePoint(rx - self.micKnob.frame.size.width, 12)]; rx -= self.micKnob.frame.size.width + 8;
    }
    self.outMeter.frame = NSMakeRect(rx - mw, 60, mw, 11); self.outLabel.frame = NSMakeRect(rx - mw, 42, mw, 14); rx -= mw + 18;
    self.inMeter.frame = NSMakeRect(rx - mw, 60, mw, 11); self.inLabel.frame = NSMakeRect(rx - mw, 42, mw, 14); rx -= mw + 22;
    [self.bypass setFrameOrigin:NSMakePoint(rx - self.bypass.frame.size.width, 50)]; rx -= self.bypass.frame.size.width + 20;
    BOOL appPage = self.target && ![self.target isEqual:@"voice"] && ![self.target isEqual:@"setup"];
    self.toMic.hidden = !appPage;
    self.muteLed.hidden = self.volKnob.hidden = !appPage;

    self.reset.frame = NSMakeRect(rx - 100, 44, 100, 30); rx -= 108;
    self.redoBtn.frame = NSMakeRect(rx - 36, 44, 36, 30); rx -= 40;
    self.undoBtn.frame = NSMakeRect(rx - 36, 44, 36, 30); rx -= 44;
    self.preset.frame = NSMakeRect(rx - pw, 45, pw, 28);
    BOOL setup = [self.target isEqual:@"setup"];
    if (self.setupView) {
        for (NSView *v in @[self.preset, self.undoBtn, self.redoBtn, self.reset, self.bypass, self.outKnob]) v.hidden = setup;
        for (NSView *v in @[self.chain, self.plugs, self.eqPanel, self.compPanel, self.dynPanel, self.tubePanel, self.fxPanel]) v.hidden = setup;
        self.setupView.hidden = !setup;
        if (setup) [self layoutSetup:NSMakeRect(x0, 96, W, S.height - 96 - 20)];
    }
    // chain
    self.chain.frame = NSMakeRect(x0, 96, W, 38);
    [self.chain setNeedsDisplay:YES];
    self.plugs.frame = NSMakeRect(x0, 136, W, 36);
    BOOL appPg = self.target && ![self.target isEqual:@"voice"] && ![self.target isEqual:@"setup"];
    if (self.destSeg) for (NSView *v in @[self.destSeg, self.routeLabel, self.routePop]) v.hidden = !appPg;
    if (appPg) {                                                       // the app's own switches, right end of the plugins row
        CGFloat ax = x0 + W;
        [self.destSeg setFrameOrigin:NSMakePoint(ax - self.destSeg.frame.size.width, 143)]; ax -= self.destSeg.frame.size.width + 10;
        [self.toMic setFrameOrigin:NSMakePoint(ax - self.toMic.frame.size.width, 145)]; ax -= self.toMic.frame.size.width + 18;
        [self.muteLed setFrameOrigin:NSMakePoint(ax - self.muteLed.frame.size.width, 145)]; ax -= self.muteLed.frame.size.width + 18;
        self.routePop.frame = NSMakeRect(ax - 190, 141, 190, 26); ax -= 196;
        [self.routeLabel setFrameOrigin:NSMakePoint(ax - self.routeLabel.frame.size.width, 148)]; ax -= self.routeLabel.frame.size.width;
        self.plugs.hintEnd = ax - x0 - 16;
    } else self.plugs.hintEnd = 0;
    [self.plugs setNeedsDisplay:YES];
    // two rows of modules
    CGFloat top = 182, gap = 14, avail = S.height - top - 20 - gap, r1 = floor(avail * 0.53), r2 = avail - r1;
    CGFloat compW = MIN(500, floor(W * 0.40)), eqW = W - compW - gap;
    self.eqPanel.frame = NSMakeRect(x0, top, eqW, r1);
    self.compPanel.frame = NSMakeRect(x0 + eqW + gap, top, compW, r1);
    CGFloat y2 = top + r1 + gap, dynW = 246, fxW = 410, tubeW = W - dynW - fxW - 2 * gap;
    self.dynPanel.frame = NSMakeRect(x0, y2, dynW, r2);
    self.tubePanel.frame = NSMakeRect(x0 + dynW + gap, y2, tubeW, r2);
    self.fxPanel.frame = NSMakeRect(x0 + dynW + tubeW + 2 * gap, y2, fxW, r2);

    // EQ: analyser options right of the title, display, band tabs, the strip of the selected band
    CGFloat lx = eqW - 16;
    for (MKSeg *sg in [self.rtaSegs reverseObjectEnumerator]) { lx -= sg.frame.size.width; [sg setFrameOrigin:NSMakePoint(lx, 9)]; lx -= 8; }
    [self.rtaLabel sizeToFit]; [self.rtaLabel setFrameOrigin:NSMakePoint(lx - self.rtaLabel.frame.size.width - 2, 12)];
    self.rtaLabel.hidden = lx - self.rtaLabel.frame.size.width < 150;
    CGFloat bkh = self.bandKnobs[0].frame.size.height, stripTop = r1 - bkh - 10, tabsTop = stripTop - 34;
    self.eq.frame = NSMakeRect(14, 38, eqW - 28, tabsTop - 44);
    self.bandTabs.frame = NSMakeRect(14, tabsTop, eqW - 28, 30);
    [self.bandPower setFrameOrigin:NSMakePoint(16, stripTop + 6)];
    [self.bandType setFrameOrigin:NSMakePoint(16, stripTop + 36)];
    [self.slopeSeg setFrameOrigin:NSMakePoint(16, stripTop + 36)];
    [self.solo setFrameOrigin:NSMakePoint(16, stripTop + 66)];
    NSMutableArray *vis = [NSMutableArray array]; for (MKKnob *k in self.bandKnobs) if (!k.hidden) [vis addObject:k];
    {                                                                   // the band's knobs read left to right from the switches
        CGFloat x = 132, tw = 0; for (NSView *v in vis) tw += v.frame.size.width;
        CGFloat gap = vis.count > 1 ? MIN(26, (eqW - 10 - x - tw) / (vis.count - 1)) : 0;
        for (NSView *v in vis) { [v setFrameOrigin:NSMakePoint(round(x), round(stripTop))]; x += v.frame.size.width + gap; }
    }
    // compressor: curve and GR meter on the left, knobs in a 3 x 2 grid on the right
    CGFloat kw = self.compKnobs[0].frame.size.width, kh = self.compKnobs[0].frame.size.height;
    CGFloat gridW = 2 * kw + 4, curveW = compW - gridW - 18 - 40, curveH = r1 - 54;
    self.transfer.frame = NSMakeRect(16, 40, curveW, curveH);
    self.compGR.frame = NSMakeRect(16 + curveW + 8, 40, 14, curveH);
    CGFloat rowGap = MAX(0, MIN(14, (curveH - 3 * kh) / 2)), gx = compW - gridW - 8, gy = 40 + MAX(0, (curveH - 3 * kh - 2 * rowGap) / 2);
    for (NSUInteger i = 0; i < self.compKnobs.count; i++)
        [self.compKnobs[i] setFrameOrigin:NSMakePoint(gx + (i % 2) * (kw + 4), gy + (i / 2) * (kh + rowGap))];
    // gate, then de-esser
    [self.gateOpen setFrameOrigin:NSMakePoint(dynW - self.gateOpen.frame.size.width - 13, 10)];
    CGFloat gk = self.gateKnobs[0].frame.size.height;
    Row(self.gateKnobs, 8, dynW - 8, 36);
    CGFloat dsTop = MIN(36 + gk + 22, r2 - gk - 46);
    [self.dsPower setFrameOrigin:NSMakePoint(14, dsTop)];
    [self.dsDef setFrameOrigin:NSMakePoint(NSMaxX(self.dsPower.frame) + 8, NSMidY(self.dsPower.frame) - 9)];
    CGFloat gx0 = NSMaxX(self.dsDef.frame) + 10;                          // GR meter fills what is left of the row
    self.dsGR.frame = NSMakeRect(gx0, NSMidY(self.dsPower.frame) - 5, MAX(24, dynW - 18 - gx0), 10);
    // DEFAULT buttons sit right after each module's printed title
    [self.eqDef setFrameOrigin:NSMakePoint(self.eqPanel.titleEnd + 14, 10)];
    [self.compDef setFrameOrigin:NSMakePoint(self.compPanel.titleEnd + 14, 10)];
    [self.gateDef setFrameOrigin:NSMakePoint(self.dynPanel.titleEnd + 8, 10)];
    [self.tubeDef setFrameOrigin:NSMakePoint(self.tubePanel.titleEnd + 14, 10)];
    [self.fxDef setFrameOrigin:NSMakePoint(self.fxPanel.titleEnd + 14, 10)];
    Row(self.dsKnobs, 30, dynW - 30, dsTop + 24);
    // tube: VU left, model switch and knobs right
    CGFloat side = 170, vuW = MIN(360, MIN(tubeW - side - 28, (r2 - 82) * 1.6)), vuH = vuW / 1.6;   // a meter has a real size
    CGFloat cwMax = 240, ox = MAX(18, floor((tubeW - (vuW + 10 + cwMax)) / 2));                          // the group sits centred
    self.vu.frame = NSMakeRect(ox, 40 + MAX(0, (r2 - 82 - vuH) / 2), vuW, vuH);
    [self.vuGR setFrameOrigin:NSMakePoint(ox + 6, NSMaxY(self.vu.frame) + 10)];
    [self.vuOut setFrameOrigin:NSMakePoint(ox + 6 + self.vuGR.frame.size.width + 18, NSMaxY(self.vu.frame) + 10)];
    CGFloat cx = ox + vuW + 10, cw = MIN(cwMax, tubeW - cx - 10);
    [self.model setFrameOrigin:NSMakePoint(cx + (cw - self.model.frame.size.width) / 2, 30)];
    Row(self.tubeKnobs, cx - 4, cx + cw + 4, MIN(30 + self.model.frame.size.height + 4, r2 - self.tubeKnobs[0].frame.size.height - 12));
    // effects
    CGFloat tx = 18;
    CGFloat slot = (fxW - 2 * tx) / MAX(1, (CGFloat)self.fxTabs.count);   // equal slots: nothing runs past the edge
    for (NSUInteger i = 0; i < self.fxTabs.count; i++) {
        MKLed *t = self.fxTabs[i]; [t fit];
        NSRect r = t.frame; r.size.width = MIN(r.size.width, slot - 2);
        r.origin = NSMakePoint(tx + i * slot + (slot - r.size.width) / 2, 40); t.frame = r;
    }
    [self.fxPower setFrameOrigin:NSMakePoint(fxW - self.fxPower.frame.size.width - 24, 10)];
    for (NSUInteger i = 0; i < self.fxPages.count; i++) {
        NSView *pg = self.fxPages[i];
        pg.frame = NSMakeRect(0, 68, fxW, r2 - 68);
        CGFloat kh2 = self.fxKnobs[i][0].frame.size.height;
        self.fxViz[i].frame = NSMakeRect(16, 2, fxW - 32, MAX(40, r2 - 68 - kh2 - 16));
        Row(self.fxKnobs[i], 14, fxW - 14, r2 - 68 - kh2 - 10);
    }
    [self.root setNeedsDisplay:YES];
}

// ---- state -> controls

- (void)sync {
    chain_params *p = [self P];
    BOOL on = p->on > 0.5f;
    for (MKKnob *k in self.knobs) {
        if (IsUIKey(k.key)) { k.value = [self getKey:k.key]; k.dim = NO; continue; }
        k.value = chain_get(p, k.key.UTF8String);
        NSString *sec = [k.key componentsSeparatedByString:@"."][0];
        float secOn = 1;
        if ([sec isEqual:@"tube"]) secOn = p->tube_model >= 1 || [k.key isEqual:@"tube.model"];
        else if ([sec hasPrefix:@"eq"] && sec.length == 3) secOn = chain_get(p, [[sec stringByAppendingString:@".on"] UTF8String]);
        else if (![sec hasPrefix:@"eq"] && ![sec isEqual:@"out"]) { const chain_key *ki = KeyInfo([sec stringByAppendingString:@".on"]); if (ki) secOn = chain_get(p, ki->key); }
        k.dim = !on || secOn < 0.5f;
    }
    for (MKLed *l in self.leds) l.on = (IsUIKey(l.key) ? [self getKey:l.key] : chain_get(p, l.key.UTF8String)) > 0.5f;
    for (MKSeg *sg in self.segs) sg.value = IsUIKey(sg.key) ? [self getKey:sg.key] : chain_get(p, sg.key.UTF8String);
    [self.bandTabs setNeedsDisplay:YES];
    int pr = chain_which_preset(p);
    [self showPreset:pr];
    for (NSView *v in @[self.eq, self.transfer, self.chain, self.plugs]) [v setNeedsDisplay:YES];
    for (MKFxViz *v in self.fxViz) if (!v.hidden && !v.superview.hidden) [v setNeedsDisplay:YES];
    self.vu.lamp = on && (p->tube_model >= 1 || self.vu.mode == 1);
    [self updateSideBadges];
}
- (void)updateSideBadges {
    NSMutableArray *rows = [NSMutableArray array];
    for (NSDictionary *r in self.side.rows) {
        NSMutableDictionary *m = [r mutableCopy];
        chain_entry *ce = chain_entry_find(&_f, [r[@"key"] UTF8String], false);
        m[@"fx"] = @(ce ? CountFx(&ce->p) + ce->nplug : 0);
        [rows addObject:m];
    }
    if (![rows isEqualToArray:self.side.rows]) { self.side.rows = rows; [self.side setNeedsDisplay:YES]; }
}

// ---- actions

- (void)plugsChanged { _dirty = YES; [self flush]; [self.plugs setNeedsDisplay:YES]; [self updateSideBadges]; }
- (void)openPlug:(chain_plug)pl {
    MKPlugEditor *ed = self.editors[@(pl.id)];
    if (ed) { [ed.window makeKeyAndOrderFront:nil]; return; }
    ed = [MKPlugEditor new];
    __weak MonaSettings *w = self;
    ed.closed = ^(uint32_t pid) { dispatch_async(dispatch_get_main_queue(), ^{ [w.editors removeObjectForKey:@(pid)]; }); };
    if ([ed openPlug:pl]) self.editors[@(pl.id)] = ed;
    else NSBeep();
}
// Tests: time what a drag does (MONA_BENCH): the model and file side, then the redraw.
static NSMutableDictionary<NSString *, NSNumber *> *gDrawT, *gDrawN;
static void BenchHookDraw(Class c) {                    // tests: count and time drawRect: of one class
    Method m = class_getInstanceMethod(c, @selector(drawRect:));
    if (!m) return;
    void (*orig)(id, SEL, NSRect) = (void (*)(id, SEL, NSRect))method_getImplementation(m);
    NSString *name = NSStringFromClass(c);
    IMP imp = imp_implementationWithBlock(^(id slf, NSRect r) {
        double t0 = CACurrentMediaTime(); orig(slf, @selector(drawRect:), r);
        gDrawT[name] = @(gDrawT[name].doubleValue + CACurrentMediaTime() - t0); gDrawN[name] = @(gDrawN[name].intValue + 1);
    });
    if (!class_addMethod(c, @selector(drawRect:), imp, method_getTypeEncoding(m))) method_setImplementation(m, imp);
}
- (void)bench {
    NSWindow *win = self.window;
    {   // switching pages in the sidebar
        NSString *app = nil;
        for (NSDictionary *r in self.side.rows) if (![r[@"key"] isEqual:@"voice"] && ![r[@"key"] isEqual:@"setup"]) { app = r[@"key"]; break; }
        NSArray *pages = app ? @[@"setup", @"voice", app, @"voice", @"setup", app] : @[@"setup", @"voice", @"setup", @"voice"];
        gDrawT = [NSMutableDictionary dictionary]; gDrawN = [NSMutableDictionary dictionary];
        for (NSString *cn in @[@"MKPanel", @"MKKnob", @"MKVU", @"MKFxViz", @"MKMeter", @"MKSidebar",  @"MKEQ", @"MKLed", @"MKRoot", @"MKTransfer", @"MKChain", @"MKPlugs", @"MKPush", @"MKSeg", @"MKScreen", @"NSTextField", @"NSPopUpButton", @"NSButton", @"NSControl", @"NSView"])
            if (NSClassFromString(cn)) BenchHookDraw(NSClassFromString(cn));
        const char *bs = getenv("MONA_BENCH_SIZE"); int bw = 0, bh = 0;
        if (bs && sscanf(bs, "%dx%d", &bw, &bh) == 2) { [win setContentSize:NSMakeSize(bw, bh)]; [win displayIfNeeded]; }
        fprintf(stderr, "window %.0fx%.0f, backing x%.0f\n", win.contentView.bounds.size.width, win.contentView.bounds.size.height, win.backingScaleFactor);
        if (getenv("MONA_BENCH_LOOP")) {                              // for a profiler: switch pages over and over, then quit
            double t0 = CACurrentMediaTime();
            for (int i = 0; i < 400; i++) { [self pick:pages[i % pages.count]]; [win displayIfNeeded]; [CATransaction flush]; }
            fprintf(stderr, "loop: %.1f ms per switch\n", (CACurrentMediaTime() - t0) / 400 * 1e3);
            return;
        }
        for (int i = 0; i < 3; i++) {
            double t0 = CACurrentMediaTime(); [win displayIfNeeded]; [CATransaction flush];
            fprintf(stderr, "idle frame (nothing changed) %.1f ms\n", (CACurrentMediaTime() - t0) * 1e3);
        }
        for (NSString *pg in pages) {
            double t0 = CACurrentMediaTime();
            [self pick:pg];
            double t1 = CACurrentMediaTime();
            [gDrawT removeAllObjects]; [gDrawN removeAllObjects];
            [win displayIfNeeded]; [CATransaction flush];
            double t2 = CACurrentMediaTime();
            NSMutableString *who = [NSMutableString string];
            for (NSString *k in [gDrawT keysSortedByValueUsingSelector:@selector(compare:)].reverseObjectEnumerator)
                [who appendFormat:@" %@ x%d %.1f;", k, gDrawN[k].intValue, gDrawT[k].doubleValue * 1e3];
            fprintf(stderr, "page %-22s pick %6.1f ms, draw %6.1f ms:%s\n", pg.UTF8String, (t1 - t0) * 1e3, (t2 - t1) * 1e3, who.UTF8String);
        }
        for (NSString *pg in pages) {                                  // the full cost of drawing a page, at Retina scale
            [self pick:pg];
            NSView *rv = win.contentView; NSRect b = rv.bounds;
            NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:(NSInteger)b.size.width * 2 pixelsHigh:(NSInteger)b.size.height * 2
                bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
            rep.size = b.size;
            double t0 = CACurrentMediaTime(); [rv cacheDisplayInRect:b toBitmapImageRep:rep];
            fprintf(stderr, "full draw %-22s %6.1f ms\n", pg.UTF8String, (CACurrentMediaTime() - t0) * 1e3);
        }
        {   // where the time goes: each view drawn alone (without its subviews), summed by class
            [self pick:@"voice"];
            NSMutableDictionary<NSString *, NSNumber *> *tm = [NSMutableDictionary dictionary], *cnt = [NSMutableDictionary dictionary];
            NSMutableArray *stack = [NSMutableArray arrayWithObject:win.contentView];
            while (stack.count) {
                NSView *v = stack.lastObject; [stack removeLastObject];
                [stack addObjectsFromArray:v.subviews];
                if (v.hidden || v.bounds.size.width < 1 || v.bounds.size.height < 1) continue;
                NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:(NSInteger)ceil(v.bounds.size.width * 2) pixelsHigh:(NSInteger)ceil(v.bounds.size.height * 2)
                    bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
                rep.size = v.bounds.size;
                NSGraphicsContext *g = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
                double t0 = CACurrentMediaTime();
                [NSGraphicsContext saveGraphicsState]; [NSGraphicsContext setCurrentContext:g];
                if (v.isFlipped) { CGContextTranslateCTM(g.CGContext, 0, v.bounds.size.height); CGContextScaleCTM(g.CGContext, 1, -1); }
                [v drawRect:v.bounds];
                [NSGraphicsContext restoreGraphicsState];
                NSString *c = NSStringFromClass(v.class);
                tm[c] = @(tm[c].doubleValue + CACurrentMediaTime() - t0); cnt[c] = @(cnt[c].intValue + 1);
            }
            for (NSString *c in [tm keysSortedByValueUsingSelector:@selector(compare:)].reverseObjectEnumerator)
                if (tm[c].doubleValue > 0.002) fprintf(stderr, "  by class %-16s x%-3d %6.1f ms\n", c.UTF8String, cnt[c].intValue, tm[c].doubleValue * 1e3);
        }
        double t0 = CACurrentMediaTime(); [self fillSetup]; fprintf(stderr, "  fillSetup %.1f ms\n", (CACurrentMediaTime() - t0) * 1e3);
        t0 = CACurrentMediaTime(); [self fillTargets]; fprintf(stderr, "  fillTargets %.1f ms\n", (CACurrentMediaTime() - t0) * 1e3);
        t0 = CACurrentMediaTime(); [self fillTargets]; fprintf(stderr, "  fillTargets again %.1f ms\n", (CACurrentMediaTime() - t0) * 1e3);
        if (@available(macOS 14.2, *)) { t0 = CACurrentMediaTime(); (void)AudioApps(); fprintf(stderr, "    AudioApps %.1f ms\n", (CACurrentMediaTime() - t0) * 1e3); }
        t0 = CACurrentMediaTime(); (void)AppSpecMap(); fprintf(stderr, "    AppSpecMap %.1f ms\n", (CACurrentMediaTime() - t0) * 1e3);
        t0 = CACurrentMediaTime(); [self layout]; fprintf(stderr, "  layout %.1f ms\n", (CACurrentMediaTime() - t0) * 1e3);
        t0 = CACurrentMediaTime(); [self sync]; fprintf(stderr, "  sync %.1f ms\n", (CACurrentMediaTime() - t0) * 1e3);
        t0 = CACurrentMediaTime(); [self applyRTA]; fprintf(stderr, "  applyRTA %.1f ms\n", (CACurrentMediaTime() - t0) * 1e3);
        t0 = CACurrentMediaTime(); mona_ui_poll(); fprintf(stderr, "  mona_ui_poll %.1f ms\n", (CACurrentMediaTime() - t0) * 1e3);
    }
    MKKnob *k = nil; for (MKKnob *x in self.knobs) if ([x.key isEqual:@"comp.thr"]) k = x;
    double tSet = 0, tDraw = 0, worst = 0;
    for (int i = 0; i < 60; i++) {
        double t0 = CACurrentMediaTime();
        [k commit:-40 + (i % 20)];
        double t1 = CACurrentMediaTime();
        [win displayIfNeeded];
        double t2 = CACurrentMediaTime();
        tSet += t1 - t0; tDraw += t2 - t1; worst = fmax(worst, t2 - t0);
        usleep(16000);
    }
    fprintf(stderr, "knob: set %.2f ms, draw %.2f ms, worst %.2f ms\n", tSet / 60 * 1e3, tDraw / 60 * 1e3, worst * 1e3);
    tSet = tDraw = worst = 0;
    for (int i = 0; i < 60; i++) {
        double t0 = CACurrentMediaTime();
        [self set:@"eq3.hz" value:500 + 20 * i]; [self set:@"eq3.db" value:-6 + 0.2f * i];
        double t1 = CACurrentMediaTime();
        [win displayIfNeeded];
        double t2 = CACurrentMediaTime();
        tSet += t1 - t0; tDraw += t2 - t1; worst = fmax(worst, t2 - t0);
        usleep(16000);
    }
    fprintf(stderr, "eq:   set %.2f ms, draw %.2f ms, worst %.2f ms\n", tSet / 60 * 1e3, tDraw / 60 * 1e3, worst * 1e3);
    struct { const char *name; NSView *v; } parts[] = {{"eq", self.eq}, {"transfer", self.transfer}, {"fxPanel", self.fxPanel}, {"tubePanel", self.tubePanel},
                                                       {"vu", self.vu}, {"side", self.side}, {"chain", self.chain}, {"knob", k}, {"compPanel", self.compPanel}};
    for (size_t i = 0; i < sizeof parts / sizeof *parts; i++) {
        double t0 = CACurrentMediaTime();
        for (int j = 0; j < 20; j++) { [parts[i].v setNeedsDisplay:YES]; [parts[i].v displayIfNeeded]; }
        fprintf(stderr, "  draw %-10s %.2f ms\n", parts[i].name, (CACurrentMediaTime() - t0) / 20 * 1e3);
    }
    double t0 = CACurrentMediaTime();
    for (int j = 0; j < 20; j++) { [self tick:nil]; [win displayIfNeeded]; }
    fprintf(stderr, "tick+draw %.2f ms\n", (CACurrentMediaTime() - t0) / 20 * 1e3);
    t0 = CACurrentMediaTime();
    for (int j = 0; j < 20; j++) { _dirty = YES; [self flush]; }
    fprintf(stderr, "flush %.2f ms\n", (CACurrentMediaTime() - t0) / 20 * 1e3);
    fprintf(stderr, "layer-backed: %d\n", win.contentView.wantsLayer || win.contentView.layer != nil);
}
// ---- presets: the built-in ones, then the user's own (~/.config/mona/presets/<name>.conf + <name>.plugins/)
static NSString *PresetDir(void) {        // ~/.config/mona/presets (next to plugins/)
    char p[1200]; ph_state_path(0, p, sizeof p);
    return [[[NSString stringWithUTF8String:p] stringByDeletingLastPathComponent].stringByDeletingLastPathComponent stringByAppendingPathComponent:@"presets"];
}
static NSString *PluginStatePath(uint32_t pid) { char p[1200]; ph_state_path(pid, p, sizeof p); return [NSString stringWithUTF8String:p]; }
- (NSArray<NSString *> *)userPresets {
    NSMutableArray *a = [NSMutableArray array];
    for (NSString *f in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:PresetDir() error:nil])
        if ([f.pathExtension isEqual:@"conf"]) [a addObject:f.stringByDeletingPathExtension];
    return [a sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
}
- (void)fillPresets {
    NSMenu *m = self.preset.menu; [m removeAllItems];
    NSArray *builtin = @[SS(@"Пресет: Выкл.", @"Preset: Off"), SS(@"Пресет: Натурально", @"Preset: Natural"), SS(@"Пресет: Стрим", @"Preset: Stream"),
                         SS(@"Пресет: Подкаст", @"Preset: Podcast"), SS(@"Пресет: Радио", @"Preset: Radio")];
    for (NSUInteger i = 0; i < builtin.count; i++) { NSMenuItem *it = [m addItemWithTitle:builtin[i] action:nil keyEquivalent:@""]; it.tag = 100 + (NSInteger)i; }
    NSArray *mine = [self userPresets];
    if (mine.count) {
        [m addItem:[NSMenuItem separatorItem]];
        for (NSString *n in mine) { NSMenuItem *it = [m addItemWithTitle:[@"★ " stringByAppendingString:n] action:nil keyEquivalent:@""]; it.tag = 200; it.representedObject = n; }
    }
    [m addItem:[NSMenuItem separatorItem]];
    NSMenuItem *custom = [m addItemWithTitle:SS(@"Своя настройка", @"Custom") action:nil keyEquivalent:@""]; custom.tag = 1; custom.enabled = NO;
    [m addItemWithTitle:SS(@"Сохранить как пресет…", @"Save as preset…") action:nil keyEquivalent:@""].tag = 300;
    if (mine.count) {
        NSMenuItem *del = [m addItemWithTitle:SS(@"Удалить пресет", @"Delete preset") action:nil keyEquivalent:@""];
        del.tag = 0; del.submenu = [NSMenu new];
        for (NSString *n in mine) { NSMenuItem *it = [del.submenu addItemWithTitle:n action:@selector(deletePreset:) keyEquivalent:@""]; it.target = self; it.representedObject = n; }
    }
}
- (void)showPreset:(int)builtin {
    NSMenu *m = self.preset.menu;
    for (NSMenuItem *it in m.itemArray) {
        if ((builtin >= 0 && it.tag == 100 + builtin && !self.userPreset) || (it.tag == 200 && [it.representedObject isEqual:self.userPreset])) { [self.preset selectItem:it]; return; }
    }
    [self.preset selectItem:[m itemWithTag:1]];
}
- (void)presetChanged:(NSPopUpButton *)b {
    NSMenuItem *it = b.selectedItem;
    if (it.tag >= 100 && it.tag < 100 + CHAIN_PRESET_COUNT) {
        [self record];
        chain_apply_preset([self P], (int)(it.tag - 100)); _dirty = YES; [self flush]; [self sync];
    } else if (it.tag == 200) [self loadPreset:it.representedObject];
    else if (it.tag == 300) [self savePreset];
    else [self sync];
}
- (void)savePreset {
    NSAlert *a = [NSAlert new];
    a.messageText = SS(@"Сохранить пресет", @"Save preset");
    a.informativeText = SS(@"Сохранится вся цепочка этого источника, вместе с плагинами и их настройками.", @"The whole chain of this source is saved, plugins and their settings included.");
    NSTextField *tf = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 260, 24)];
    tf.placeholderString = SS(@"Название", @"Name"); tf.stringValue = self.userPreset ?: @"";
    a.accessoryView = tf;
    [a addButtonWithTitle:SS(@"Сохранить", @"Save")]; [a addButtonWithTitle:SS(@"Отмена", @"Cancel")];
    a.window.initialFirstResponder = tf;
    [a beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) {
        NSString *name = [[tf.stringValue stringByReplacingOccurrencesOfString:@"/" withString:@"-"] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (r == NSAlertFirstButtonReturn && name.length) [self writePreset:name];
        [self sync];
    }];
}
- (void)writePreset:(NSString *)name {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *dir = PresetDir(), *pdir = [dir stringByAppendingPathComponent:[name stringByAppendingString:@".plugins"]];
    [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    [fm removeItemAtPath:pdir error:nil];
    for (MKPlugEditor *ed in self.editors.allValues) [ed saveState];          // what is open in plugin windows right now
    chain_file *f = calloc(1, sizeof *f);
    chain_entry *e = chain_entry_find(f, "preset", true);
    *e = *[self E]; snprintf(e->name, sizeof e->name, "preset"); e->p.eq_solo = 0;
    if (e->nplug) [fm createDirectoryAtPath:pdir withIntermediateDirectories:YES attributes:nil error:nil];
    for (int i = 0; i < e->nplug; i++)
        [fm copyItemAtPath:PluginStatePath(e->plug[i].id) toPath:[pdir stringByAppendingPathComponent:[NSString stringWithFormat:@"%08x.plist", e->plug[i].id]] error:nil];
    char *txt = calloc(1, 65536);
    chain_write(f, txt, 65536);
    [[NSString stringWithUTF8String:txt] writeToFile:[dir stringByAppendingPathComponent:[name stringByAppendingString:@".conf"]] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    free(txt); free(f);
    [self fillPresets];
    self.userPreset = name;
}
- (void)loadPreset:(NSString *)name {
    NSString *dir = PresetDir(), *pdir = [dir stringByAppendingPathComponent:[name stringByAppendingString:@".plugins"]];
    NSString *txt = [NSString stringWithContentsOfFile:[dir stringByAppendingPathComponent:[name stringByAppendingString:@".conf"]] encoding:NSUTF8StringEncoding error:nil];
    if (!txt) { NSBeep(); return; }
    chain_file *f = calloc(1, sizeof *f);
    chain_parse(f, txt.UTF8String);
    chain_entry *src = chain_entry_find(f, "preset", false);
    if (src) {
        [self record];
        chain_entry *e = [self E];
        char keep[256]; memcpy(keep, e->name, sizeof keep);
        *e = *src; memcpy(e->name, keep, sizeof keep);
        NSFileManager *fm = [NSFileManager defaultManager];
        for (int i = 0; i < e->nplug; i++) {                                  // own copies of the plugin states
            uint32_t old = e->plug[i].id, nid = arc4random() | 1;
            NSString *from = [pdir stringByAppendingPathComponent:[NSString stringWithFormat:@"%08x.plist", old]];
            [fm createDirectoryAtPath:PluginStatePath(nid).stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
            [fm copyItemAtPath:from toPath:PluginStatePath(nid) error:nil];
            e->plug[i].id = nid;
        }
        _dirty = YES; [self flush];
        self.userPreset = name;
        [self.plugs setNeedsDisplay:YES];
    }
    free(f);
    [self sync];
}
- (void)deletePreset:(NSMenuItem *)it {
    NSString *name = it.representedObject, *dir = PresetDir();
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm trashItemAtURL:[NSURL fileURLWithPath:[dir stringByAppendingPathComponent:[name stringByAppendingString:@".conf"]]] resultingItemURL:nil error:nil];
    [fm trashItemAtURL:[NSURL fileURLWithPath:[dir stringByAppendingPathComponent:[name stringByAppendingString:@".plugins"]]] resultingItemURL:nil error:nil];
    if ([self.userPreset isEqual:name]) self.userPreset = nil;
    [self fillPresets]; [self sync];
}
- (void)resetAll:(id)s { (void)s; [self record]; chain_defaults([self P]); _dirty = YES; [self flush]; [self sync]; }
- (void)pick:(NSString *)k {
    if (self.target && [self P]->eq_solo != 0) { [self P]->eq_solo = 0; _dirty = YES; }
    [self flush];
    if (![self.target isEqual:k]) [self.transfer clearHistory];   // the history belongs to the page it was recorded on
    self.target = k; self.side.selected = k;
    BOOL voice = [k isEqual:@"voice"], setup = [k isEqual:@"setup"];
    self.heading.stringValue = setup ? SS(@"Вход и выход", @"Input & output") : voice ? SS(@"Микрофон", @"Microphone") : NameOfApp(k);
    self.sub.stringValue = setup ? SS(@"микрофон, мониторинг, запись", @"microphone, monitoring, recording")
                         : voice ? SS(@"голос → Mona Mono и Mona Stereo", @"voice → Mona Mono and Mona Stereo")
                                 : SS(@"звук программы", @"app sound");
    [self fillSetup];
    [self layout];                                   // the header fits its new texts
    [self applyRTA];
    [self sync];
}
static NSString *AppSub(NSString *b, BOOL playing, NSDictionary *spec) {
    if (spec[b]) return SS(@"в микрофоне", @"to mic");
    return playing ? SS(@"играет", @"playing") : SS(@"запущена", @"running");
}
- (void)fillTargets {
    NSDictionary *spec = AppSpecMap();
    if (self.target && ![self.target isEqual:@"voice"] && ![self.target isEqual:@"setup"]) self.toMic.on = spec[self.target] != nil;
    NSMutableArray *rows = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet setWithObjects:@"voice", @"setup", nil];
    static NSImage *micIcon;
    if (!micIcon) micIcon = [NSImage imageWithSize:NSMakeSize(26, 26) flipped:NO drawingHandler:^BOOL(NSRect r) {
        NSBezierPath *bg = [NSBezierPath bezierPathWithRoundedRect:r xRadius:7 yRadius:7];
        [[[NSGradient alloc] initWithStartingColor:RGB(0xf3e3b8, 1) endingColor:RGB(0xd8bd7c, 1)] drawInBezierPath:bg angle:-90];
        NSImage *t = [[NSImage imageWithSystemSymbolName:@"mic.fill" accessibilityDescription:nil] imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:13 weight:NSFontWeightSemibold]];
        if (t) {
            NSImage *tinted = [NSImage imageWithSize:t.size flipped:NO drawingHandler:^BOOL(NSRect rr) { [t drawInRect:rr]; [RGB(0x2e3a2a, 1) set]; NSRectFillUsingOperation(rr, NSCompositingOperationSourceAtop); return YES; }];
            [tinted drawInRect:NSMakeRect((26 - t.size.width) / 2, (26 - t.size.height) / 2, t.size.width, t.size.height)];
        }
        return YES;
    }];
    static NSImage *setupIcon;
    if (!setupIcon) setupIcon = [NSImage imageWithSize:NSMakeSize(26, 26) flipped:NO drawingHandler:^BOOL(NSRect r) {
        NSBezierPath *bg = [NSBezierPath bezierPathWithRoundedRect:r xRadius:7 yRadius:7];
        [[[NSGradient alloc] initWithStartingColor:RGB(0x4a4d51, 1) endingColor:RGB(0x2c2e31, 1)] drawInBezierPath:bg angle:-90];
        NSImage *t = [[NSImage imageWithSystemSymbolName:@"slider.horizontal.3" accessibilityDescription:nil] imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:12 weight:NSFontWeightSemibold]];
        if (t) {
            NSImage *tinted = [NSImage imageWithSize:t.size flipped:NO drawingHandler:^BOOL(NSRect rr) { [t drawInRect:rr]; [RGB(0xf3dca0, 1) set]; NSRectFillUsingOperation(rr, NSCompositingOperationSourceAtop); return YES; }];
            [tinted drawInRect:NSMakeRect((26 - t.size.width) / 2, (26 - t.size.height) / 2, t.size.width, t.size.height)];
        }
        return YES;
    }];
    [rows addObject:@{@"key": @"setup", @"name": SS(@"Вход и выход", @"Input & output"), @"sub": [NSString stringWithUTF8String:mona_device()].length ? [NSString stringWithUTF8String:mona_device()] : SS(@"микрофон не выбран", @"no microphone"),
                      @"icon": setupIcon, @"section": SS(@"Mona", @"Mona")}];
    [rows addObject:@{@"key": @"voice", @"name": SS(@"Микрофон", @"Microphone"), @"sub": SS(@"голос", @"voice"), @"icon": micIcon, @"section": SS(@"Голос", @"Voice")}];
    if (@available(macOS 14.2, *)) if (!self.lastApps) self.lastApps = AudioApps();
    for (NSDictionary *e in self.lastApps) {
        NSString *b = e[@"bundle"];
        if (!b.length || [seen containsObject:b]) continue;
        [seen addObject:b];
        [rows addObject:@{@"key": b, @"name": e[@"name"] ?: NameOfApp(b), @"sub": AppSub(b, [e[@"playing"] boolValue], spec), @"live": @(spec[b] != nil), @"icon": IconOfApp(b)}];
    }
    for (int i = 0; i < _f.n; i++) {
        NSString *b = [NSString stringWithUTF8String:_f.e[i].name];
        if ([seen containsObject:b]) continue;
        [seen addObject:b];
        [rows addObject:@{@"key": b, @"name": NameOfApp(b), @"sub": SS(@"закрыта", @"not running"), @"icon": IconOfApp(b)}];
    }
    if (self.target && ![seen containsObject:self.target])
        [rows addObject:@{@"key": self.target, @"name": NameOfApp(self.target), @"sub": SS(@"закрыта", @"not running"), @"icon": IconOfApp(self.target)}];
    NSUInteger cap = (NSUInteger)MAX(3, (self.root.bounds.size.height - 96 - 3 * 26 - 90) / 48);
    if (rows.count > cap) [rows removeObjectsInRange:NSMakeRange(cap, rows.count - cap)];
    if (rows.count > 2) { NSMutableDictionary *a = [rows[2] mutableCopy]; a[@"section"] = SS(@"Программы", @"Apps"); rows[2] = a; }
    self.side.rows = rows;
    [self updateSideBadges];
}

// ---- 60 Hz: meters, needle, spectrum, file sync

- (void)tick:(id)t {
    (void)t;
    if (NSEvent.pressedMouseButtons == 0) _gesture = NO;
    double now = CACurrentMediaTime();
    if (_dirty && now - _lastFlush > 0.03) [self flush];
    if (now - _lastPoll > 0.25) {                                  // edits made from the menu
        _lastPoll = now;
        if (mona_chains_mtime() != _mtime && !_dirty) { [self reload]; [self sync]; }
    }
    if (now - _lastList > 3) {                       // the app list asks coreaudiod (~12 ms): not on the main thread
        _lastList = now;
        if (@available(macOS 14.2, *)) {
            __weak MonaSettings *wl = self;
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                NSArray *apps = AudioApps();
                dispatch_async(dispatch_get_main_queue(), ^{ wl.lastApps = apps; [wl fillTargets]; });
            });
        } else [self fillTargets];
    }
    if (self.window.visible && self.window.occlusionState & NSWindowOcclusionStateVisible) mm_ui_alive();
    if (NSEvent.pressedMouseButtons == 0 && self.pendingCfg.count) [self flushUI];
    if (!self.setupView.hidden) {
        static double lastSetup;
        if (now - lastSetup > 1) {
            lastSetup = now; mona_ui_poll();
            double sec = mona_record_seconds();
            self.recTime.stringValue = mona_recording() ? [NSString stringWithFormat:@"%d:%02d", (int)sec / 60, (int)sec % 60] : @"0:00";
            self.recTime.textColor = mona_recording() ? RGB(0xe0735a, 1) : kDim;
        }
    }   // live levels: the bridge opens the mic
    const mona_meters *mm = mm_open_reader();
    uint64_t ns = mm_now();
    BOOL voice = [self.target isEqual:@"voice"] || [self.target isEqual:@"setup"];   // the setup page shows the mic meters
    float inDb = -120, outDb = -120, cgr = 0, tgr = 0, dgr = 0, gate = 1, cin = -120;
    BOOL sideDirty = NO;
    float dyn[6] = {0};
    if (mm) {
        BOOL alive = ns - mm->t < 400000000ull;
        if (voice && alive) {
            inDb = DB(mm->in_pk); outDb = DB(mm->out_pk); cgr = mm->comp_gr; tgr = mm->tube_gr; dgr = mm->ds_gr; gate = mm->gate; cin = mm->comp_in;
            for (int b = 0; b < 6; b++) dyn[b] = mm->eq_dyn[b];
        }
        for (NSDictionary *r in self.side.rows) {
            NSString *k = r[@"key"]; float lv = -120;
            if ([k isEqual:@"voice"]) lv = alive ? DB(mm->out_pk) : -120;
            else for (int i = 0; i < MM_ENTRIES; i++) {
                const mm_entry *e = &mm->e[i];
                if (ns - e->t > 400000000ull || strcmp(e->bundle, k.UTF8String)) continue;
                lv = fmaxf(lv, DB(e->pk));
                if (!voice && [k isEqual:self.target]) {
                    outDb = fmaxf(outDb, DB(e->pk)); cgr = fmaxf(cgr, e->comp_gr); tgr = fmaxf(tgr, e->tube_gr);
                    for (int b = 0; b < 6; b++) if (fabsf(e->eq_dyn[b]) > fabsf(dyn[b])) dyn[b] = e->eq_dyn[b];
                }
            }
            float old = self.side.levels[k] ? self.side.levels[k].floatValue : -120;
            if (fabsf(fmaxf(old, -60) - fmaxf(lv, -60)) > 1.5f) { self.side.levels[k] = @(lv); sideDirty = YES; }
        }
        if (sideDirty) [self.side setNeedsDisplay:YES];
    }
    if (gDemoSignal && voice) {                                     // tests: one made-up moment of speech, the same on every meter
        chain_params *dp = [self P];
        cgr = self.transfer.grDb; inDb = self.transfer.inDb + 2; cin = self.transfer.inDb;
        outDb = inDb - cgr + (dp->comp_on > 0.5f ? dp->comp_makeup : 0) - 1.5f;
        tgr = dp->tube_model >= 1 ? 4.5f : 0; dgr = dp->ds_on > 0.5f ? 2.5f : 0; gate = 1;
        if (fabsf([self.side.levels[@"voice"] floatValue] - outDb) > 0.1f) { self.side.levels[@"voice"] = @(outDb); [self.side setNeedsDisplay:YES]; }
        [self demoSpectrum];
    }
    BOOL dynMoved = NO;                                            // dynamic EQ bands moving right now
    for (int b = 0; b < 6; b++) if (fabsf(dyn[b] - _eqDyn[b]) > 0.05f) { _eqDyn[b] = dyn[b]; dynMoved = YES; }
    if (dynMoved) [self.eq setNeedsDisplay:YES];
    self.inMeter.value = voice ? inDb : -120; self.outMeter.value = outDb;
    if (!self.setupView.hidden) self.bigIn.value = inDb;
    self.inLabel.stringValue = voice && inDb > -90 ? [NSString stringWithFormat:@"INPUT  %.1f dB", inDb] : @"INPUT  —";
    self.outLabel.stringValue = outDb > -90 ? [NSString stringWithFormat:@"OUTPUT  %.1f dB", outDb] : @"OUTPUT  —";
    self.compGR.value = cgr; self.dsGR.value = dgr;
    self.gateOpen.on = [self P]->gate_on > 0.5f && gate > 0.5f && inDb > -90;
    {   // compressor display: voice has the detector level; an app only its output, so its input is worked back
        chain_params *cp = [self P];
        float mk = cp->comp_on > 0.5f ? cp->comp_makeup : 0, cIn, cOut; BOOL cLive;
        if (voice) { cIn = cin; cOut = cin - cgr + mk; cLive = mm && ns - mm->t < 400000000ull && cin > -119; }
        else { cOut = outDb; cIn = outDb + cgr - mk; cLive = outDb > -119; }
        [self.transfer feedIn:cIn out:cOut gr:cgr live:cLive];
    }
    self.vu.target = self.vu.mode == 0 ? tgr : (outDb > -90 ? outDb + 15 : -40);       // 0 VU ≈ -15 dBFS peak
    static double lastStep;
    double dt = lastStep > 0 ? fmin(fmax(now - lastStep, 1 / 240.0), 0.05) : 1 / 60.0; lastStep = now;
    [self.vu step:dt];
    static double lastSpec;                                        // the spectrum keeps its 60 Hz smoothing
    if (!gDemoSignal && voice && mm && ns - mm->t < 400000000ull && now - lastSpec >= 1 / 62.0) { lastSpec = now; [self spectrum:mm]; }
}
- (void)demoSpectrum {                                             // tests: a voice spectrum after the high-pass, as the analyser shows it
    BOOL pre = [[NSUserDefaults standardUserDefaults] integerForKey:@"eqRTA"] == 1;
    for (int i = 0; i < 256; i++) {
        double f = 20 * pow(1000, (i + 0.5) / 256.0);
        double db = -40 - 2.2 * fabs(log2(f / 900));                                   // broad body of the voice
        double hp = pre ? 55 : 110;                                                    // PRE: only the mic's own roll-off
        if (f < hp) db -= 22 * log2(hp / f);                                           // high-pass below ~100 Hz
        if (f < 2500) db += 5 * cos(2 * M_PI * f / 140) * (1 - f / 2500);              // harmonics of a ~140 Hz voice
        db += 4 * exp(-pow(log2(f / 3200), 2) * 6);                                    // presence
        if (f > 7000) db -= 14 * log2(f / 7000);                                       // top end falls away
        db += 1.5 * sin(i * 1.7) * sin(i * 0.31);                                      // a little roughness
        _spec[i] = (float)db; _hold[i] = (float)(db + 4 + 2 * sin(i * 0.9));
    }
    [self.eq setNeedsDisplay:YES];
}
- (void)spectrum:(const mona_meters *)mm {
    static float buf[4096], re[2048], im[2048], mag[2048];
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    NSInteger src = [d integerForKey:@"eqRTA"], resp = [d integerForKey:@"eqResp"], speed = [d integerForKey:@"eqSpeed"];
    if (src == 2) return;
    const float *ring = src == 1 ? mm->ring_pre : mm->ring;
    uint32_t w = atomic_load_explicit(&((mona_meters *)mm)->ring_w, memory_order_acquire);
    for (uint32_t i = 0; i < 4096; i++) buf[i] = ring[(w - 4096 + i) % MM_RING] * _win[i];
    DSPSplitComplex sc = {re, im};
    vDSP_ctoz((const DSPComplex *)buf, 2, &sc, 1, 2048);
    vDSP_fft_zrip(_fft, &sc, 1, 12, FFT_FORWARD);
    vDSP_zvmags(&sc, 1, mag, 1, 2048);
    float rate = mm->rate > 0 ? mm->rate : 48000, norm = 20 * log10f(2048);
    for (int i = 0; i < 256; i++) {
        double f0 = 20 * pow(1000, i / 256.0), f1 = 20 * pow(1000, (i + 1) / 256.0);
        int b0 = MAX(1, (int)(f0 / rate * 4096)), b1 = MAX(b0, (int)(f1 / rate * 4096));
        float m = 0; int cnt = 0;
        for (int b = b0; b <= b1 && b < 2048; b++) { if (resp == 1) m += mag[b]; else m = fmaxf(m, mag[b]); cnt++; }
        if (resp == 1 && cnt) m /= cnt;
        float db = 10 * log10f(m + 1e-12f) - norm + 3 * log2f((float)(f0 / 1000));   // +3 dB/oct tilt
        float up = speed == 1 ? 0.25f : 0.6f, down = speed == 1 ? 0.3f : 0.9f;
        _spec[i] = db > _spec[i] ? _spec[i] + up * (db - _spec[i]) : fmaxf(db, _spec[i] - down);
        double tnow = CACurrentMediaTime();                                  // peak hold: 2 s, then falls slowly
        if (_spec[i] >= _hold[i]) { _hold[i] = _spec[i]; _holdT[i] = (float)fmod(tnow, 100000); }
        else if (fmod(tnow, 100000) - _holdT[i] > 2) _hold[i] -= 0.15f;
    }
    [self.eq setNeedsDisplay:YES];
}

- (void)showTarget:(NSString *)t {
    if (!self.window) [self build];
    [self reload];
    self.target = t.length ? t : @"voice";
    [self layout];
    [self fillTargets];
    [self pick:self.target];
    if (NSApp.activationPolicy == NSApplicationActivationPolicyAccessory) {
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];   // Dock icon + ⌘Tab while open
        if (!NSApp.mainMenu.numberOfItems) {
            NSMenu *bar = [NSMenu new];
            NSMenuItem *ai = [bar addItemWithTitle:@"Mona" action:nil keyEquivalent:@""];
            NSMenu *am = [[NSMenu alloc] initWithTitle:@"Mona"];
            [am addItemWithTitle:SS(@"Закрыть окно", @"Close window") action:@selector(performClose:) keyEquivalent:@"w"];
            ai.submenu = am; NSApp.mainMenu = bar;
        }
    }
    if (@available(macOS 14.0, *)) {
        if (!self.link) {
            CADisplayLink *l = [self.window displayLinkWithTarget:self selector:@selector(tick:)];
            [l addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
            self.link = l;
        }
    } else if (!self.timer) {
        self.timer = [NSTimer timerWithTimeInterval:1 / 60.0 target:self selector:@selector(tick:) userInfo:nil repeats:YES];
        [[NSRunLoop mainRunLoop] addTimer:self.timer forMode:NSRunLoopCommonModes];
    }
    [NSApp activateIgnoringOtherApps:YES];
    [self.window makeKeyAndOrderFront:nil];
}
- (void)windowWillClose:(NSNotification *)n {
    (void)n;
    if ([self P]->eq_solo != 0) { [self P]->eq_solo = 0; _dirty = YES; }
    [self flush];
    [self.timer invalidate]; self.timer = nil;
    if (@available(macOS 14.0, *)) { [(CADisplayLink *)self.link invalidate]; self.link = nil; }
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!mona_scope_visible() && getenv("MONA_SETTINGS_STANDALONE") == NULL)
            [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    });
}
@end

static MonaSettings *gSettings;
bool mona_settings_visible(void) { return gSettings && gSettings.window.visible; }
void mona_close_settings(void) { if (mona_settings_visible()) [gSettings.window performClose:nil]; }
void mona_show_settings(const char *target) {
    if (!gSettings) gSettings = [MonaSettings new];
    [gSettings showTarget:[NSString stringWithUTF8String:target ?: "voice"]];
}

// "mona settings [target]": the window on its own (tests; no menu bar item).
int mona_settings_main(const char *target) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        setenv("MONA_SETTINGS_STANDALONE", "1", 1);
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        NSString *ip = [[NSBundle mainBundle] pathForResource:@"Mona" ofType:@"icns"];
        NSImage *icon = ip ? [[NSImage alloc] initWithContentsOfFile:ip] : nil;
        if (icon) NSApp.applicationIconImage = icon;
        mona_ui_poll();
        mona_show_settings(target);
        if (getenv("MONA_BENCH")) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [gSettings bench]; [NSApp terminate:nil];
        });
        if (getenv("MONA_LAYOUTCHECK")) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            exit([gSettings layoutCheck] ? 0 : 1);
        });
        if (getenv("MONA_SELFTEST")) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            exit([gSettings selfTest] ? 0 : 1);
        });
        if (getenv("MONA_SNAPSHOT_DEMO") || getenv("MONA_SNAPSHOT_COMPDEMO")) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            gSettings.transfer.frozen = YES; [gSettings.transfer demoFill]; gDemoSignal = YES;
        });
        const char *hov = getenv("MONA_SNAPSHOT_HOVER");      // tests: show one knob as if the mouse were over it
        if (hov) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            for (MKKnob *k in gSettings.knobs) if ([k.key isEqual:[NSString stringWithUTF8String:hov]] && !k.hidden && k.window) { [k forceHover]; break; }
        });
        const char *shot = getenv("MONA_SNAPSHOT");          // tests: render the window to a PNG and quit
        const char *ssz = getenv("MONA_SNAPSHOT_SIZE");       // tests: window size, e.g. 2514x1355
        if (shot && ssz) { int w = 0, h = 0; if (sscanf(ssz, "%dx%d", &w, &h) == 2) [gSettings.window setContentSize:NSMakeSize(w, h)]; }
        if (shot) {
            NSString *path = [NSString stringWithUTF8String:shot];
            if (getenv("MONA_SNAPSHOT_PLUG")) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                chain_entry *e = [gSettings E];
                if (e->nplug) [gSettings openPlug:e->plug[0]];
            });
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                for (MKPlugEditor *ed in gSettings.editors.allValues) {
                    NSView *pv = ed.window.contentView.superview ?: ed.window.contentView;
                    NSBitmapImageRep *pr = [pv bitmapImageRepForCachingDisplayInRect:pv.bounds];
                    [pv cacheDisplayInRect:pv.bounds toBitmapImageRep:pr];
                    (void)pr;
                    NSTask *t = [NSTask launchedTaskWithLaunchPath:@"/usr/sbin/screencapture"   // this window only (GPU-drawn editors)
                        arguments:@[[NSString stringWithFormat:@"-l%ld", (long)ed.window.windowNumber], @"-o", @"-x", [path stringByAppendingString:@"-plug.png"]]];
                    [t waitUntilExit];
                }
                NSView *v = gSettings.window.contentView.superview ?: gSettings.window.contentView;
                NSBitmapImageRep *rep = [v bitmapImageRepForCachingDisplayInRect:v.bounds];
                const char *sc = getenv("MONA_SNAPSHOT_SCALE");       // 2 = Retina-size close-up
                if (sc && atof(sc) > 1) {
                    double k = atof(sc);
                    rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:(NSInteger)(v.bounds.size.width * k) pixelsHigh:(NSInteger)(v.bounds.size.height * k)
                        bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
                    rep.size = v.bounds.size;
                }
                [v cacheDisplayInRect:v.bounds toBitmapImageRep:rep];
                [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path atomically:YES];
                [NSApp terminate:nil];
            });
        }
        [[NSNotificationCenter defaultCenter] addObserverForName:NSWindowWillCloseNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
            if (n.object == gSettings.window) dispatch_async(dispatch_get_main_queue(), ^{ [NSApp terminate:nil]; });
        }];
        [NSApp run];
    }
    return 0;
}
