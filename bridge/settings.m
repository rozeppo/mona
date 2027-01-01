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
#import "update.h"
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
// Text whose capitals are centred on the line y = mid (flipped views): the line box has the descenders' room under
// the letters, so "box middle = mid" put every label a point high. Returns the size like Text.
static CGFloat CapTop(NSFont *f, CGFloat mid) { return mid - f.ascender + f.capHeight / 2; }
static NSSize TextMid(NSString *t, CGFloat x, CGFloat mid, NSFont *f, NSColor *c, int align, CGFloat kern) {
    return Text(t, NSMakePoint(x, CapTop(f, mid)), f, c, align, kern);
}
// A × drawn as two strokes, centred on (x, y): a font's "×" sits on its math axis, not in the middle.
static void Cross(CGFloat x, CGFloat y, CGFloat r, CGFloat w, NSColor *c) {
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p moveToPoint:NSMakePoint(x - r, y - r)]; [p lineToPoint:NSMakePoint(x + r, y + r)];
    [p moveToPoint:NSMakePoint(x - r, y + r)]; [p lineToPoint:NSMakePoint(x + r, y - r)];
    p.lineWidth = w; p.lineCapStyle = NSLineCapStyleRound; [c setStroke]; [p stroke];
}
// A ▾ drawn as a small filled triangle, centred on (x, y).
static void DownMark(CGFloat x, CGFloat y, CGFloat w, NSColor *c) {
    NSBezierPath *p = [NSBezierPath bezierPath]; CGFloat h = w * 0.6;
    [p moveToPoint:NSMakePoint(x - w / 2, y - h / 2)]; [p lineToPoint:NSMakePoint(x + w / 2, y - h / 2)]; [p lineToPoint:NSMakePoint(x, y + h / 2)]; [p closePath];
    [c setFill]; [p fill];
}
// A › drawn as a stroke, centred on (x, y).
static void Chevron(CGFloat x, CGFloat y, CGFloat r, CGFloat w, NSColor *c) {
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p moveToPoint:NSMakePoint(x - r / 2, y - r)]; [p lineToPoint:NSMakePoint(x + r / 2, y)]; [p lineToPoint:NSMakePoint(x - r / 2, y + r)];
    p.lineWidth = w; p.lineCapStyle = NSLineCapStyleRound; p.lineJoinStyle = NSLineJoinStyleRound; [c setStroke]; [p stroke];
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

enum { kKeyA = 0, kKeyZ = 6 };                      // key codes (kVK_ANSI_A / _Z): the same key in every keyboard layout
typedef enum { U_DB, U_HZ, U_MS, U_RATIO, U_Q, U_PCT, U_ST, U_BITS, U_PAN } Unit;
static BOOL gPanMS;                                 // the output pan works on mid / side: its values read M / S instead of L / R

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
    case U_PAN:   if (fabsf(v) < 0.005f) return gPanMS ? @"M/S" : @"C";
                  return [NSString stringWithFormat:@"%@ %.0f", v < 0 ? (gPanMS ? @"M" : @"L") : (gPanMS ? @"S" : @"R"), fabsf(v) * 100];
    }
    return @"";
}
static double NoteHz(NSString *t, BOOL *ok);
static float Parse(Unit u, NSString *t) {
    NSString *c = [[t stringByReplacingOccurrencesOfString:@"," withString:@"."] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    c = [c stringByReplacingOccurrencesOfString:@"−" withString:@"-"];
    if (u == U_HZ) { BOOL ok; double n = NoteHz(c, &ok); if (ok) return (float)n; }          // "A4", "C#2+13"
    if (u == U_DB && ([c hasSuffix:@"x"] || [c hasSuffix:@"х"])) {                           // "2x": twice as loud = +6 dB
        float m = (float)[[c substringToIndex:c.length - 1] doubleValue]; if (m > 0) return 20 * log10f(m);
    }
    float v = 0; NSScanner *sc = [NSScanner scannerWithString:c];
    if (u == U_PAN) sc.charactersToBeSkipped = [NSCharacterSet characterSetWithCharactersInString:@" LlRrMmSsCcЛлПп"];   // "L 30", "S 50"
    [sc scanFloat:&v];
    NSString *l = c.lowercaseString;
    BOOL kilo = [l containsString:@"к"] || [l containsString:@"k"];
    BOOL ms = [l containsString:@"мс"] || [l containsString:@"ms"];
    BOOL sec = (u == U_MS) && !ms && ([l hasSuffix:@"с"] || [l hasSuffix:@"s"]);
    if (u == U_HZ && kilo) v *= 1000;
    if (sec) v *= 1000;
    if (u == U_PCT) v /= 100;
    if (u == U_PAN) { v = fabsf(v) / 100; if ([l containsString:@"l"] || [l containsString:@"m"] || [l containsString:@"л"] || [l containsString:@"-"]) v = -v; }
    return v;
}
static BOOL LogScale(const chain_key *k, Unit u) { return (u == U_HZ || u == U_MS) && k->min > 0; }
// A range around 0 that is not symmetric (MAKEUP, DRIVE: −12…24) turns as studio gear does: 0 straight up, on
// the middle tick; the left half covers min…0, the right half 0…max.
static BOOL SplitScale(const chain_key *k, Unit u) { return !LogScale(k, u) && k->min < 0 && k->max > 0 && k->min != -k->max; }
static float FracOf(const chain_key *k, Unit u, float v) {
    float f = LogScale(k, u) ? logf(v / k->min) / logf(k->max / k->min)
            : SplitScale(k, u) ? (v < 0 ? 0.5f * (v - k->min) / -k->min : 0.5f + 0.5f * v / k->max)
            : (v - k->min) / (k->max - k->min);
    return fminf(fmaxf(f, 0), 1);
}
static float ValOf(const chain_key *k, Unit u, float f) {
    f = fminf(fmaxf(f, 0), 1);
    float v = LogScale(k, u) ? k->min * powf(k->max / k->min, f)
            : SplitScale(k, u) ? (f < 0.5f ? k->min * (1 - 2 * f) : k->max * (2 * f - 1))
            : k->min + (k->max - k->min) * f;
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
@property (nonatomic) float live;          // a live level on the scale (Threshold: the band's own signal, as in Pro-Q 3); NAN = none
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
    _key = k; _unit = u; _dia = d; _labels = labels; _live = NAN;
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
- (void)setFrameSize:(NSSize)s {                                         // a narrower frame (header knobs) keeps the name centred
    [super setFrameSize:s];
    NSRect t = _titleField.frame; t.size.width = s.width; _titleField.frame = t;
    if (_valueField.hidden) { NSRect v = _valueField.frame; v.size.width = s.width; _valueField.frame = v; }
}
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
- (void)setLive:(float)l {
    if (isnan(l) && isnan(_live)) return;
    if (!isnan(l) && !isnan(_live) && fabsf(l - _live) < 0.3f) return;
    _live = l; [self setNeedsDisplay:YES];
}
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
        if (!isnan(self.live)) {                                         // live level: a ring of small LEDs along the scale, as on hardware
            CGFloat rr = R + 2.5 + (self.dia >= 50 ? 7 : 4.5) + 3.2, d = self.dia >= 50 ? 3.2 : 2.6;
            float lf2 = FracOf(k, self.unit, fminf(fmaxf(self.live, k->min), k->max));
            int n = self.dia >= 50 ? 25 : 19;
            for (int i = 0; i < n; i++) {
                float tf = i / (float)(n - 1); double a = (225 - 270 * tf) * M_PI / 180;
                NSRect led = NSMakeRect(c.x + rr * cos(a) - d / 2, c.y + rr * sin(a) - d / 2, d, d);
                BOOL lit = lf2 > 0.001f && tf <= lf2 + 0.5f / (n - 1), past = tf > f + 0.001f;   // past the set value: warm
                uint32_t col = past ? 0xffa64d : 0x8fd16a;
                NSBezierPath *p = [NSBezierPath bezierPathWithOvalInRect:led];
                if (lit && !self.dim) {
                    CGContextSaveGState(g); CGContextSetShadowWithColor(g, CGSizeZero, 3, RGB(col, 0.9).CGColor);
                    [RGB(col, 1) setFill]; [p fill]; CGContextRestoreGState(g);
                    [[RGB(col, 1) blendedColorWithFraction:0.6 ofColor:NSColor.whiteColor] setFill];
                    [[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(led, d * 0.3, d * 0.3)] fill];   // hot centre
                } else {
                    [[RGB(col, 1) blendedColorWithFraction:lit ? 0.6 : 0.85 ofColor:NSColor.blackColor] setFill]; [p fill];   // dark lens
                    [RGB(0xffffff, 0.06) setStroke]; p.lineWidth = 0.4; [p stroke];
                }
            }
        }
        CGFloat rl = R + (self.dia >= 50 ? 10 : 8);                      // end values
        if (self.dia >= 34) {
        double a0 = 225 * M_PI / 180, a1 = -45 * M_PI / 180;
        Text(Short(self.unit, k->min, sym), NSMakePoint(c.x + rl * cos(a0) - 2, c.y + rl * sin(a0) - 9), lf, ink, 2, 0);
        Text(Short(self.unit, k->max, sym), NSMakePoint(c.x + rl * cos(a1) + 2, c.y + rl * sin(a1) - 9), lf, ink, 0, 0);
        if (bip && ![self valueShown]) {                                  // "−0+" where 0 really is (MAKEUP −12…24: 0 is left of the top)
            double a0 = (225 - 270 * FracOf(k, self.unit, 0)) * M_PI / 180; CGFloat rl = R + (self.dia >= 50 ? 12 : 8);
            Text(sym ? @"−0+" : @"0", NSMakePoint(c.x + rl * cos(a0), c.y + rl * sin(a0)), F(9, NSFontWeightSemibold), ink, 1, 0.5);
        }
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
    if (e.clickCount == 2 || (e.modifierFlags & (NSEventModifierFlagOption | NSEventModifierFlagCommand))) { [self commit:self.info->def]; return; }   // back to default: double-click, ⌥- or ⌘-click (Pro-Q 3)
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
@property BOOL scale;               // a printed dB scale under the LEDs, as on a mixing desk (the bottom 10 pt of the view)
@end
// With a printed scale each LED is 1 dB, as on a desk: it lights once the level reaches its number, and the
// numbers every 6 dB (36 30 24 18 12 6 0) are six LEDs apart, so the level is counted off the nearest number
// (-20 = two past 24). +3 (clip) above; below -36 is quiet and lights nothing.
static const float kCell[] = {-36, -35, -34, -33, -32, -31, -30, -29, -28, -27, -26, -25, -24, -23, -22, -21, -20, -19, -18, -17, -16, -15, -14, -13, -12, -11, -10, -9, -8, -7, -6, -5, -4, -3, -2, -1, 0, 3};
enum { kCells = sizeof kCell / sizeof kCell[0] };
static uint32_t MeterColor(float db) { return db >= -0.01f ? 0xe0735a : db >= -6.01f ? 0xe9c46a : 0x93b56f; }   // red at 0 and over, yellow from -6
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
    if (self.scale && !self.vertical) {                      // printed scale: ticks and numbers under the LED row (y up: LEDs on top)
        CGFloat sh = 14; NSRect leds = NSMakeRect(0, sh, b.size.width, b.size.height - sh);
        NSFont *sf = [NSFont monospacedDigitSystemFontOfSize:8.5 weight:NSFontWeightSemibold];
        CGFloat len = leds.size.width - 6, seg = (len - (kCells - 1) * 1.0) / kCells;
        CGFloat lastL = 1e9;                                          // left edge of the number drawn last (right to left)
        for (int k = kCells - 1; k >= 0; k--) {                      // a division under every LED, its number under the main ones
            float db = kCell[k]; CGFloat x = round(3 + k * (seg + 1.0) + seg / 2) + 0.5;
            BOOL main = db <= 0 && fmodf(-db, 6) == 0;
            BOOL hot = db >= 0; uint32_t c = hot ? 0xe0735a : 0xc9c2b2;       // cream; red where the LEDs turn red (0 and over)
            if (!main) { [RGB(c, hot ? 0.45 : 0.3) setFill]; NSRectFill(NSMakeRect(x - 0.5, sh - 2, 1, 1.5)); continue; }
            [RGB(c, hot ? 0.75 : 0.55) setFill]; NSRectFill(NSMakeRect(x - 0.5, sh - 3.5, 1, 3.5));
            NSString *t = db == 0 ? @"0" : [NSString stringWithFormat:@"%d", (int)-db];
            NSDictionary *at = @{NSFontAttributeName: sf, NSForegroundColorAttributeName: RGB(c, hot ? 0.95 : 0.85)};
            NSSize ts = [t sizeWithAttributes:at];
            CGFloat tx = MIN(MAX(x - ts.width / 2, 0), b.size.width - ts.width);
            if (tx + ts.width > lastL - 2) continue;               // a very narrow meter: leave the number out, never overlap
            [t drawAtPoint:NSMakePoint(tx, sh - 4 - ts.height + 2) withAttributes:at];
            lastL = tx;
        }
        CGContextTranslateCTM(NSGraphicsContext.currentContext.CGContext, 0, sh);   // the LED drawing below works from (0, 0)
        b = NSMakeRect(0, 0, leds.size.width, leds.size.height);
    }
    NSBezierPath *slot = [NSBezierPath bezierPathWithRoundedRect:b xRadius:3 yRadius:3];
    [RGB(0x0a0b0c, 1) setFill]; [slot fill];
    [RGB(0xffffff, 0.05) setStroke]; slot.lineWidth = 0.8; [slot stroke];
    CGFloat len = (self.vertical ? b.size.height : b.size.width) - 6, th = (self.vertical ? b.size.width : b.size.height) - 6;
    BOOL desk = self.scale && !self.vertical && !self.gr;
    CGFloat gap = desk ? 1.0 : 1.5;
    int n = desk ? kCells : MAX(4, (int)floor((len + 1.5) / 4.5)); CGFloat seg = (len - (n - 1) * gap) / n;
    float span = self.gr ? self.hi : self.hi - self.lo, step = span / n;
    int peakCell = -1; if (desk && _peak > kCell[0] - 1) for (int k = 0; k < kCells; k++) if (_peak >= kCell[k] - 0.05f) peakCell = k;
    CGContextRef g = NSGraphicsContext.currentContext.CGContext;
    for (int i = 0; i < n; i++) {
        BOOL lit; uint32_t c;
        if (self.gr) { float db = (i + 0.5f) * step; lit = self.value >= db; c = 0xf2a85a; }
        else {
            if (desk) { lit = self.value >= kCell[i] - 0.05f || i == peakCell; c = MeterColor(kCell[i]); }
            else {
                float db = self.lo + (i + 1) * step;
                lit = self.value >= db - step * 0.5f || (fabsf(_peak - db) < step * 0.5f && _peak > self.lo + step);
                c = MeterColor(db);
            }
        }
        CGFloat pos = 3 + i * (seg + gap);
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


// ---- EQ display, laid out like FabFilter Pro-Q 3: 24 bands of nine shapes on a zoomable 5 Hz – 30 kHz
// scale, plus the old high-pass and low-pass (kept for older settings and the presets).
// Index: 0..23 bands, EQ_HP high-pass, EQ_LP low-pass.
#define EQ_HP CHAIN_BANDS
#define EQ_LP (CHAIN_BANDS + 1)
#define EQ_NODES (CHAIN_BANDS + 2)
#define EQ_F0 5.0
#define EQ_F1 30000.0
static inline double SpecF(double t) { return EQ_F0 * pow(EQ_F1 / EQ_F0, t); }   // analyser points: 0 … 1 across the whole display, 5 Hz – 30 kHz
static NSColor *BandColor(int i) {
    if (i < 0 || i >= CHAIN_BANDS) return RGB(0xdcd8cc, 1);
    static const uint32_t c[] = {0xe38b5b, 0xc9c35c, 0x5fbcaa, 0x6aa2e3, 0xa088e3, 0xe0708f};
    if (i < 6) return RGB(c[i], 1);
    NSColor *h = [NSColor colorWithCalibratedHue:fmod(0.03 + i * 0.381966, 1.0) saturation:0.5 brightness:0.9 alpha:1];
    return [h colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
}
static NSString *BandKey(int i, NSString *field) {
    if (i == EQ_HP) return [@"hpf." stringByAppendingString:field];
    if (i == EQ_LP) return [@"lpf." stringByAppendingString:field];
    return [NSString stringWithFormat:@"eq%d.%@", i + 1, field];
}
static float BandOn(const chain_params *p, int i) { return i == EQ_HP ? p->hpf_on : i == EQ_LP ? p->lpf_on : p->eq_on[i]; }   // in use (on the display)
static BOOL BandAct(const chain_params *p, int i) { return BandOn(p, i) > 0.5f && (i >= CHAIN_BANDS || p->eq_act[i] > 0.5f); }   // in use and not bypassed
static NSString *ActKey(int i) { return BandKey(i, i < CHAIN_BANDS ? @"act" : @"on"); }
static int BandShape(const chain_params *p, int i) { return i == EQ_HP ? EQ_LOWCUT : i == EQ_LP ? EQ_HIGHCUT : (int)(p->eq_type[i] + 0.5f); }
static float BandHz(const chain_params *p, int i) { return i == EQ_HP ? p->hpf_hz : i == EQ_LP ? p->lpf_hz : p->eq_hz[i]; }
static float BandSlope(const chain_params *p, int i) { return i == EQ_HP ? p->hpf_slope : i == EQ_LP ? p->lpf_slope : p->eq_slope[i]; }
static BOOL BandDyn(const chain_params *p, int i) { return i < CHAIN_BANDS && p->eq_range[i] != 0 && chain_can_dyn(BandShape(p, i)); }
static NSString *ShapeName(int t) {
    NSArray *n = @[SS(@"Колокол", @"Bell"), SS(@"Полка снизу", @"Low shelf"), SS(@"Полка сверху", @"High shelf"), SS(@"Срез снизу", @"Low cut"),
                   SS(@"Срез сверху", @"High cut"), SS(@"Режекция", @"Notch"), SS(@"Полоса", @"Band pass"), SS(@"Наклон-полка", @"Tilt shelf"), SS(@"Ровный наклон", @"Flat tilt")];
    return t >= 0 && t < (int)n.count ? n[t] : @"";
}
// Order of the shapes as Pro-Q lists them (and cycles them with ⌘⌥-click).
static const int kShapeOrder[EQ_TYPES] = {EQ_BELL, EQ_LOWSHELF, EQ_LOWCUT, EQ_HIGHSHELF, EQ_HIGHCUT, EQ_NOTCH, EQ_BANDPASS, EQ_TILT, EQ_FLATTILT};
static const float kSlopes[] = {6, 12, 18, 24, 30, 36, 48, 72, 96, EQ_BRICKWALL};
#define N_SLOPES (int)(sizeof kSlopes / sizeof *kSlopes)
static NSString *SlopeName(float s) { return s >= EQ_BRICKWALL ? SS(@"Стена", @"Brickwall") : [NSString stringWithFormat:@"%g dB/oct", s]; }

// Musical notes: "A4" = 440 Hz, cents after the note ("C#2+13").
static NSString *NoteName(double hz) {
    static NSString *names[] = {@"C", @"C#", @"D", @"D#", @"E", @"F", @"F#", @"G", @"G#", @"A", @"A#", @"B"};
    double n = 69 + 12 * log2(hz / 440); long k = lround(n); int ct = (int)lround((n - k) * 100);
    NSString *s = [NSString stringWithFormat:@"%@%ld", names[((k % 12) + 12) % 12], (long)floor(k / 12.0) - 1];
    return ct ? [s stringByAppendingFormat:@"%+d", ct] : s;
}
static double NoteHz(NSString *t, BOOL *ok) {
    *ok = NO;
    NSString *s = [t stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (s.length < 2) return 0;
    unichar c = [s.uppercaseString characterAtIndex:0];
    static const int base[] = {9, 11, 0, 2, 4, 5, 7};                   // A B C D E F G
    if (c < 'A' || c > 'G') return 0;
    int semi = base[c - 'A'], i = 1;
    if (i < (int)s.length && [s characterAtIndex:i] == '#') { semi++; i++; }
    else if (i < (int)s.length && [s characterAtIndex:i] == 'b') { semi--; i++; }
    NSScanner *sc = [NSScanner scannerWithString:[s substringFromIndex:i]];
    int oct; if (![sc scanInt:&oct]) return 0;
    int cents = 0; [sc scanInt:&cents];
    if (!sc.isAtEnd) return 0;
    *ok = YES;
    return 440 * pow(2, ((oct + 1) * 12 + semi - 69 + cents / 100.0) / 12);
}
static double QuantNote(double hz) { return 440 * pow(2, round(12 * log2(hz / 440)) / 12); }

// Little pictures of the shapes (band card, value display, menus).
static void ShapeIcon(int t, NSRect r, NSColor *c) {
    NSBezierPath *p = [NSBezierPath bezierPath];
    CGFloat x0 = NSMinX(r) + 2, x1 = NSMaxX(r) - 2, lo = NSMinY(r) + 2, hi = NSMaxY(r) - 2, m = NSMidX(r), y = NSMidY(r);
    switch (t) {
    case EQ_LOWSHELF: [p moveToPoint:NSMakePoint(x0, hi)]; [p curveToPoint:NSMakePoint(x1, y) controlPoint1:NSMakePoint(m, hi) controlPoint2:NSMakePoint(m - 2, y)]; break;
    case EQ_HIGHSHELF: [p moveToPoint:NSMakePoint(x0, y)]; [p curveToPoint:NSMakePoint(x1, hi) controlPoint1:NSMakePoint(m + 2, y) controlPoint2:NSMakePoint(m, hi)]; break;
    case EQ_LOWCUT: [p moveToPoint:NSMakePoint(x0 + 2, lo)]; [p curveToPoint:NSMakePoint(x1, y + 2) controlPoint1:NSMakePoint(m - 2, y + 3) controlPoint2:NSMakePoint(m, y + 2)]; break;
    case EQ_HIGHCUT: [p moveToPoint:NSMakePoint(x0, y + 2)]; [p curveToPoint:NSMakePoint(x1 - 2, lo) controlPoint1:NSMakePoint(m, y + 2) controlPoint2:NSMakePoint(m + 2, y + 3)]; break;
    case EQ_NOTCH: [p moveToPoint:NSMakePoint(x0, hi - 2)]; [p lineToPoint:NSMakePoint(m - 3, hi - 2)]; [p curveToPoint:NSMakePoint(m, lo) controlPoint1:NSMakePoint(m - 1, hi - 2) controlPoint2:NSMakePoint(m - 0.5, lo)];
                   [p curveToPoint:NSMakePoint(m + 3, hi - 2) controlPoint1:NSMakePoint(m + 0.5, lo) controlPoint2:NSMakePoint(m + 1, hi - 2)]; [p lineToPoint:NSMakePoint(x1, hi - 2)]; break;
    case EQ_BANDPASS: [p moveToPoint:NSMakePoint(x0, lo)]; [p curveToPoint:NSMakePoint(m, hi) controlPoint1:NSMakePoint(m - 2, lo) controlPoint2:NSMakePoint(m - 3, hi)];
                      [p curveToPoint:NSMakePoint(x1, lo) controlPoint1:NSMakePoint(m + 3, hi) controlPoint2:NSMakePoint(m + 2, lo)]; break;
    case EQ_TILT: [p moveToPoint:NSMakePoint(x0, lo + 1)]; [p curveToPoint:NSMakePoint(x1, hi - 1) controlPoint1:NSMakePoint(m + 1, lo + 1) controlPoint2:NSMakePoint(m - 1, hi - 1)]; break;
    case EQ_FLATTILT: [p moveToPoint:NSMakePoint(x0, lo + 1)]; [p lineToPoint:NSMakePoint(x1, hi - 1)]; break;
    default: [p moveToPoint:NSMakePoint(x0, lo + 1)]; [p curveToPoint:NSMakePoint(m, hi) controlPoint1:NSMakePoint(m - 3, lo + 1) controlPoint2:NSMakePoint(m - 3, hi)];
             [p curveToPoint:NSMakePoint(x1, lo + 1) controlPoint1:NSMakePoint(m + 3, hi) controlPoint2:NSMakePoint(m + 3, lo + 1)];
    }
    [c setStroke]; p.lineWidth = 1.5; p.lineCapStyle = NSLineCapStyleRound; p.lineJoinStyle = NSLineJoinStyleRound; [p stroke];
}
// What a shape with a slope really does, worked out by the engine itself: a bell / shelf / tilt at +9 dB around 1 kHz,
// a cut or notch as it is, over 20 Hz – 20 kHz on a ±15 dB scale. For the shape and slope menus, as in Pro-Q 3.
static NSImage *ResponseImage(int t, float slope) {
    static NSMutableDictionary *cache; if (!cache) cache = [NSMutableDictionary dictionary];
    NSNumber *key = @(t * 1000 + (int)slope);
    if (cache[key]) return cache[key];
    chain_bandf f; chain_band_design(&f, 96000, t, t == EQ_LOWCUT ? 300 : t == EQ_HIGHCUT ? 3000 : 1000, t == EQ_NOTCH ? 2 : 1, chain_has_gain(t) ? 9 : 0, slope, false, false);
    NSImage *img = [NSImage imageWithSize:NSMakeSize(46, 20) flipped:NO drawingHandler:^BOOL(NSRect r) {
        NSRect a = NSInsetRect(r, 1, 1);
        [[NSColor.labelColor colorWithAlphaComponent:0.12] setFill]; [[NSBezierPath bezierPathWithRoundedRect:a xRadius:3 yRadius:3] fill];
        [[NSColor.labelColor colorWithAlphaComponent:0.25] setFill]; NSRectFillUsingOperation(NSMakeRect(a.origin.x + 2, NSMidY(a), a.size.width - 4, 0.5), NSCompositingOperationSourceOver);
        NSBezierPath *c = [NSBezierPath bezierPath];
        for (int i = 0; i <= 60; i++) {
            double hz = 20 * pow(1000, i / 60.0), db = 20 * log10(chain_bandf_mag(&f, 2 * M_PI * hz / 96000) + 1e-9);
            NSPoint q = NSMakePoint(a.origin.x + 2 + (a.size.width - 4) * i / 60, NSMidY(a) + fmax(fmin(db, 15), -15) / 15 * (a.size.height / 2 - 2));
            if (i) [c lineToPoint:q]; else [c moveToPoint:q];
        }
        [RGB(0xe8c873, 1) setStroke]; c.lineWidth = 1.4; c.lineJoinStyle = NSLineJoinStyleRound; [c stroke];
        return YES;
    }];
    cache[key] = img;
    return img;
}
// A menu item's picture, kept visible: since macOS 27 menus hide item images unless asked not to (NSMenuItem.h).
static void MenuImage(NSMenuItem *it, NSImage *img) {
    it.image = img;
    // Set by name: GitHub's build machines have an older SDK without this property, and the build must still compile.
    if ([it respondsToSelector:NSSelectorFromString(@"setPreferredImageVisibility:")]) [it setValue:@1 forKey:@"preferredImageVisibility"];   // 1 = Visible
}
static BOOL MenuImageHidden(NSMenuItem *it) {
    return [it respondsToSelector:NSSelectorFromString(@"preferredImageVisibility")] && [[it valueForKey:@"preferredImageVisibility"] integerValue] != 1;
}
static NSImage *ShapeImage(int t) {
    return [NSImage imageWithSize:NSMakeSize(20, 12) flipped:NO drawingHandler:^BOOL(NSRect r) { ShapeIcon(t, r, NSColor.labelColor); return YES; }];
}
// Response of a designed band at one frequency, with cos/sin of w and 2w worked out once.
static double BandMagCS(const chain_bandf *f, double c1, double s1, double c2, double s2) {
    double r = 1, i = 0;
    for (int k = 0; k < f->n; k++) {
        const fx_biquad *b = &f->s[k];
        double nr = b->b0 + b->b1 * c1 + b->b2 * c2, ni = -(b->b1 * s1 + b->b2 * s2);
        double dr = 1 + b->a1 * c1 + b->a2 * c2, di = -(b->a1 * s1 + b->a2 * s2), d = dr * dr + di * di;
        double hr = (nr * dr + ni * di) / d, hi = (ni * dr - nr * di) / d, t = r * hr - i * hi;
        i = r * hi + i * hr; r = t;
    }
    if (f->par) { r = 1 + (f->A - 1) * r; i = (f->A - 1) * i; }
    return sqrt(r * r + i * i) * fabs(f->g);
}

@interface MKEQ : MKScreen <NSTextFieldDelegate>
@property (nonatomic) int sel;                                   // the band the card shows; -1: none, the card is away
@property (readonly) NSMutableIndexSet *picked;                  // every selected band (sel among them)
@property float *spec, *pre, *hold, *ext; @property int specN;   // analyser: post, pre, peak hold, external (dB, 256 log points over 5 Hz – 30 kHz, see SpecF)
@property BOOL showSpec, showPre, showHold, showExt, collide, grabOn, piano, stereo, freeze;
@property BOOL fixedRange, noBox, noHoverHz;  // display options, as in Pro-Q 3: no auto-adjust range, no parameter display, no frequency under the mouse
@property float anaRange;            // analyser range: 60 / 90 / 120 dB
@property (copy) NSString *extName;
@property float *dyn;                // live dynamic gain change per band (dB), from the meters
@property (nonatomic) float range;   // chosen display range, dB each way (3 / 6 / 12 / 30)
@property (readonly) BOOL grabbing;  // Spectrum Grab is on: the analyser stands still
@property (copy) void (^selChanged)(int i);
@property (copy) void (^moved)(void);                            // a node moved: the band panel follows
@property (copy) void (^rangeChanged)(float r);
@property (copy) void (^group)(void (^)(void));                  // several keys as one undo step
@property (copy) void (^solo)(int band, BOOL on);
@property (copy) void (^anaMenu)(NSMenu *m);                     // the window adds the analyser items to the background menu
@property (copy) void (^pianoChanged)(BOOL on);
@property float *match; @property (copy) NSString *matchInfo;     // EQ Match: the difference to make up (dB, analyser bins)

- (NSRect)plot;
- (NSPoint)node:(int)i p:(chain_params *)p;
- (float)shownRange:(chain_params *)p;
- (double)hzOf:(CGFloat)x;
- (CGFloat)xOf:(double)hz;
- (CGFloat)yOf:(double)db;
- (void)resetZoom;
- (void)zoomTo:(double)f0 :(double)f1;
- (double)zoomLo; - (double)zoomHi;
- (int)createAt:(NSPoint)pt dynamic:(BOOL)dyn;                   // a new band where a double-click at pt would make it
- (int)shapeAt:(NSPoint)pt;
- (void)soloEdges:(int)b p:(chain_params *)p lo:(double *)lo hi:(double *)hi;
- (int)hitRangeBar:(NSPoint)pt;
- (int)dragMode;
- (BOOL)inBox:(NSPoint)pt;                                       // over the parameter display, its tent or its dot
- (void)deleteBands:(NSIndexSet *)s;
- (BOOL)enter:(NSString *)t field:(int)f band:(int)b;            // text entry: 0 frequency, 1 gain, 2 Q
- (int)neighbour:(int)i dir:(int)d;                              // the next band on the display, left or right
- (void)selectSet:(NSIndexSet *)s;
- (NSArray<NSNumber *> *)peaks;                                  // Spectrum Grab: bins of the main peaks
- (int)grabPeak:(int)bin;                                        // a bell on that peak
- (void)setGrab:(BOOL)on;
- (void)openEntry:(int)b field:(int)f;
@property (readonly) NSTextField *entry;
- (NSRect)boxButton:(int)k;
- (int)splitBands:(NSIndexSet *)set;                              // L / R (or M / S) copies of each band; returns how many were split                                      // tests: bypass, shape, solo, delete, menu of the value display
@end

@implementation MKEQ {
    int _clickBand, _clickMods, _drag, _hover, _boxBand, _mode, _axis, _rangeBand, _soloBand, _pianoBand, _entryBand, _entryField;
    NSTrackingArea *_ta; NSPoint _soloPt, _mouse, _down, _virt, _last, _press; BOOL _inside, _dragMoved, _permGrab, _newBand, _grabHover, _dynNew;
    NSRect _rangeHit, _boxRect, _btn[5], _field[3], _rubber, _stripRect, _stripBtn[EQ_TYPES];
    int _strip;                                                          // band whose shape strip is open, -1 none
    NSBezierPath *_tent;               // the parameter display's tent down to its dot: the mouse there keeps the box and holds the band
    double _f0, _f1, _zoomHz, _z0, _z1; float _rCache;
    double _pt[EQ_PLACES][241]; BOOL _ph[EQ_PLACES];   // EQ_PTS + 1 points: per-channel result curves (L, R, M, S), which are in use               // per-channel result curves (L, R, M, S) and which are in use
    float _hz0[EQ_NODES], _db0[EQ_NODES], _q0[EQ_NODES], _rg0[EQ_NODES], _solo0;
    float _dragR;                      // the range while the mouse is down: it may open up, never close, so the mouse keeps meaning the same dB
    NSTextField *_entry;
}
- (instancetype)initWithFrame:(NSRect)f {
    if ((self = [super initWithFrame:f])) {
        _sel = -1; _drag = -1; _hover = -1; _boxBand = -1; _strip = -1; _range = 12; _f0 = EQ_F0; _f1 = EQ_F1; _picked = [NSMutableIndexSet indexSet];
        _anaRange = 90; _grabOn = YES; _rangeBand = -1; _clickBand = -1; _soloBand = -1; _pianoBand = -1; _entryBand = -1;
    }
    return self;
}
- (BOOL)acceptsFirstResponder { return YES; }
- (NSTextField *)entry { return _entry; }
- (NSRect)boxButton:(int)k { return k >= 0 && k < 5 ? _btn[k] : NSZeroRect; }
- (int)dragMode { return _mode; }
- (NSRect)stripButton:(int)k { return _strip >= 0 && k >= 0 && k < EQ_TYPES ? _stripBtn[k] : NSZeroRect; }
- (int)stripBand { return _strip; }
- (chain_params *)P { return self.params ? self.params() : NULL; }
- (void)setSel:(int)s {
    _sel = s;
    if (s < 0) [_picked removeAllIndexes];
    else if (![_picked containsIndex:(NSUInteger)s]) { [_picked removeAllIndexes]; [_picked addIndex:(NSUInteger)s]; }
    [self setNeedsDisplay:YES];
}
- (void)setRange:(float)r { _range = r; [self setNeedsDisplay:YES]; }
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_ta) [self removeTrackingArea:_ta];
    _ta = [[NSTrackingArea alloc] initWithRect:self.bounds options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow owner:self userInfo:nil];
    [self addTrackingArea:_ta];
}
- (CGFloat)stripH { return self.piano ? 30 : 20; }
- (NSRect)plot { NSRect b = self.bounds; CGFloat s = [self stripH]; return NSMakeRect(10, s, b.size.width - 20, b.size.height - s - 10); }   // the same margin on both sides; the scales lie over the display, as in Pro-Q 3
- (double)zoomLo { return _f0; }
- (double)zoomHi { return _f1; }
- (CGFloat)xOf:(double)hz { NSRect p = self.plot; return p.origin.x + log(hz / _f0) / log(_f1 / _f0) * p.size.width; }
- (double)hzOf:(CGFloat)x { NSRect p = self.plot; return _f0 * pow(_f1 / _f0, (x - p.origin.x) / p.size.width); }
- (void)zoomTo:(double)a :(double)b {
    double span = fmin(fmax(log(b / a), log(2)), log(EQ_F1 / EQ_F0));
    double c = sqrt(a * b); a = c / exp(span / 2); b = c * exp(span / 2);
    if (a < EQ_F0) { b *= EQ_F0 / a; a = EQ_F0; }
    if (b > EQ_F1) { a *= EQ_F1 / b; b = EQ_F1; }
    _f0 = fmax(a, EQ_F0); _f1 = fmin(b, EQ_F1);
    if (self.moved) self.moved();
    [self setNeedsDisplay:YES];
}
- (void)resetZoom { [self zoomTo:EQ_F0 :EQ_F1]; }
static const float kRanges[] = {3, 6, 12, 30};
// The range shown: the chosen one, opened up to the next step when a band (or its dynamic reach) goes past it.
- (float)shownRange:(chain_params *)p {
    float need = 0;
    if (p) {
        float sc = p->eq_scale / 100;
        for (int b = 0; b < CHAIN_BANDS; b++) if (p->eq_on[b] > 0.5f && chain_has_gain(BandShape(p, b)))
            need = fmaxf(need, fmaxf(fabsf(p->eq_db[b]), BandDyn(p, b) ? fabsf(p->eq_db[b] + p->eq_range[b]) : 0) * sc);
        chain_bandf f[CHAIN_BANDS]; int n = 0;                           // bands add up where they overlap: the summed curve counts
        for (int b = 0; b < CHAIN_BANDS; b++) if (p->eq_on[b] > 0.5f && chain_has_gain(BandShape(p, b))) [self design:p node:b live:NO into:&f[n++]];
        for (int i = 0; n && i <= 80; i++) {
            double w = 2 * M_PI * fmin(SpecF(i / 80.0), 23900) / 48000, t = 0, c1 = cos(w), s1 = sin(w), c2 = cos(2 * w), s2 = sin(2 * w);   // the whole display, 5 Hz – 30 kHz
            for (int k = 0; k < n; k++) t += 20 * log10(BandMagCS(&f[k], c1, s1, c2, s2) + 1e-12);
            need = fmaxf(need, (float)fabs(t));
        }
    }
    float r = self.range > 0 ? self.range : 12;
    if (self.fixedRange) return r;
    if (_dragR > r) r = _dragR;
    for (int i = 0; i < 4 && need > r * 0.97f; i++) if (kRanges[i] > r) r = kRanges[i];
    return r;
}
- (float)curRange { return _rCache > 0 ? _rCache : [self shownRange:[self P]]; }   // worked out once per frame while drawing
- (CGFloat)yOf:(double)db { NSRect a = self.plot; return NSMidY(a) + db / ([self curRange] * 1.15) * a.size.height / 2; }
- (double)dbOf:(CGFloat)y { NSRect a = self.plot; return (y - NSMidY(a)) / (a.size.height / 2) * [self curRange] * 1.15; }
- (CGFloat)specY:(float)db { NSRect pl = self.plot; float v = fminf(fmaxf((db + self.anaRange) / self.anaRange, 0), 1); return pl.origin.y + v * pl.size.height * 0.94; }
- (double)specHz:(int)i { return SpecF((i + 0.5) / (double)self.specN); }
- (float)liveDb:(int)i p:(chain_params *)p { return p->eq_db[i] + (self.dyn && BandDyn(p, i) && p->eq_dynoff[i] < 0.5f ? self.dyn[i] : 0); }
- (void)design:(chain_params *)p node:(int)i live:(BOOL)live into:(chain_bandf *)f {
    double rate = 48000;
    if (i == EQ_HP) { chain_cut(f, rate, p->hpf_hz, p->hpf_slope, 1, true); return; }
    if (i == EQ_LP) { chain_cut(f, rate, p->lpf_hz, p->lpf_slope, 1, false); return; }
    int ty = BandShape(p, i);
    float db = chain_has_gain(ty) ? (live ? [self liveDb:i p:p] : p->eq_db[i]) * p->eq_scale / 100 : 0;
    BOOL nat = p->eq_natural > 0.5f;
    chain_band_design(f, rate, ty, nat ? p->eq_hz[i] : fmin(p->eq_hz[i], 0.45 * rate), p->eq_q[i], fmaxf(fminf(db, 30), -30), p->eq_slope[i], p->eq_gq[i] > 0.5f, nat);
}
// A cut band's dot sits at its resonance, as in Pro-Q 3: 0 dB at Q 0.71 (no bump), higher with more Q; dragging it up / down sets Q.
static BOOL CutQ(chain_params *p, int i) { int t = BandShape(p, i); return i < CHAIN_BANDS && (t == EQ_LOWCUT || t == EQ_HIGHCUT) && BandSlope(p, i) > 6.01f; }
// where a cut's dot sits for its Q: 20·log(Q / 0.71) dB, so it moves evenly with Q and the mouse (0 dB = no bump).
// Not the top of the bump: a steep cut's bump hardly grows from Q 0.71 to 1.1, so the dot stood still and a drag leapt.
static double CutQDb(float q) { return 20 * log10(fmax(q, 0.025) / 0.7071); }
static float CutQOf(double db) { return (float)(0.7071 * pow(10, db / 20)); }
- (NSPoint)node:(int)i p:(chain_params *)p {
    if (CutQ(p, i)) return NSMakePoint([self xOf:BandHz(p, i)], [self yOf:fmin(fmax(CutQDb(p->eq_q[i]), -30), 30)]);
    if (i >= CHAIN_BANDS || !chain_has_gain(BandShape(p, i))) return NSMakePoint([self xOf:BandHz(p, i)], [self yOf:0]);
    return NSMakePoint([self xOf:p->eq_hz[i]], [self yOf:p->eq_db[i] * p->eq_scale / 100]);
}
#define EQ_PTS 240
_Static_assert(EQ_PTS + 1 == 241, "MKEQ _pt holds EQ_PTS + 1 points");
// Response of every node at EQ_PTS+1 points across the plot: per node (dB), the static total and the live one.
- (void)curves:(chain_params *)p band:(double (*)[EQ_PTS + 1])band total:(double *)tot live:(double *)live {
    static chain_bandf st[EQ_NODES], lv[EQ_NODES];
    BOOL on[EQ_NODES], dy[EQ_NODES];
    for (int b = 0; b < EQ_NODES; b++) {
        on[b] = BandOn(p, b) > 0.5f || b == self.sel || b == _hover || b == _drag;
        dy[b] = b < CHAIN_BANDS && BandDyn(p, b) && self.dyn && p->eq_dynoff[b] < 0.5f;
        if (on[b]) [self design:p node:b live:NO into:&st[b]];
        if (dy[b] && BandAct(p, b)) [self design:p node:b live:YES into:&lv[b]];
    }
    // Which channel a band works on. On an app (stereo) the yellow curve is what all channels share (Stereo bands);
    // L / R / M / S get their own curves: the shared bands plus their own, as in Pro-Q 3. A mono chain hears Stereo, Left and Mid bands.
    int place[EQ_NODES];
    for (int b = 0; b < EQ_NODES; b++) { place[b] = b < CHAIN_BANDS ? (int)(p->eq_place[b] + 0.5f) : EQ_STEREO; if (place[b] < 0 || place[b] >= EQ_PLACES) place[b] = EQ_STEREO; }
    for (int k = 0; k < EQ_PLACES; k++) _ph[k] = NO;
    if (self.stereo) for (int b = 0; b < EQ_NODES; b++) if (on[b] && BandAct(p, b) && place[b] != EQ_STEREO) _ph[place[b]] = YES;
    NSRect pl = self.plot;
    for (int i = 0; i <= EQ_PTS; i++) {
        double w = 2 * M_PI * fmin([self hzOf:pl.origin.x + pl.size.width * i / EQ_PTS], 23900) / 48000, t = 0, l = 0, own[EQ_PLACES] = {0};
        double c1 = cos(w), s1 = sin(w), c2 = cos(2 * w), s2 = sin(2 * w);
        for (int b = 0; b < EQ_NODES; b++) {
            if (!on[b]) { band[b][i] = 0; continue; }
            band[b][i] = 20 * log10(BandMagCS(&st[b], c1, s1, c2, s2) + 1e-12);
            if (!BandAct(p, b)) continue;
            int k = place[b];
            BOOL shared = self.stereo ? k == EQ_STEREO : (k == EQ_STEREO || k == EQ_LEFT || k == EQ_MID);
            if (shared) { t += band[b][i]; l += dy[b] ? 20 * log10(BandMagCS(&lv[b], c1, s1, c2, s2) + 1e-12) : band[b][i]; }
            else own[k] += band[b][i];
        }
        tot[i] = t; live[i] = l;
        for (int k = 1; k < EQ_PLACES; k++) _pt[k][i] = t + own[k];
    }
}
static int FreeBand(const chain_params *p) { for (int b = 0; b < CHAIN_BANDS; b++) if (p->eq_on[b] < 0.5f) return b; return -1; }
// Peaks of the spectrum worth grabbing: local maxima standing out of their surroundings, loudest first.
- (NSArray<NSNumber *> *)peaks {
    const float *s = self.showSpec && self.spec ? self.spec : self.pre;
    if (!s || self.specN < 20) return @[];
    NSMutableArray *pk = [NSMutableArray array];
    int n = self.specN;
    for (int i = 4; i < n - 4; i++) {
        BOOL top = YES; for (int k = 1; k <= 3 && top; k++) top = s[i] >= s[i - k] && s[i] >= s[i + k];
        if (!top || s[i] < -self.anaRange + 12) continue;
        float m = 0; int c = 0; for (int k = -10; k <= 10; k++) if (i + k >= 0 && i + k < n && abs(k) > 3) { m += s[i + k]; c++; }
        if (s[i] - m / c > 3) [pk addObject:@(i)];
    }
    [pk sortUsingComparator:^NSComparisonResult(NSNumber *a, NSNumber *b) { return s[a.intValue] > s[b.intValue] ? NSOrderedAscending : NSOrderedDescending; }];
    NSMutableArray *out = [NSMutableArray array];
    for (NSNumber *a in pk) {                                            // keep them apart: one label per third of an octave
        BOOL near = NO; for (NSNumber *b in out) if (fabs(log2([self specHz:a.intValue] / [self specHz:b.intValue])) < 0.33) near = YES;
        if (!near) [out addObject:a];
        if (out.count == 6) break;
    }
    return out;
}
- (void)drawContent:(NSRect)r {
    (void)r;
    chain_params *p = [self P]; if (!p) return;
    NSRect pl = self.plot;
    CGContextRef g = NSGraphicsContext.currentContext.CGContext;
    _rCache = 0;
    float R = [self shownRange:p], lim = R * 1.15f;
    _rCache = R;
    NSFont *gf = FM(9, NSFontWeightMedium);
    BOOL grab = self.grabbing;
    // frequency grid: 1-2-5 steps (all of 1..9 when zoomed in), plus 15k and 25k at the top.
    // Labels go down in order of importance and only where they touch nothing: the ends (flush inside the frame),
    // then 10 / 100 / 1k / 10k, then 20 … 20k, then 50 … 5k, then 15k / 25k, then the rest when zoomed in.
    double perOct = pl.size.width / log2(_f1 / _f0);
    double fs[64]; int pr[64], nf = 0;
    for (double dec = 1; dec <= 10000; dec *= 10) for (int m = 1; m <= 9; m++) {
        double f = dec * m; BOOL major = m == 1 || m == 2 || m == 5;
        if (f < _f0 * 0.999 || f > _f1 * 1.001 || (!major && perOct < 90)) continue;
        CGFloat x = round([self xOf:f]);
        [RGB(0xffffff, m == 1 ? 0.06 : 0.035) setFill]; FillOver(NSMakeRect(x, pl.origin.y, 1, pl.size.height));
        if (major || perOct > 160) { fs[nf] = f; pr[nf++] = m == 1 ? 1 : m == 2 ? 2 : m == 5 ? 3 : 5; }
    }
    for (int k = 0; k < 2; k++) {                                        // 15k and 25k, as lines always
        double f = k ? 25000 : 15000; if (f < _f0 || f > _f1) continue;
        CGFloat x = round([self xOf:f]);
        [RGB(0xffffff, 0.035) setFill]; FillOver(NSMakeRect(x, pl.origin.y, 1, pl.size.height));
        fs[nf] = f; pr[nf++] = 4;
    }
    if (_f1 >= EQ_F1 * 0.99) { fs[nf] = EQ_F1; pr[nf++] = 0; }           // 30k
    for (int k = 0; k < nf; k++) if (fs[k] <= _f0 * 1.001) pr[k] = 0;    // whatever sits on the left end
    if (!self.piano) {
        NSDictionary *ga = @{NSFontAttributeName: gf};
        NSRect put[64]; int np = 0;
        for (int want = 0; want <= 5; want++) for (int k = 0; k < nf; k++) if (pr[k] == want) {
            double f = fs[k];
            NSString *t = f >= 1000 ? [NSString stringWithFormat:@"%gk", f / 1000] : [NSString stringWithFormat:@"%g", f];
            CGFloat w = [t sizeWithAttributes:ga].width, x = [self xOf:f];
            CGFloat lx = fmin(fmax(x - w / 2, pl.origin.x + 2), NSMaxX(pl) - 2 - w);
            NSRect r = NSMakeRect(lx - 3, 0, w + 6, 1); BOOL hit = NO;
            for (int q = 0; q < np && !hit; q++) hit = NSMaxX(r) > put[q].origin.x && r.origin.x < NSMaxX(put[q]);
            if (hit) continue;
            put[np++] = r;
            Text(t, NSMakePoint(lx, pl.origin.y - 15), gf, kFaint, 0, 0);
        }
    }
    // gold EQ scale, then the grey analyser scale, both on the right
    float stp = R <= 3 ? 1 : R <= 6 ? 2 : R <= 12 ? 3 : 10;   // 30 dB: +20 +10 0 -10 -20, as in Pro-Q 3
    for (float db = -R + stp; db < R - 0.01f; db += stp) {
        CGFloat y = round([self yOf:db]);
        [RGB(0xffffff, fabsf(db) < 0.01f ? 0.11 : 0.04) setFill]; FillOver(NSMakeRect(pl.origin.x, y, pl.size.width, 1));
    }
    [self drawScales:R plot:pl];                                        // plain digits under the spectrum and curves, as in Pro-Q 3
    // analyser: pre as a dark area, post as a cool filled spectrum with a light edge, the external one as an orange line
    CGContextSaveGState(g); CGContextClipToRect(g, pl);
    NSBezierPath *(^specPath)(const float *, BOOL) = ^NSBezierPath *(const float *v, BOOL closed) {
        NSBezierPath *s = [NSBezierPath bezierPath];
        for (int i = 0; i < self.specN; i++) {
            NSPoint q = NSMakePoint([self xOf:[self specHz:i]], [self specY:v[i]]);
            if (i == 0) { if (closed) { [s moveToPoint:NSMakePoint(q.x, pl.origin.y)]; [s lineToPoint:q]; } else [s moveToPoint:q]; }
            else [s lineToPoint:q];
        }
        if (closed) { [s lineToPoint:NSMakePoint([self xOf:[self specHz:self.specN - 1]], pl.origin.y)]; [s closePath]; }
        return s;
    };
    if (self.specN > 1) {
        if (self.showPre && self.pre) {
            NSBezierPath *s = specPath(self.pre, YES);
            [[[NSGradient alloc] initWithStartingColor:RGB(0x3a4049, self.showSpec ? 0.55 : 0.5) endingColor:RGB(0x1d2126, 0.1)] drawInBezierPath:s angle:-90];
            if (!self.showSpec) { [RGB(0xaab4c0, 0.45) setStroke]; NSBezierPath *e = specPath(self.pre, NO); e.lineWidth = 1; [e stroke]; }
        }
        if (self.showSpec && self.spec) {
            if (self.showExt && self.ext && self.collide) {                // collisions: both loud in the same place
                for (int i = 0; i < self.specN; i++) {
                    float a = self.spec[i], b = self.ext[i], top = -self.anaRange * 0.5f;
                    if (a < top || b < top || fabsf(a - b) > 8) continue;
                    CGFloat x0 = [self xOf:SpecF(i / (double)self.specN)], x1 = [self xOf:SpecF((i + 1) / (double)self.specN)];
                    float k = fminf(1, (fminf(a, b) - top) / (-top * 0.6f));
                    NSRect cr = NSMakeRect(x0, pl.origin.y, x1 - x0 + 0.5, [self specY:fminf(a, b)] - pl.origin.y);
                    [[[NSGradient alloc] initWithStartingColor:RGB(0xd8402f, 0.05 + 0.35 * k) endingColor:RGB(0xd8402f, 0.0)] drawInRect:cr angle:-90];
                }
            }
            NSBezierPath *s = specPath(self.spec, YES), *e = specPath(self.spec, NO);
            [[[NSGradient alloc] initWithStartingColor:RGB(grab ? 0x7aa6d6 : 0x5b7fa6, grab ? 0.5 : 0.42) endingColor:RGB(0x2b3d52, 0.05)] drawInBezierPath:s angle:-90];
            [RGB(grab ? 0xffffff : 0xcfdbe6, grab ? 0.9 : 0.5) setStroke]; e.lineWidth = grab ? 1.4 : 1; [e stroke];
        }
        if (self.showExt && self.ext) { NSBezierPath *x = specPath(self.ext, NO); [RGB(0xe39a5b, 0.7) setStroke]; x.lineWidth = 1.1; [x stroke]; }
        if (self.showHold && self.hold && self.showSpec) { NSBezierPath *h = specPath(self.hold, NO); [RGB(0xffffff, 0.35) setStroke]; h.lineWidth = 1; [h stroke]; }
    }
    CGContextRestoreGState(g);
    if (self.match) {                                                    // EQ Match: the difference to make up, thick and white
        NSBezierPath *mp = [NSBezierPath bezierPath];
        for (int i = 0; i < self.specN; i++) { NSPoint q = NSMakePoint([self xOf:[self specHz:i]], [self yOf:fmax(fmin(self.match[i], lim), -lim)]); if (i) [mp lineToPoint:q]; else [mp moveToPoint:q]; }
        [RGB(0xffffff, 0.8) setStroke]; mp.lineWidth = 3; mp.lineJoinStyle = NSLineJoinStyleRound; [mp stroke];
    }
    if (self.matchInfo.length) Text(self.matchInfo, NSMakePoint(pl.origin.x + 6, NSMaxY(pl) - 26), F(8.5, NSFontWeightBold), RGB(0xffffff, 0.8), 0, 0.3);
    if (self.showExt && self.ext && self.extName.length)
        Text([NSString stringWithFormat:@"⟷ %@", self.extName], NSMakePoint(pl.origin.x + 6, NSMaxY(pl) - 13), F(8.5, NSFontWeightBold), RGB(0xe39a5b, 0.85), 0, 0.3);

    static double band[EQ_NODES][EQ_PTS + 1], tot[EQ_PTS + 1], live[EQ_PTS + 1];
    [self curves:p band:band total:tot live:live];
    BOOL off = p->on < 0.5f;
    CGFloat y0 = [self yOf:0];
    NSBezierPath *(^path)(double *) = ^NSBezierPath *(double *v) {
        NSBezierPath *c = [NSBezierPath bezierPath];
        for (int i = 0; i <= EQ_PTS; i++) {
            NSPoint q = NSMakePoint(pl.origin.x + pl.size.width * i / EQ_PTS, [self yOf:fmax(fmin(v[i], lim), -lim - 0.3)]);
            if (i == 0) [c moveToPoint:q]; else [c lineToPoint:q];
        }
        return c;
    };
    CGFloat dim = grab ? 0.35 : 1;
    CGContextBeginTransparencyLayerWithRect(g, NSRectToCGRect(pl), NULL);   // curves and fills melt away at the display's ends, no wall
    for (int b = 0; b < CHAIN_BANDS && !off; b++) {                      // Pro-Q 3: a dynamic band's reach, the band's shape at gain + range, filled in its colour
        if (BandOn(p, b) < 0.5f || !BandAct(p, b) || !BandDyn(p, b)) continue;
        int ty = BandShape(p, b); BOOL nat = p->eq_natural > 0.5f; chain_bandf rf;
        chain_band_design(&rf, 48000, ty, nat ? p->eq_hz[b] : fmin(p->eq_hz[b], 0.45 * 48000), p->eq_q[b],
                          fmaxf(fminf((p->eq_db[b] + p->eq_range[b]) * p->eq_scale / 100, 30), -30), p->eq_slope[b], p->eq_gq[b] > 0.5f, nat);
        static double rv[EQ_PTS + 1];
        for (int i = 0; i <= EQ_PTS; i++) rv[i] = 20 * log10(chain_bandf_mag(&rf, 2 * M_PI * fmin([self hzOf:pl.origin.x + pl.size.width * i / EQ_PTS], 23900) / 48000) + 1e-12);
        NSBezierPath *rp = path(rv), *ar = [path(band[b]) copy];
        for (int i = EQ_PTS; i >= 0; i--) [ar lineToPoint:NSMakePoint(pl.origin.x + pl.size.width * i / EQ_PTS, [self yOf:fmax(fmin(rv[i], lim), -lim - 0.3)])];
        [ar closePath];
        BOOL dOff = p->eq_dynoff[b] > 0.5f, pk = [_picked containsIndex:(NSUInteger)b];
        [[BandColor(b) colorWithAlphaComponent:(dOff ? 0.12 : pk ? 0.5 : 0.36) * dim] setFill]; [ar fill];
        [[BandColor(b) colorWithAlphaComponent:(dOff ? 0.3 : 0.8) * dim] setStroke]; rp.lineWidth = 1; [rp stroke];
    }
    if (!off) {                                                          // Pro-Q 3: the whole change is lightly filled in gold, under everything
        NSBezierPath *tf = path(live); [tf lineToPoint:NSMakePoint(NSMaxX(pl), y0)]; [tf lineToPoint:NSMakePoint(pl.origin.x, y0)]; [tf closePath];
        [[kGold colorWithAlphaComponent:0.16 * dim] setFill]; [tf fill];
    }
    for (int b = 0; b < EQ_NODES; b++) {                                 // and every band shows its own curve, a fine line in its colour
        if (BandOn(p, b) < 0.5f || !BandAct(p, b) || off) continue;
        if ([_picked containsIndex:(NSUInteger)b] || b == _hover || b == _drag) continue;   // those get the full treatment below
        NSBezierPath *f = path(band[b]); f.lineWidth = 1.2;
        [[BandColor(b) colorWithAlphaComponent:0.7 * dim] setStroke]; [f stroke];
    }
    for (int b = 0; b < EQ_NODES; b++) {                                 // the selected (and hovered) bands' share
        if (BandOn(p, b) < 0.5f && b != self.sel) continue;
        if (![_picked containsIndex:(NSUInteger)b] && b != _hover && b != _drag) continue;
        NSBezierPath *f = path(band[b]);
        NSBezierPath *a = [f copy];
        [a lineToPoint:NSMakePoint(NSMaxX(pl), y0)]; [a lineToPoint:NSMakePoint(pl.origin.x, y0)]; [a closePath];
        BOOL bo = !BandAct(p, b);
        [[BandColor(b) colorWithAlphaComponent:(off || bo ? 0.05 : ([_picked containsIndex:(NSUInteger)b] ? 0.26 : 0.13)) * dim] setFill]; [a fill];
        [[BandColor(b) colorWithAlphaComponent:(off || bo ? 0.25 : 0.75) * dim] setStroke]; f.lineWidth = 1;
        if (bo) { CGFloat dash[] = {3, 3}; [f setLineDash:dash count:2 phase:0]; }
        [f stroke];
    }
    // what a double-click here would add: the shape chosen by where the mouse is
    int fb = FreeBand(p);
    if (_inside && _hover < 0 && _drag < 0 && _mode == 0 && fb >= 0 && !off && !grab && NSPointInRect(_mouse, pl) && ![self inBox:_mouse]) {
        int ty = [self shapeAt:_mouse];
        double hz = [self hzOf:_mouse.x], db = chain_has_gain(ty) ? fmax(fmin([self dbOf:_mouse.y], 30), -30) : 0;
        chain_bandf nb; chain_band_design(&nb, 48000, ty, fmin(hz, 21600), ty == EQ_NOTCH ? 4 : 1, db, 12, false, false);
        static double pv[EQ_PTS + 1];
        for (int i = 0; i <= EQ_PTS; i++) {
            double w = 2 * M_PI * fmin([self hzOf:pl.origin.x + pl.size.width * i / EQ_PTS], 23900) / 48000;
            pv[i] = tot[i] + 20 * log10(BandMagCS(&nb, cos(w), sin(w), cos(2 * w), sin(2 * w)) + 1e-12);
        }
        NSBezierPath *c = path(pv); CGFloat dash[] = {3, 3}; [c setLineDash:dash count:2 phase:0];
        [RGB(0xefd9a3, 0.35) setStroke]; c.lineWidth = 1.2; [c stroke];
    }
    static const uint32_t kPlaceCol[EQ_PLACES] = {0, 0xf2f2f2, 0xe8574c, 0x6fcf6a, 0x5aa7ff};   // L white, R red, M green, S blue, as in Pro-Q 3
    for (int k = 1; k < EQ_PLACES; k++) if (_ph[k] && !off) {
        NSBezierPath *pc = path(_pt[k]); pc.lineWidth = 1.8;   // under the yellow one, which stays on top
        CGContextSaveGState(g); CGContextSetShadowWithColor(g, CGSizeZero, 4, RGB(kPlaceCol[k], 0.45).CGColor);
        [RGB(kPlaceCol[k], grab ? 0.4 : 0.95) setStroke]; [pc stroke]; CGContextRestoreGState(g);
    }
    NSBezierPath *c = path(live);                                       // Pro-Q 3: the yellow curve itself moves with the dynamic bands (live = static when none)
    CGContextSaveGState(g);
    if (!off && !grab) CGContextSetShadowWithColor(g, CGSizeZero, 6, RGB(0xefd9a3, 0.55).CGColor);
    BOOL soloing = _mode == 6 && _soloBand >= 0;                        // Pro-Q 3: while a band is heard alone the curve takes its colour
    [(off ? kFaint : soloing ? BandColor(_soloBand) : [kGold colorWithAlphaComponent:grab ? 0.45 : 1]) setStroke]; c.lineWidth = 2.2; [c stroke];
    CGContextRestoreGState(g);
    if (soloing) {                                                       // and two fine lines across the display mark what is heard
        double lo, hi; [self soloEdges:_soloBand p:p lo:&lo hi:&hi];
        [RGB(0xffffff, 0.4) setFill];
        for (int k = 0; k < 2; k++) {
            double hz = k ? hi : lo; if (hz <= 0) continue;
            CGFloat x = [self xOf:hz]; if (x <= pl.origin.x || x >= NSMaxX(pl)) continue;
            FillOver(NSMakeRect(floor(x) + 0.0, pl.origin.y, 1, pl.size.height));
        }
    }
    {                                                                    // a band past the edge (5 Hz / 30 kHz) fades out instead of ending in a hard wall
        CGFloat fw = 16; NSGradient *fg = [[NSGradient alloc] initWithStartingColor:RGB(0, 1) endingColor:RGB(0, 0)];
        CGContextSaveGState(g); CGContextSetBlendMode(g, kCGBlendModeDestinationOut);
        [fg drawInRect:NSMakeRect(pl.origin.x, pl.origin.y, fw, pl.size.height) angle:0];
        [fg drawInRect:NSMakeRect(NSMaxX(pl) - fw, pl.origin.y, fw, pl.size.height) angle:180];
        CGContextRestoreGState(g);
    }
    CGContextEndTransparencyLayer(g);
    for (int i = EQ_NODES - 1; i >= 0; i--) {                            // nodes
        BOOL used = BandOn(p, i) > 0.5f, on = BandAct(p, i), sel = [_picked containsIndex:(NSUInteger)i], hov = i == _hover || i == _drag;
        if (!used && !sel && !hov) continue;                             // free bands stay out of sight, as in Pro-Q; bypassed ones are hollow
        NSPoint q = [self node:i p:p];
        NSColor *bc = [BandColor(i) colorWithAlphaComponent:dim];
        CGFloat qs = q.y;                                                // the static place: the reach and its handle hang from it
        if (on && BandDyn(p, i) && self.dyn && p->eq_dynoff[i] < 0.5f && i != _drag)   // and the dot rides the live gain, as in Pro-Q 3
            q.y = [self yOf:fmax(fmin([self liveDb:i p:p] * p->eq_scale / 100, lim), -lim)];
        if (on && BandDyn(p, i)) {                                       // dynamic reach, and where the band is right now
            BOOL dOff = p->eq_dynoff[i] > 0.5f;                          // the reach itself is the filled shape above; here only its handle (Pro-Q 3: ▲▼ at the tip)
            CGFloat ry = [self yOf:fmax(fmin((p->eq_db[i] + p->eq_range[i]) * p->eq_scale / 100, lim), -lim)];
            CGFloat d = ry < qs ? -1 : 1, hy = ry + d * 4;                 // just past the tip, outside the shape
            BOOL hot = _rangeBand == i || [self hitRangeBar:_mouse] == i;
            [[bc colorWithAlphaComponent:dOff ? 0.35 : hot ? 1 : 0.8] setFill];
            for (int k = 0; k < 2; k++) {                                // two small triangles, pointing apart
                CGFloat s2 = k ? 1 : -1, yb = hy + s2;                       // ▲ above, ▼ below, 2 pt apart
                NSBezierPath *tr = [NSBezierPath bezierPath];
                [tr moveToPoint:NSMakePoint(q.x - 3.2, yb)]; [tr lineToPoint:NSMakePoint(q.x + 3.2, yb)]; [tr lineToPoint:NSMakePoint(q.x, yb + s2 * 3.6)]; [tr closePath]; [tr fill];
            }
        }
        CGFloat rr = i == self.sel ? 8 : sel ? 7.5 : hov ? 7.5 : 6.5;
        NSBezierPath *o = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(q.x - rr, q.y - rr, 2 * rr, 2 * rr)];
        CGContextSaveGState(g);
        if (on && !grab) CGContextSetShadowWithColor(g, CGSizeZero, sel ? 10 : 5, [bc colorWithAlphaComponent:sel ? 0.9 : 0.5].CGColor);
        [(on ? [bc colorWithAlphaComponent:(off ? 0.4 : 1) * dim] : RGB(0x0e0f10, 0.9)) setFill]; [o fill];
        CGContextRestoreGState(g);
        if (sel) { [RGB(0xffffff, (i == self.sel ? 0.95 : 0.6) * dim) setStroke]; o.lineWidth = 1.6; [o stroke]; }
        else if (!on) { CGFloat dash[] = {2, 2}; [o setLineDash:dash count:2 phase:0]; [bc setStroke]; o.lineWidth = 1.4; [o stroke]; }
        NSString *t = i == EQ_HP ? @"HP" : i == EQ_LP ? @"LP" : [NSString stringWithFormat:@"%d", i + 1];
        Text(t, NSMakePoint(q.x, q.y - 5.5), F(i >= CHAIN_BANDS || i >= 9 ? 6.5 : 8.5, NSFontWeightBold), on ? RGB(0x141414, 0.9) : bc, 1, 0);
        int pl2 = i < CHAIN_BANDS ? (int)(p->eq_place[i] + 0.5f) : 0;
        if (self.stereo && pl2 > 0 && pl2 < EQ_PLACES)                   // where the band works: L, R, M or S over its dot
            Text(@[@"", @"L", @"R", @"M", @"S"][pl2], NSMakePoint(q.x, q.y + rr + 1), F(8, NSFontWeightHeavy), bc, 1, 0);
    }
    if (_mode == 2 && _dragMoved) {                                          // selection rectangle
        NSBezierPath *rb2 = [NSBezierPath bezierPathWithRect:NSInsetRect(_rubber, 0.5, 0.5)];
        [RGB(0xefd9a3, 0.07) setFill]; [rb2 fill]; [RGB(0xefd9a3, 0.5) setStroke]; rb2.lineWidth = 1; [rb2 stroke];
    }
    if (grab) {                                                          // Spectrum Grab: the main peaks get a label
        for (NSNumber *n in [self peaks]) {
            int i = n.intValue; const float *s = self.showSpec && self.spec ? self.spec : self.pre;
            NSPoint q = NSMakePoint([self xOf:[self specHz:i]], [self specY:s[i]]);
            [RGB(_permGrab ? 0x7fb4ff : 0xffffff, 0.95) setFill]; [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(q.x - 3, q.y - 3, 6, 6)] fill];
            double hz = [self specHz:i];
            NSString *lb = self.piano ? NoteName(hz) : Format(U_HZ, (float)hz);
            Text(lb, NSMakePoint(q.x, fmin(q.y + 6, NSMaxY(pl) - 12)), F(8.5, NSFontWeightBold), RGB(0xffffff, 0.9), 1, 0);
        }
        Text(SS(@"Захват спектра: тяни пик", @"Spectrum Grab: drag a peak"), NSMakePoint(NSMidX(pl), NSMaxY(pl) - 13), F(8.5, NSFontWeightBold),
             RGB(_permGrab ? 0x7fb4ff : 0xffffff, 0.6), 1, 0.4);
    }
    // the value display next to the dot under the mouse (or being dragged), with its quick buttons
    int s = _drag >= 0 ? _drag : _hover >= 0 ? _hover : _boxBand;
    _boxRect = NSZeroRect; _tent = nil; _stripRect = NSZeroRect; for (int k = 0; k < 5; k++) _btn[k] = NSZeroRect;   // no stale buttons when no box is drawn
    [self drawRangeButton:pl];                                          // over the curves, under the value display
    if (s >= 0 && !grab && !self.noBox && (BandOn(p, s) > 0.5f || s == self.sel)) [self drawBox:s p:p plot:pl];
    if (NSIsEmptyRect(_boxRect) || _boxBand != _strip) _strip = -1;   // the shape strip lives only with its box
    [self drawStrip:p plot:pl];
    _rCache = 0;
}
static void ScaleText(NSString *t, NSPoint p, NSFont *f, NSColor *c) {   // right-aligned at p
    Text(t, p, f, c, 2, 0);
}
// gold EQ scale and grey analyser scale inside the right edge of the display, the range button above them
- (void)drawScales:(float)R plot:(NSRect)pl {
    NSFont *gf = FM(9, NSFontWeightMedium), *af = FM(8.5, NSFontWeightMedium);
    CGFloat xa = NSMaxX(pl) - 4, xg = xa - 30;
    float stp = R <= 3 ? 1 : R <= 6 ? 2 : R <= 12 ? 3 : 10;   // 30 dB: +20 +10 0 -10 -20, as in Pro-Q 3
    CGFloat top = NSMaxY(pl) - 19;                                       // below the range button
    for (float db = -R + stp; db < R - 0.01f; db += stp) if ([self yOf:fabsf(db)] + 6 < top)   // in pairs, so the scale stays symmetric
        ScaleText(fabsf(db) < 0.01f ? @"0" : [NSString stringWithFormat:@"%+g", db], NSMakePoint(xg, round([self yOf:db]) - 6), gf, RGB(0xd9c07a, 0.9));
    if ((self.showSpec && self.spec) || (self.showPre && self.pre)) {
        int as = self.anaRange > 90 ? 20 : 10;
        for (int db = -as; db > -self.anaRange; db -= as)
            if ([self specY:db] + 6 < top) ScaleText([NSString stringWithFormat:@"%d", db], NSMakePoint(xa, round([self specY:db]) - 6), af, RGB(0x8a9196, 0.85));
    }
}
- (void)drawRangeButton:(NSRect)pl {
    CGFloat xa = NSMaxX(pl) - 4;
    NSString *rt = [NSString stringWithFormat:@"%g dB", [self curRange]];   // the range shown now, also when it opened up by itself
    NSSize rs = [rt sizeWithAttributes:@{NSFontAttributeName: F(9, NSFontWeightBold)}];
    _rangeHit = NSMakeRect(xa - rs.width - 14, NSMaxY(pl) - 17, rs.width + 14, 15);
    NSBezierPath *rb = [NSBezierPath bezierPathWithRoundedRect:_rangeHit xRadius:3 yRadius:3];
    [RGB(0x101214, 0.85) setFill]; [rb fill]; [RGB(0xffffff, 0.07) setFill]; [rb fill];
    Text([rt stringByAppendingString:@" ▾"], NSMakePoint(NSMidX(_rangeHit), _rangeHit.origin.y + 2), F(9, NSFontWeightBold), RGB(0xd9c07a, 1), 1, 0);
}
- (void)drawStrip:(chain_params *)p plot:(NSRect)pl {
    // the scale strip: piano keys or the frequency under the mouse
    if (self.piano) [self drawPiano:p];
    if (_inside && !self.noHoverHz && (NSPointInRect(_mouse, pl) || _mouse.y < pl.origin.y) && _mouse.x >= pl.origin.x && _mouse.x <= NSMaxX(pl)) {
        double hz = [self hzOf:_mouse.x];
        NSString *ft = self.piano ? [NSString stringWithFormat:@"%@ · %@", Format(U_HZ, (float)hz), NoteName(hz)] : Format(U_HZ, (float)hz);
        NSFont *ff = FM(8.5, NSFontWeightSemibold);
        CGFloat tw = [ft sizeWithAttributes:@{NSFontAttributeName: ff}].width + 10;
        NSRect fr = NSMakeRect(fmin(fmax(_mouse.x - tw / 2, pl.origin.x), NSMaxX(pl) - tw), self.piano ? pl.origin.y + 2 : 2, tw, 14);
        NSBezierPath *fp = [NSBezierPath bezierPathWithRoundedRect:fr xRadius:3 yRadius:3];
        [RGB(0x0b0c0d, 0.92) setFill]; [fp fill]; [RGB(0xd9c07a, 0.5) setStroke]; fp.lineWidth = 1; [fp stroke];
        Text(ft, NSMakePoint(NSMidX(fr), fr.origin.y + 2), ff, RGB(0xefd9a3, 1), 1, 0);
    }
    if (_f0 > EQ_F0 * 1.01 || _f1 < EQ_F1 * 0.99) {                        // zoomed: which part of the range is shown
        CGFloat w = pl.size.width, a = log(_f0 / EQ_F0) / log(EQ_F1 / EQ_F0) * w, b2 = log(_f1 / EQ_F0) / log(EQ_F1 / EQ_F0) * w;
        [RGB(0xffffff, 0.08) setFill]; FillOver(NSMakeRect(pl.origin.x, 0, w, 2));
        [RGB(0xd9c07a, 0.7) setFill]; FillOver(NSMakeRect(pl.origin.x + a, 0, fmax(b2 - a, 3), 2));
    }
}
- (void)drawBox:(int)s p:(chain_params *)p plot:(NSRect)pl {
    int ty = BandShape(p, s);
    NSFont *rf = FM(11.5, NSFontWeightSemibold);                      // a size up from 9.5 (owner, 31.12): easier to read and hit
    NSString *fh = Format(U_HZ, BandHz(p, s));
    if (self.piano) fh = [fh stringByAppendingFormat:@" %@", NoteName(BandHz(p, s))];
    NSArray *parts = s >= CHAIN_BANDS ? @[fh, SlopeName(BandSlope(p, s))]
                   : chain_has_gain(ty) ? @[fh, Format(U_DB, p->eq_db[s]), [NSString stringWithFormat:@"Q %.2f", p->eq_q[s]]]
                                        : @[fh, [NSString stringWithFormat:@"Q %.2f", p->eq_q[s]]];
    CGFloat tw = 0, sep = 12;
    for (NSString *t in parts) tw += [t sizeWithAttributes:@{NSFontAttributeName: rf}].width;
    tw += sep * (parts.count - 1);
    int nb = s >= CHAIN_BANDS ? 3 : 5;                                   // bypass, (shape, solo,) delete, menu
    CGFloat bw = 20, w = tw + 18 + nb * bw + 4, h = 23;
    NSPoint q = [self node:s p:p];
    NSRect box = NSMakeRect(q.x - w / 2, q.y + 13, w, h);
    if (NSMaxY(box) > NSMaxY(pl)) box.origin.y = q.y - 13 - h;
    box.origin.x = fmin(fmax(box.origin.x, pl.origin.x), NSMaxX(pl) - w);
    _boxRect = NSInsetRect(box, -3, -3); _boxBand = s;
    if (_soloBand == s && _mode == 6) {                                  // while soloing: the listening level, above the box
        NSString *lt = [NSString stringWithFormat:SS(@"Соло %+.1f dB · вверх-вниз — громкость, колесо или ⌘ — ширина", @"Solo %+.1f dB · up / down = level, wheel or ⌘ = width"), p->eq_sololvl];
        NSFont *lf = F(9, NSFontWeightSemibold); CGFloat lw = [lt sizeWithAttributes:@{NSFontAttributeName: lf}].width + 12;
        NSRect lr = NSMakeRect(fmin(fmax(NSMidX(box) - lw / 2, self.plot.origin.x + 2), NSMaxX(self.plot) - lw - 2), NSMaxY(box) + 4, lw, 15);
        if (NSMaxY(lr) > NSMaxY(self.plot) - 2) lr.origin.y = box.origin.y - 19;
        NSBezierPath *lp = [NSBezierPath bezierPathWithRoundedRect:lr xRadius:3 yRadius:3];
        [RGB(0x08090a, 0.9) setFill]; [lp fill];
        Text(lt, NSMakePoint(NSMidX(lr), lr.origin.y + 2), lf, RGB(0xf7d58a, 1), 1, 0);
    }
    {   // as in Pro-Q 3: a strip of the band's colour along the box edge that flows down into a ring around the dot
        CGFloat d = box.origin.y > q.y ? 1 : -1, yE = d > 0 ? box.origin.y : NSMaxY(box);
        CGFloat yIn = yE + 2 * d, ri = 9.8, ro = 12.5, cx = q.x, cy = q.y;
        CGFloat L, Rx;
        // the owner's sketch (31.12): a wide tent from the box's corners that meets under the dot, smooth all the way
        L = fmin(box.origin.x + 5, cx - ro - 8); Rx = fmax(NSMaxX(box) - 5, cx + ro + 8);   // a dot past the box's end still gets the tip
        CGFloat by = cy - ro * d;                                        // the tip, just past the dot
        NSBezierPath *dp = [NSBezierPath bezierPath];
        [dp moveToPoint:NSMakePoint(L, yIn)]; [dp lineToPoint:NSMakePoint(L, yE)];
        [dp curveToPoint:NSMakePoint(cx, by) controlPoint1:NSMakePoint(L + (cx - L) * 0.55, yE - 1.5 * d) controlPoint2:NSMakePoint(cx - ro * 1.4, by)];
        [dp curveToPoint:NSMakePoint(Rx, yE) controlPoint1:NSMakePoint(cx + ro * 1.4, by) controlPoint2:NSMakePoint(Rx - (Rx - cx) * 0.55, yE - 1.5 * d)];
        [dp lineToPoint:NSMakePoint(Rx, yIn)]; [dp closePath];
        _tent = [dp copy]; [_tent appendBezierPathWithOvalInRect:NSMakeRect(q.x - ro, q.y - ro, 2 * ro, 2 * ro)];
        _tent.windingRule = NSWindingRuleNonZero; [_tent appendBezierPath:[NSBezierPath bezierPathWithRect:_boxRect]];   // box + tent + dot, no hole
        [dp appendBezierPathWithOvalInRect:NSMakeRect(q.x - ri, q.y - ri, 2 * ri, 2 * ri)];   // the dot shows through
        dp.windingRule = NSWindingRuleEvenOdd;
        CGContextRef dg = NSGraphicsContext.currentContext.CGContext;
        CGContextSaveGState(dg); CGContextSetShadowWithColor(dg, CGSizeZero, 4, [BandColor(s) colorWithAlphaComponent:0.25].CGColor);
        [[BandColor(s) colorWithAlphaComponent:0.5] setFill]; [dp fill];                // half see-through, as asked
        [[BandColor(s) colorWithAlphaComponent:0.7] setStroke]; dp.lineWidth = 0.6; [dp stroke];   // a fine edge keeps it crisp
        CGContextRestoreGState(dg);
    }
    NSBezierPath *bb = [NSBezierPath bezierPathWithRoundedRect:box xRadius:4 yRadius:4];
    [RGB(0x0b0c0d, 0.9) setFill]; [bb fill]; [[BandColor(s) colorWithAlphaComponent:0.6] setStroke]; bb.lineWidth = 1; [bb stroke];
    NSColor *tc = [BandColor(s) blendedColorWithFraction:0.45 ofColor:NSColor.whiteColor];
    CGFloat x = box.origin.x + 9;
    int fi = 0;
    for (int k = 0; k < 3; k++) _field[k] = NSZeroRect;
    for (NSString *t in parts) {
        CGFloat ww = [t sizeWithAttributes:@{NSFontAttributeName: rf}].width;
        Text(t, NSMakePoint(x, box.origin.y + 4), rf, tc, 0, 0);
        int field = s >= CHAIN_BANDS ? (fi == 0 ? 0 : -1) : chain_has_gain(ty) ? fi : (fi == 0 ? 0 : 2);
        if (field >= 0) _field[field] = NSMakeRect(x - 3, box.origin.y, ww + 6, h);
        x += ww + sep; fi++;
    }
    x = NSMaxX(box) - nb * bw - 2;
    for (int k = 0; k < 5; k++) _btn[k] = NSZeroRect;
    BOOL on = BandAct(p, s);
    int kinds[5] = {0, 1, 2, 3, 4};
    if (s >= CHAIN_BANDS) { kinds[0] = 0; kinds[1] = 3; kinds[2] = 4; }
    for (int k = 0; k < nb; k++) {
        NSRect br = NSMakeRect(x + k * bw, box.origin.y + 1, bw, h - 2);
        _btn[kinds[k]] = br;
        NSColor *ic = RGB(0xffffff, NSPointInRect(_mouse, br) ? 0.95 : 0.55);
        switch (kinds[k]) {
        case 0: {                                                        // bypass: a lamp, lit when the band is on
            NSRect o = NSMakeRect(NSMidX(br) - 4.5, NSMidY(br) - 4.5, 9, 9);
            [(on ? [BandColor(s) colorWithAlphaComponent:0.95] : RGB(0x3a3c3f, 1)) setFill]; [[NSBezierPath bezierPathWithOvalInRect:o] fill];
            break;
        }
        case 1: ShapeIcon(ty, NSInsetRect(br, 1.5, 4), ic); break;
        case 2: TextMid(@"S", NSMidX(br), NSMidY(br), F(11, NSFontWeightHeavy), _soloBand == s ? RGB(0xf7d58a, 1) : ic, 1, 0); break;
        case 3: Cross(NSMidX(br), NSMidY(br), 3.3, 1.6, ic); break;
        case 4: DownMark(NSMidX(br), NSMidY(br), 7, ic); break;
        }
    }
    if (_strip == s && s < CHAIN_BANDS) {                                // Pro-Q 3: the shape button opens a row of every shape's picture
        CGFloat sb = 26, sh = 24, sw = EQ_TYPES * sb + 4;
        BOOL up = box.origin.y > q.y;                                    // on the far side of the box from the dot, so the dot stays in view
        NSRect sr = NSMakeRect(box.origin.x, up ? NSMaxY(box) + 3 : box.origin.y - 3 - sh, sw, sh);
        if (up && NSMaxY(sr) > NSMaxY(pl)) sr.origin.y = box.origin.y - 3 - sh;
        if (!up && sr.origin.y < pl.origin.y) sr.origin.y = NSMaxY(box) + 3;
        sr.origin.x = fmin(fmax(sr.origin.x, pl.origin.x), NSMaxX(pl) - sw);
        _stripRect = NSInsetRect(sr, -3, -3);
        [_tent appendBezierPath:[NSBezierPath bezierPathWithRect:NSUnionRect(_stripRect, _boxRect)]];   // the mouse on the way to it keeps the box
        NSBezierPath *sp = [NSBezierPath bezierPathWithRoundedRect:sr xRadius:4 yRadius:4];
        [RGB(0x0b0c0d, 0.94) setFill]; [sp fill]; [[BandColor(s) colorWithAlphaComponent:0.6] setStroke]; sp.lineWidth = 1; [sp stroke];
        for (int k = 0; k < EQ_TYPES; k++) {
            NSRect br = NSMakeRect(sr.origin.x + 2 + k * sb, sr.origin.y + 1, sb, sh - 2);
            _stripBtn[k] = br;
            BOOL cur = kShapeOrder[k] == ty, over = NSPointInRect(_mouse, br);
            if (cur || over) { [RGB(0xffffff, cur ? 0.10 : 0.06) setFill]; [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(br, 1, 1) xRadius:3 yRadius:3] fill]; }
            ShapeIcon(kShapeOrder[k], NSInsetRect(br, 3, 5), cur ? BandColor(s) : RGB(0xffffff, over ? 0.95 : 0.55));
        }
    }
}
// An 88-key keyboard along the bottom (A0 … C8 lit, the rest dim), with a dot for every band.
- (void)drawPiano:(chain_params *)p {
    NSRect pl = self.plot; CGFloat h = [self stripH] - 4, y = 2;
    int n0 = (int)floor(12 * log2(_f0 / 440) + 69), n1 = (int)ceil(12 * log2(_f1 / 440) + 69);
    for (int n = n0; n <= n1; n++) {
        double a = 440 * pow(2, (n - 69 - 0.5) / 12), b = 440 * pow(2, (n - 69 + 0.5) / 12);
        CGFloat x0 = fmax([self xOf:a], pl.origin.x), x1 = fmin([self xOf:b], NSMaxX(pl));
        if (x1 <= x0) continue;
        int pc = ((n % 12) + 12) % 12; BOOL black = pc == 1 || pc == 3 || pc == 6 || pc == 8 || pc == 10;
        BOOL lit = n >= 21 && n <= 108;
        if (black) { [RGB(0x111213, lit ? 1 : 0.5) setFill]; FillOver(NSMakeRect(x0, y + h * 0.35, x1 - x0, h * 0.65)); }
        else {
            [RGB(0xd9d6cc, lit ? 0.78 : 0.16) setFill]; FillOver(NSMakeRect(x0, y, x1 - x0, h));
            if (pc == 0 || pc == 5) { [RGB(0x000000, 0.5) setFill]; FillOver(NSMakeRect(x0, y, 0.7, h)); }
        }
    }
    for (int n = n0; n <= n1; n++) if ((((n % 12) + 12) % 12) == 0) {      // octave names on top of the keys (C1 … C8)
        CGFloat x0 = [self xOf:440 * pow(2, (n - 69 - 0.5) / 12)], kw = [self xOf:440 * pow(2, (n - 69 + 0.5) / 12)] - x0;
        if (x0 < pl.origin.x || x0 > NSMaxX(pl) - 12 || kw * 12 < 26) continue;
        NSString *t = [NSString stringWithFormat:@"C%d", n / 12 - 1]; NSFont *cf = F(7, NSFontWeightHeavy);
        CGFloat tw = [t sizeWithAttributes:@{NSFontAttributeName: cf}].width + 3;
        [RGB(0xe6e3da, n >= 21 && n <= 108 ? 1 : 0.35) setFill]; [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x0 + 0.5, y + 0.5, tw, 9) xRadius:2 yRadius:2] fill];
        Text(t, NSMakePoint(x0 + 2, y + 0.5), cf, RGB(0x1a1a1a, 0.9), 0, 0);
    }
    for (int b = 0; b < EQ_NODES; b++) {
        if (BandOn(p, b) < 0.5f) continue;
        CGFloat x = [self xOf:BandHz(p, b)];
        if (x < pl.origin.x || x > NSMaxX(pl)) continue;
        NSRect o = NSMakeRect(x - 4, y + h * 0.5 - 4, 8, 8);
        [[BandColor(b) colorWithAlphaComponent:0.95] setFill]; [[NSBezierPath bezierPathWithOvalInRect:o] fill];
        [RGB(0x000000, 0.7) setStroke]; NSBezierPath *ob = [NSBezierPath bezierPathWithOvalInRect:o]; ob.lineWidth = 0.8; [ob stroke];
    }
}
// The edges of what solo lets through, from the same filter the audio uses (chain_band_sc): -3 dB points; 0 = the display's end.
- (void)soloEdges:(int)b p:(chain_params *)p lo:(double *)lo hi:(double *)hi {
    *lo = *hi = 0; if (!p) return;
    double hz = BandHz(p, b);
    if (b >= CHAIN_BANDS) return;                                        // the two cut nodes have no solo
    int t = BandShape(p, b);
    if (t == EQ_LOWSHELF || t == EQ_LOWCUT) { *hi = hz; return; }
    if (t == EQ_HIGHSHELF || t == EQ_HIGHCUT) { *lo = hz; return; }
    double q = t == EQ_TILT || t == EQ_FLATTILT ? 0.5 : fmax(p->eq_q[b], 0.3), a = 1 / (2 * q), r = sqrt(1 + a * a);
    *lo = hz * (r - a); *hi = hz * (r + a);
}
- (int)hit:(NSPoint)pt {
    chain_params *p = [self P]; if (!p) return -1;
    int best = -1; CGFloat bd = 12;
    for (int i = 0; i < EQ_NODES; i++) {
        if (BandOn(p, i) < 0.5f && ![_picked containsIndex:(NSUInteger)i]) continue;
        NSPoint q = [self node:i p:p]; CGFloat d = hypot(q.x - pt.x, q.y - pt.y); if (d < bd) { bd = d; best = i; }
    }
    return best;
}
- (int)hitRangeBar:(NSPoint)pt {
    chain_params *p = [self P]; if (!p) return -1;
    for (int i = 0; i < CHAIN_BANDS; i++) {
        if (BandOn(p, i) < 0.5f || !BandDyn(p, i)) continue;
        NSPoint q = [self node:i p:p]; double lim = [self curRange] * 1.15;
        CGFloat ry = [self yOf:fmax(fmin((p->eq_db[i] + p->eq_range[i]) * p->eq_scale / 100, lim), -lim)], d = ry < q.y ? -1 : 1;
        CGFloat t = (pt.y - ry) * d;                                     // how far past the tip, away from the dot
        if (fabs(pt.x - q.x) < 8 && t >= -4 && t <= 11) return i;        // the tip and its ▲▼ just past it
    }
    return -1;
}
- (int)hitPiano:(NSPoint)pt {
    chain_params *p = [self P]; if (!p || !self.piano || pt.y > [self stripH]) return -1;
    int best = -1; CGFloat bd = 7;
    for (int b = 0; b < EQ_NODES; b++) { if (BandOn(p, b) < 0.5f) continue; CGFloat d = fabs([self xOf:BandHz(p, b)] - pt.x); if (d < bd) { bd = d; best = b; } }
    return best;
}
- (BOOL)nearCurve:(NSPoint)pt {
    chain_params *p = [self P]; if (!p) return NO;
    static double band[EQ_NODES][EQ_PTS + 1], tot[EQ_PTS + 1], live[EQ_PTS + 1];
    [self curves:p band:band total:tot live:live];
    NSRect pl = self.plot; int i = (int)lround((pt.x - pl.origin.x) / pl.size.width * EQ_PTS);
    if (i < 0 || i > EQ_PTS) return NO;
    double lim = [self curRange] * 1.15;                                // the curve as drawn: held at the display's edge
    return fabs([self yOf:fmin(fmax(tot[i], -lim), lim)] - pt.y) < 5;
}
- (double)curveAt:(double)hz {
    chain_params *p = [self P]; if (!p) return 0;
    double t = 0, w = 2 * M_PI * fmin(hz, 23900) / 48000;
    for (int b = 0; b < EQ_NODES; b++) {
        if (!BandAct(p, b)) continue;
        chain_bandf f; [self design:p node:b live:NO into:&f]; t += 20 * log10(BandMagCS(&f, cos(w), sin(w), cos(2 * w), sin(2 * w)) + 1e-12);
    }
    return t;
}
- (void)set:(NSString *)k v:(float)v { if (self.changed) self.changed(k, v); }
- (void)grouped:(void (^)(void))b { if (self.group) self.group(b); else b(); }
- (void)pick:(int)i { if (i != self.sel || _picked.count != (i < 0 ? 0 : 1)) { self.sel = i; if (i >= 0) { [_picked removeAllIndexes]; [_picked addIndex:(NSUInteger)i]; } if (self.selChanged) self.selChanged(i); } }
- (void)selectSet:(NSIndexSet *)s {
    chain_params *p = [self P];
    [_picked removeAllIndexes]; [_picked addIndexes:s];
    int first = -1; double lo = 1e9;                                     // the card shows the lowest one
    for (NSUInteger i = s.firstIndex; i != NSNotFound; i = [s indexGreaterThanIndex:i]) if (p && BandHz(p, (int)i) < lo) { lo = BandHz(p, (int)i); first = (int)i; }
    _sel = first;
    if (self.selChanged) self.selChanged(first);
    [self setNeedsDisplay:YES];
}
// Bands on the display in frequency order.
- (NSArray<NSNumber *> *)ordered {
    chain_params *p = [self P]; NSMutableArray *a = [NSMutableArray array];
    for (int b = 0; p && b < EQ_NODES; b++) if (BandOn(p, b) > 0.5f || b == self.sel) [a addObject:@(b)];
    [a sortUsingComparator:^NSComparisonResult(NSNumber *x, NSNumber *y) { return BandHz(p, x.intValue) < BandHz(p, y.intValue) ? NSOrderedAscending : NSOrderedDescending; }];
    return a;
}
- (int)neighbour:(int)i dir:(int)d {
    NSArray *o = [self ordered]; if (!o.count) return -1;
    NSUInteger k = [o indexOfObject:@(i)];
    if (k == NSNotFound) return [o[0] intValue];
    return [o[(k + o.count + d) % o.count] intValue];
}
// Where a double-click makes what: cuts at the far ends, a notch in the far low area, a bell elsewhere.
// The shape a new band gets from where it is made, as in Pro-Q 3: on the yellow curve a bell, or a shelf at its ends (as when dragging
// the curve); away from it a cut in the far left / right, a notch low in the display, else a bell.
static int CurveShape(double hz) { return hz < 70 ? EQ_LOWSHELF : hz > 9000 ? EQ_HIGHSHELF : EQ_BELL; }
- (int)shapeAt:(NSPoint)pt {
    NSRect pl = self.plot; double hz = [self hzOf:pt.x];
    if ([self nearCurve:pt]) return CurveShape(hz);
    if (pt.x < pl.origin.x + pl.size.width * 0.05) return EQ_LOWCUT;    // the far edges only (it was "below 20 Hz", a sixth of the 5 Hz display)
    if (pt.x > NSMaxX(pl) - pl.size.width * 0.05) return EQ_HIGHCUT;
    if (pt.y < pl.origin.y + pl.size.height * 0.1) return EQ_NOTCH;
    return EQ_BELL;
}
- (void)clearBand:(int)b {                                             // every key of the band back to its default
    NSString *pre = [NSString stringWithFormat:@"eq%d.", b + 1];
    for (size_t k = 0; k < CHAIN_NKEYS; k++) if (!strncmp(kChainKeys[k].key, pre.UTF8String, pre.length))
        [self set:@(kChainKeys[k].key) v:kChainKeys[k].def];
}
- (int)newBand:(int)ty hz:(double)hz db:(float)db q:(float)q dynamic:(BOOL)dyn {
    chain_params *p = [self P]; if (!p) return -1;
    int b = FreeBand(p); if (b < 0) return -1;
    [self grouped:^{
        [self clearBand:b];
        [self set:BandKey(b, @"type") v:ty];
        [self set:BandKey(b, @"hz") v:ValOf(KeyInfo(BandKey(b, @"hz")), U_HZ, FracOf(KeyInfo(BandKey(b, @"hz")), U_HZ, (float)fmin(fmax(hz, 5), 30000)))];
        [self set:BandKey(b, @"q") v:ty == EQ_LOWSHELF || ty == EQ_HIGHSHELF || ty == EQ_TILT ? 0.7071f : q];
        [self set:BandKey(b, @"db") v:0];                                // a free band's factory gain is not 0 for bands 1-6
        if (chain_has_gain(ty)) {
            float g = roundf(fmaxf(fminf(db, 30), -30) * 10) / 10;
            if (dyn && chain_can_dyn(ty)) { [self set:BandKey(b, @"range") v:fabsf(g) < 0.5f ? -6 : g]; [self set:BandKey(b, @"auto") v:1]; }
            else [self set:BandKey(b, @"db") v:g];
        }
        [self set:BandKey(b, @"on") v:1];
    }];
    return b;
}
- (int)createAt:(NSPoint)pt dynamic:(BOOL)dyn {
    int ty = [self shapeAt:pt];
    int b = [self newBand:ty hz:[self hzOf:pt.x] db:(float)[self dbOf:pt.y] q:ty == EQ_NOTCH ? 4 : 1 dynamic:dyn];
    if (b >= 0) [self pick:b];
    return b;
}
- (void)deleteBands:(NSIndexSet *)s {
    NSIndexSet *c = [s copy];
    [self grouped:^{
        for (NSUInteger i = c.firstIndex; i != NSNotFound; i = [c indexGreaterThanIndex:i]) {
            if ((int)i >= CHAIN_BANDS) [self set:BandKey((int)i, @"on") v:0]; else [self clearBand:(int)i];
        }
    }];
    [self pick:-1];
    [self setNeedsDisplay:YES];
}
- (NSIndexSet *)targets:(int)h { return [_picked containsIndex:(NSUInteger)h] ? [_picked copy] : [NSIndexSet indexSetWithIndex:(NSUInteger)h]; }
- (void)cycleShape:(int)h {
    chain_params *p = [self P]; if (!p || h >= CHAIN_BANDS) return;
    int cur = BandShape(p, h), k = 0; for (int i = 0; i < EQ_TYPES; i++) if (kShapeOrder[i] == cur) k = i;
    [self set:BandKey(h, @"type") v:kShapeOrder[(k + 1) % EQ_TYPES]];
}
- (void)cycleSlope:(int)h {
    chain_params *p = [self P]; if (!p) return;
    int ty = BandShape(p, h), n = ty == EQ_LOWCUT || ty == EQ_HIGHCUT ? N_SLOPES : N_SLOPES - 1, k = 0;
    for (int i = 0; i < n; i++) if (kSlopes[i] <= BandSlope(p, h) + 0.1f) k = i;
    [self set:BandKey(h, @"slope") v:kSlopes[(k + 1) % n]];
}
// ---- Spectrum Grab
- (BOOL)grabbing { return _mode == 5 || _permGrab || _grabHover; }
- (void)setGrab:(BOOL)on { _grabHover = on; if (!on) _permGrab = NO; [self setNeedsDisplay:YES]; }
- (BOOL)overSpectrum:(NSPoint)pt {
    const float *s = self.showSpec && self.spec ? self.spec : self.showPre ? self.pre : NULL;
    if (!s || self.specN < 2 || !NSPointInRect(pt, self.plot)) return NO;
    double hz = [self hzOf:pt.x]; int i = (int)floor(log(hz / EQ_F0) / log(EQ_F1 / EQ_F0) * self.specN);   // the analyser's own points (SpecF)
    if (i < 0 || i >= self.specN) return NO;
    return pt.y < [self specY:s[i]] + 6 && s[i] > -self.anaRange + 6;
}
- (void)grabTimer { if (_inside && _hover < 0 && _mode == 0 && self.grabOn && [self overSpectrum:_mouse]) [self setGrab:YES]; }
- (int)grabPeak:(int)bin {
    const float *s = self.showSpec && self.spec ? self.spec : self.pre; if (!s) return -1;
    int lo = bin, hi = bin;                                              // Q from where the peak falls 3 dB away
    while (lo > 0 && s[lo] > s[bin] - 3) lo--;
    while (hi < self.specN - 1 && s[hi] > s[bin] - 3) hi++;
    double f = [self specHz:bin], bw = [self specHz:hi] - [self specHz:lo];
    float q = (float)fmin(fmax(f / fmax(bw, 1), 0.5), 12);
    return [self newBand:EQ_BELL hz:f db:0 q:q dynamic:NO];
}
// ---- text entry ("2k", "A4", "C#2+13", "2x", "50%")
- (BOOL)enter:(NSString *)t field:(int)f band:(int)b {
    chain_params *p = [self P]; if (!p || !t.length) return NO;
    NSString *key = BandKey(b, f == 0 ? @"hz" : f == 1 ? @"db" : @"q");
    const chain_key *ki = KeyInfo(key); if (!ki) return NO;
    Unit u = f == 0 ? U_HZ : f == 1 ? U_DB : U_Q;
    NSString *c = [t stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    float v;
    if ([c hasSuffix:@"%"]) v = ValOf(ki, u, Parse(U_PCT, c));
    else v = Parse(u, c);
    if (!isfinite(v) || (u != U_DB && v <= 0)) return NO;
    [self set:key v:fminf(fmaxf(v, ki->min), ki->max)];
    if (self.moved) self.moved();
    [self setNeedsDisplay:YES];
    return YES;
}
- (void)openEntry:(int)b field:(int)f {
    chain_params *p = [self P]; if (!p) return;
    if (b >= CHAIN_BANDS) f = 0;
    else if (f == 1 && !chain_has_gain(BandShape(p, b))) f = 2;
    _entryBand = b; _entryField = f; _boxBand = b;
    if (!_entry) {
        _entry = [[NSTextField alloc] initWithFrame:NSZeroRect];
        _entry.font = FM(10, NSFontWeightSemibold); _entry.bezeled = NO; _entry.drawsBackground = YES;
        _entry.backgroundColor = RGB(0x1c1d1f, 1); _entry.textColor = RGB(0xffffff, 1); _entry.focusRingType = NSFocusRingTypeNone;
        _entry.delegate = self; [self addSubview:_entry];
    }
    float v = f == 0 ? BandHz(p, b) : f == 1 ? p->eq_db[b] : p->eq_q[b];
    _entry.stringValue = f == 0 ? (v >= 1000 ? [NSString stringWithFormat:@"%gk", roundf(v / 10) / 100] : [NSString stringWithFormat:@"%g", roundf(v * 10) / 10])
                                : [NSString stringWithFormat:@"%g", roundf(v * 100) / 100];
    NSPoint q = [self node:b p:p];
    NSRect r = NSMakeRect(q.x - 40, q.y + 12, 80, 18);
    if (NSMaxY(r) > NSMaxY(self.plot)) r.origin.y = q.y - 30;
    r.origin.x = fmin(fmax(r.origin.x, self.plot.origin.x), NSMaxX(self.plot) - 80);
    _entry.frame = r; _entry.hidden = NO;
    _entry.placeholderString = f == 0 ? @"Hz · 2k · A4" : f == 1 ? @"dB · 2x" : @"Q";
    [self.window makeFirstResponder:_entry];
    [_entry selectText:nil];
}
- (void)closeEntry:(BOOL)commit {
    if (!_entry || _entry.hidden) return;
    if (commit) [self enter:_entry.stringValue field:_entryField band:_entryBand];
    _entry.hidden = YES; _entryBand = -1;
    [self.window makeFirstResponder:self];
    [self setNeedsDisplay:YES];
}
- (BOOL)control:(NSControl *)c textView:(NSTextView *)tv doCommandBySelector:(SEL)cmd {
    (void)c; (void)tv;
    if (cmd == @selector(insertTab:) || cmd == @selector(insertBacktab:)) {     // Tab: on to the next value
        int b = _entryBand, f = _entryField; [self enter:_entry.stringValue field:f band:b];
        chain_params *p = [self P]; BOOL gain = p && b < CHAIN_BANDS && chain_has_gain(BandShape(p, b));
        int d = cmd == @selector(insertTab:) ? 1 : 2;
        int nf = b >= CHAIN_BANDS ? 0 : (f + d) % 3; if (nf == 1 && !gain) nf = (nf + d) % 3;
        [self openEntry:b field:nf];
        return YES;
    }
    if (cmd == @selector(cancelOperation:)) { [self closeEntry:NO]; return YES; }
    if (cmd == @selector(insertNewline:)) { [self closeEntry:YES]; return YES; }
    return NO;
}
- (void)controlTextDidEndEditing:(NSNotification *)n { (void)n; if (_entry && !_entry.hidden) [self closeEntry:YES]; }
// ---- mouse
- (void)pickRange:(NSMenuItem *)m { self.range = (float)m.tag; if (self.rangeChanged) self.rangeChanged(self.range); if (self.moved) self.moved(); }
- (void)mouseDown:(NSEvent *)e {
    NSPoint pt = [self convertPoint:e.locationInWindow fromView:nil];
    chain_params *p = [self P]; if (!p) return;
    [self closeEntry:YES];
    [self.window makeFirstResponder:self];
    NSEventModifierFlags mf = e.modifierFlags;
    BOOL cmd = (mf & NSEventModifierFlagCommand) != 0, opt = (mf & NSEventModifierFlagOption) != 0, sh = (mf & NSEventModifierFlagShift) != 0;
    _down = pt; _virt = pt; _last = pt; _press = pt; _dragMoved = NO; _axis = 0; _newBand = NO; _dragR = 0; _dragR = [self curRange];
    if (NSPointInRect(pt, _rangeHit)) {
        NSMenu *m = [NSMenu new];
        for (int i = 0; i < 4; i++) {
            NSMenuItem *it = [m addItemWithTitle:[NSString stringWithFormat:@"± %g dB", kRanges[i]] action:@selector(pickRange:) keyEquivalent:@""];
            it.target = self; it.tag = (NSInteger)kRanges[i]; it.state = fabsf(self.range - kRanges[i]) < 0.1f;
        }
        [m popUpMenuPositioningItem:nil atLocation:NSMakePoint(_rangeHit.origin.x, _rangeHit.origin.y) inView:self];
        return;
    }
    NSRect pl = self.plot;
    if (pt.y < pl.origin.y) {                                            // the scale strip: piano keys, or zoom
        int pb = [self hitPiano:pt];
        if (pb >= 0) {
            _pianoBand = pb; _mode = 7;
            [self set:BandKey(pb, @"hz") v:(float)fmin(fmax(QuantNote(BandHz(p, pb)), 5), 30000)];
            [self pick:pb];
            if (self.moved) self.moved();
            [self setNeedsDisplay:YES]; return;
        }
        if (e.clickCount == 2) { [self resetZoom]; return; }
        _mode = 3; _zoomHz = [self hzOf:pt.x]; _z0 = _f0; _z1 = _f1;
        return;
    }
    if (_strip >= 0 && NSPointInRect(pt, _stripRect)) {                  // a shape picked from the strip
        int b = _strip;
        for (int k = 0; k < EQ_TYPES; k++) if (NSPointInRect(pt, _stripBtn[k])) {
            if (![_picked containsIndex:(NSUInteger)b]) [self pick:b];
            int t = kShapeOrder[k];
            [self grouped:^{ [self eachPicked:^(int x) { if (x < CHAIN_BANDS) [self set:BandKey(x, @"type") v:t]; }]; }];
            _strip = -1; if (self.selChanged && b == self.sel) self.selChanged(b);
        }
        [self setNeedsDisplay:YES]; return;
    }
    int stripWas = _strip; _strip = -1;                                  // any other click closes the strip
    if (!NSIsEmptyRect(_boxRect) && NSPointInRect(pt, _boxRect) && _boxBand >= 0) {   // the value display
        int b = _boxBand;
        if (NSPointInRect(pt, _btn[0])) { [self set:ActKey(b) v:BandAct(p, b) ? 0 : 1]; [self setNeedsDisplay:YES]; return; }
        if (NSPointInRect(pt, _btn[1])) {                                 // the row of shape pictures (Pro-Q 3); a second click closes it
            if (![_picked containsIndex:(NSUInteger)b]) [self pick:b];
            _strip = stripWas == b ? -1 : b;
            if (self.selChanged && b == self.sel) self.selChanged(b);
            [self setNeedsDisplay:YES]; return;
        }
        if (NSPointInRect(pt, _btn[2])) { _soloBand = b; _mode = 6; _soloPt = pt; _hz0[b] = BandHz(p, b); _q0[b] = b < CHAIN_BANDS ? p->eq_q[b] : 1; _solo0 = p->eq_sololvl; if (self.solo) self.solo(b, YES); [self setNeedsDisplay:YES]; return; }
        if (NSPointInRect(pt, _btn[3])) { [self deleteBands:[NSIndexSet indexSetWithIndex:(NSUInteger)b]]; _boxBand = -1; return; }
        if (NSPointInRect(pt, _btn[4])) { if (![_picked containsIndex:(NSUInteger)b]) [self pick:b]; [NSMenu popUpContextMenu:[self bandMenu:b] withEvent:e forView:self]; return; }
        for (int f = 0; f < 3; f++) if (NSPointInRect(pt, _field[f]) && e.clickCount == 2) { [self openEntry:b field:f]; return; }
    }
    int h = [self hit:pt];
    if (h < 0 && _boxBand >= 0 && [self inTent:pt]) h = _boxBand;       // the coloured area round the dot is the band too (Pro-Q 3)
    if (h < 0) {
        int rb = [self hitRangeBar:pt];
        if (rb >= 0) { if (![_picked containsIndex:(NSUInteger)rb]) [self pick:rb]; _rangeBand = rb; _mode = 4; [self snapshot]; return; }
    }
    if (h < 0 && self.grabbing) {                                        // Spectrum Grab: a peak becomes a bell
        for (NSNumber *n in [self peaks]) {
            const float *s = self.showSpec && self.spec ? self.spec : self.pre; int i = n.intValue;
            if (hypot([self xOf:[self specHz:i]] - pt.x, [self specY:s[i]] - pt.y) < 10) {
                int b = [self grabPeak:i];
                if (b < 0) return;
                [self pick:b]; _drag = b; _mode = 5; _newBand = YES; [self snapshot];
                _virt = [self node:b p:p]; _down = _virt;
                return;
            }
        }
        if (_permGrab) { [self setGrab:NO]; return; }                    // a click beside the peaks ends it
    }
    if (h < 0) {
        if (e.clickCount == 2 || (cmd && !sh)) {                         // a new band: double-click or ⌘-click (⌥: dynamic)
            int b = [self createAt:pt dynamic:opt];
            if (b >= 0) { _drag = b; _hover = b; _mode = 1; _newBand = YES; [self snapshot]; _virt = [self node:b p:p]; _down = _virt; }
            [self setNeedsDisplay:YES]; return;
        }
        if ([self nearCurve:pt] && FreeBand(p) >= 0) {                   // drag the yellow curve: a new band (shelves at the ends)
            double hz = [self hzOf:pt.x];
            int b = [self newBand:CurveShape(hz) hz:hz db:0 q:1 dynamic:NO];
            if (b >= 0) {
                [self pick:b]; _drag = b; _mode = 1; _newBand = YES; _dynNew = opt; [self snapshot];
                _virt = pt; _down = pt;
            }
            [self setNeedsDisplay:YES]; return;
        }
        _mode = 2; _rubber = NSMakeRect(pt.x, pt.y, 0, 0);
        if (self.grabOn && (self.showSpec || self.showPre)) [self performSelector:@selector(holdGrab) withObject:nil afterDelay:0.6];
        return;
    }
    if (opt && cmd) { [self grouped:^{ for (NSNumber *x in [self arr:[self targets:h]]) [self cycleShape:x.intValue]; }]; if (self.selChanged) self.selChanged(self.sel); [self setNeedsDisplay:YES]; return; }
    if (opt && sh) { [self grouped:^{ for (NSNumber *x in [self arr:[self targets:h]]) [self cycleSlope:x.intValue]; }]; [self setNeedsDisplay:YES]; return; }
    if (opt || cmd) {                                                    // ⌥ / ⌘: a click (bypass / selection) or a drag (one axis / Q), decided on release
        _clickBand = h; _clickMods = opt ? 1 : 2;
        _drag = h; _mode = 1; [self snapshot];
        _virt = [self node:h p:p]; _down = _virt; _last = pt;
        [self setNeedsDisplay:YES]; return;
    }
    if (sh && self.sel >= 0) {                                           // ⇧-click: everything between, in display order
        NSArray *o = [self ordered]; NSUInteger a = [o indexOfObject:@(self.sel)], b = [o indexOfObject:@(h)];
        if (a != NSNotFound && b != NSNotFound) {
            NSMutableIndexSet *s = [NSMutableIndexSet indexSet];
            for (NSUInteger k = MIN(a, b); k <= MAX(a, b); k++) [s addIndex:[o[k] unsignedIntegerValue]];
            [self selectSet:s]; return;
        }
    }
    if (e.clickCount == 2) { [self openEntry:h field:0]; return; }       // double-click a dot: type the values
    if (![_picked containsIndex:(NSUInteger)h]) [self pick:h];
    else if (h != self.sel) { _sel = h; if (self.selChanged) self.selChanged(h); }
    _drag = h; _mode = 1; [self snapshot];
    _virt = [self node:h p:p]; _down = _virt; _last = pt;
    [self setNeedsDisplay:YES];
}
- (NSArray<NSNumber *> *)arr:(NSIndexSet *)s { NSMutableArray *a = [NSMutableArray array]; for (NSUInteger i = s.firstIndex; i != NSNotFound; i = [s indexGreaterThanIndex:i]) [a addObject:@(i)]; return a; }
- (void)snapshot {                                                       // the values a drag starts from
    chain_params *p = [self P]; if (!p) return;
    for (int b = 0; b < EQ_NODES; b++) {
        _hz0[b] = BandHz(p, b);
        _db0[b] = b < CHAIN_BANDS ? p->eq_db[b] : 0; _q0[b] = b < CHAIN_BANDS ? p->eq_q[b] : 1; _rg0[b] = b < CHAIN_BANDS ? p->eq_range[b] : 0;
    }
}
- (void)holdGrab { if (_mode == 2 && !_dragMoved) { _permGrab = YES; _mode = 0; [self setNeedsDisplay:YES]; } }
// The shape button in the value display: pick from a list that shows each choice, instead of stepping through them.
- (NSMenu *)bandMenu:(int)h {
    chain_params *p = [self P];
    NSMenu *m = [NSMenu new];
    if (h < CHAIN_BANDS) {                                               // shapes fold into a submenu, as in Pro-Q 3: the box's row already shows them all
        NSMenuItem *fi = [m addItemWithTitle:SS(@"Форма", @"Shape") action:nil keyEquivalent:@""];
        NSMenu *fm = [NSMenu new];
        for (int k = 0; k < EQ_TYPES; k++) {
            int t = kShapeOrder[k];
            NSMenuItem *it = [fm addItemWithTitle:ShapeName(t) action:@selector(menuType:) keyEquivalent:@""];
            it.target = self; it.tag = t; it.state = BandShape(p, h) == t; MenuImage(it, ResponseImage(t, t == BandShape(p, h) ? BandSlope(p, h) : (t == EQ_LOWCUT || t == EQ_HIGHCUT) ? 24 : 12));
        }
        fi.submenu = fm;
    }
    NSMenuItem *sl = [m addItemWithTitle:SS(@"Крутизна", @"Slope") action:nil keyEquivalent:@""];
    NSMenu *sm = [NSMenu new]; int ty = BandShape(p, h);
    for (int k = 0; k < N_SLOPES; k++) {
        if (kSlopes[k] >= EQ_BRICKWALL && ty != EQ_LOWCUT && ty != EQ_HIGHCUT) continue;
        NSMenuItem *it = [sm addItemWithTitle:SlopeName(kSlopes[k]) action:@selector(menuSlope:) keyEquivalent:@""];
        it.target = self; it.tag = (NSInteger)kSlopes[k]; it.state = fabsf(BandSlope(p, h) - kSlopes[k]) < 0.1f; MenuImage(it, ResponseImage(ty, kSlopes[k]));
    }
    sl.submenu = sm;
    if (h < CHAIN_BANDS && self.stereo) {
        NSMenuItem *pi = [m addItemWithTitle:SS(@"Стерео", @"Stereo placement") action:nil keyEquivalent:@""];
        NSMenu *pm = [NSMenu new];
        NSArray *pn = @[SS(@"Оба канала", @"Stereo"), SS(@"Левый", @"Left"), SS(@"Правый", @"Right"), SS(@"Середина (M)", @"Mid"), SS(@"Бока (S)", @"Side")];
        for (int k = 0; k < EQ_PLACES; k++) { NSMenuItem *it = [pm addItemWithTitle:pn[k] action:@selector(menuPlace:) keyEquivalent:@""]; it.target = self; it.tag = k; it.state = (int)(p->eq_place[h] + 0.5f) == k; }
        pi.submenu = pm;
    }
    if (h < CHAIN_BANDS && chain_can_dyn(ty)) {
        [m addItem:NSMenuItem.separatorItem];
        BOOL dy = BandDyn(p, h);
        NSMenuItem *it = [m addItemWithTitle:dy ? SS(@"Сделать статичной", @"Make static") : SS(@"Сделать динамической", @"Make dynamic") action:@selector(menuDyn:) keyEquivalent:@""];
        it.target = self; it.tag = h;
        if (dy) {
            it = [m addItemWithTitle:SS(@"Авто-порог", @"Auto threshold") action:@selector(menuFlag:) keyEquivalent:@""]; it.target = self; it.representedObject = @"auto"; it.state = p->eq_auto[h] > 0.5f;
            it = [m addItemWithTitle:SS(@"Обойти динамику", @"Bypass dynamics") action:@selector(menuFlag:) keyEquivalent:@""]; it.target = self; it.representedObject = @"dynoff"; it.state = p->eq_dynoff[h] > 0.5f;
        }
    }
    if (h < CHAIN_BANDS && chain_has_gain(ty)) {
        if (!chain_can_dyn(ty)) [m addItem:NSMenuItem.separatorItem];
        NSMenuItem *it = [m addItemWithTitle:SS(@"Перевернуть усиление", @"Invert gain") action:@selector(menuInvert:) keyEquivalent:@""]; it.target = self;
        if (ty == EQ_BELL) { it = [m addItemWithTitle:SS(@"Связь усиления и Q (как аналог)", @"Gain-Q interaction") action:@selector(menuFlag:) keyEquivalent:@""]; it.target = self; it.representedObject = @"gq"; it.state = p->eq_gq[h] > 0.5f; }
    }
    [m addItem:NSMenuItem.separatorItem];
    NSMenuItem *by = [m addItemWithTitle:SS(@"Обход полосы", @"Bypass band") action:@selector(menuBypass:) keyEquivalent:@""]; by.target = self; by.state = !BandAct(p, h);
    if (h < CHAIN_BANDS && self.stereo) {
        int pl = (int)(p->eq_place[h] + 0.5f);
        NSMenuItem *sp = [m addItemWithTitle:pl == EQ_MID || pl == EQ_SIDE ? SS(@"Разделить на M и S", @"Split into M and S") : SS(@"Разделить на L и R", @"Split into L and R") action:@selector(menuSplit:) keyEquivalent:@""]; sp.target = self;
    }
    NSMenuItem *of = [m addItemWithTitle:SS(@"Удалить полосу", @"Delete band") action:@selector(menuOff:) keyEquivalent:@""]; of.target = self;
    return m;
}
- (void)rightMouseDown:(NSEvent *)e {
    NSPoint pt = [self convertPoint:e.locationInWindow fromView:nil];
    int h = [self hit:pt]; chain_params *p = [self P];
    if (!p) return;
    if (h < 0) {                                                         // the background: display and analyser options
        NSMenu *m = [NSMenu new];
        NSMenuItem *z = [m addItemWithTitle:SS(@"Сбросить масштаб частот", @"Reset frequency zoom") action:@selector(resetZoom) keyEquivalent:@""]; z.target = self;
        NSMenuItem *pi = [m addItemWithTitle:SS(@"Клавиатура пианино", @"Piano display") action:@selector(menuPiano) keyEquivalent:@""]; pi.target = self; pi.state = self.piano;
        if (self.anaMenu) self.anaMenu(m);
        [NSMenu popUpContextMenu:m withEvent:e forView:self];
        return;
    }
    if (![_picked containsIndex:(NSUInteger)h]) [self pick:h];
    [NSMenu popUpContextMenu:[self bandMenu:h] withEvent:e forView:self];
}
- (void)menuPiano { self.piano = !self.piano; if (self.pianoChanged) self.pianoChanged(self.piano); if (self.moved) self.moved(); [self setNeedsDisplay:YES]; }
- (void)eachPicked:(void (^)(int b))f { NSIndexSet *s = [_picked copy]; [self grouped:^{ for (NSUInteger i = s.firstIndex; i != NSNotFound; i = [s indexGreaterThanIndex:i]) f((int)i); }]; if (self.selChanged) self.selChanged(self.sel); [self setNeedsDisplay:YES]; }
- (void)menuType:(NSMenuItem *)m { int t = (int)m.tag; [self eachPicked:^(int b) { if (b < CHAIN_BANDS) [self set:BandKey(b, @"type") v:t]; }]; }
- (void)menuSlope:(NSMenuItem *)m {
    float s = (float)m.tag; chain_params *p = [self P];
    [self eachPicked:^(int b) { int t = BandShape(p, b); [self set:BandKey(b, @"slope") v:s >= EQ_BRICKWALL && t != EQ_LOWCUT && t != EQ_HIGHCUT ? 96 : s]; }];
}
- (void)menuPlace:(NSMenuItem *)m { int k = (int)m.tag; [self eachPicked:^(int b) { if (b < CHAIN_BANDS) [self set:BandKey(b, @"place") v:k]; }]; }
- (void)menuDyn:(NSMenuItem *)m {
    chain_params *p = [self P]; BOOL make = !BandDyn(p, (int)m.tag);
    [self eachPicked:^(int b) {
        if (b >= CHAIN_BANDS || !chain_can_dyn(BandShape(p, b))) return;
        if (make) { [self set:BandKey(b, @"range") v:p->eq_db[b] > 0 ? -6 : 6]; [self set:BandKey(b, @"auto") v:1]; }
        else { [self set:BandKey(b, @"range") v:0]; [self set:BandKey(b, @"dynoff") v:0]; }
    }];
}
- (void)menuFlag:(NSMenuItem *)m {
    chain_params *p = [self P]; NSString *f = m.representedObject; float to = m.state ? 0 : 1; (void)p;
    [self eachPicked:^(int b) { if (b < CHAIN_BANDS) [self set:BandKey(b, f) v:to]; }];
}
- (void)menuInvert:(NSMenuItem *)m {
    (void)m; chain_params *p = [self P];
    [self eachPicked:^(int b) { if (b < CHAIN_BANDS) { [self set:BandKey(b, @"db") v:-p->eq_db[b]]; if (p->eq_range[b] != 0) [self set:BandKey(b, @"range") v:-p->eq_range[b]]; } }];
}
- (void)menuBypass:(NSMenuItem *)m { (void)m; chain_params *p = [self P]; float to = BandAct(p, self.sel >= 0 ? self.sel : 0) ? 0 : 1; [self eachPicked:^(int b) { [self set:ActKey(b) v:to]; }]; }
- (void)menuOff:(NSMenuItem *)m { (void)m; [self deleteBands:_picked]; }
- (void)menuSplit:(NSMenuItem *)m { (void)m; [self splitBands:_picked]; }
// Split: each selected band becomes two identical copies, one on Left and one on Right (Mid and Side if it was M or S), as in Pro-Q 3.
// One undo step; both copies end up selected. Bands that find no free slot stay as they are.
- (int)splitBands:(NSIndexSet *)set {
    chain_params *p = [self P]; __block int made = 0;
    NSMutableIndexSet *now = [NSMutableIndexSet indexSet];
    [self grouped:^{
        for (NSNumber *x in [self arr:set]) {
            int b = x.intValue; if (b >= CHAIN_BANDS || BandOn(p, b) < 0.5f) continue;
            int f = FreeBand(p); if (f < 0) break;
            const float v[] = {1, p->eq_act[b], p->eq_type[b], p->eq_hz[b], p->eq_db[b], p->eq_q[b], p->eq_slope[b], p->eq_range[b], p->eq_thr[b],
                               p->eq_auto[b], p->eq_dynoff[b], p->eq_gq[b]};
            NSArray *ks = @[@"on", @"act", @"type", @"hz", @"db", @"q", @"slope", @"range", @"thr", @"auto", @"dynoff", @"gq"];
            for (NSUInteger k = 0; k < ks.count; k++) [self set:BandKey(f, ks[k]) v:v[k]];
            int pl = (int)(p->eq_place[b] + 0.5f); BOOL ms = pl == EQ_MID || pl == EQ_SIDE;
            [self set:BandKey(b, @"place") v:ms ? EQ_MID : EQ_LEFT]; [self set:BandKey(f, @"place") v:ms ? EQ_SIDE : EQ_RIGHT];
            [now addIndex:(NSUInteger)b]; [now addIndex:(NSUInteger)f]; made++;
        }
    }];
    if (made) [self selectSet:now];
    [self setNeedsDisplay:YES];
    return made;
}
- (void)mouseDragged:(NSEvent *)e {
    NSPoint pt = [self convertPoint:e.locationInWindow fromView:nil];
    chain_params *p = [self P]; if (!p) return;
    NSEventModifierFlags mf = e.modifierFlags;
    BOOL fine = (mf & NSEventModifierFlagShift) != 0, cmd = (mf & NSEventModifierFlagCommand) != 0, opt = (mf & NSEventModifierFlagOption) != 0;
    CGFloat k = fine ? 0.25 : 1;
    _virt.x += (pt.x - _last.x) * k; _virt.y += (pt.y - _last.y) * k; _last = pt;   // ⇧ mid-drag slows it from here on
    if (hypot(pt.x - _press.x, pt.y - _press.y) > 2) { _dragMoved = YES; [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(holdGrab) object:nil]; }
    NSRect pl = self.plot;
    if ((_mode == 1 || _mode == 4 || _mode == 5) && _dragR > 0) {        // the range opened up: start the drag again from here,
        float rn = [self shownRange:p];                                  // or the same mouse height would jump to another value
        if (fabsf(rn - _dragR) > 0.01f) {
            _dragR = rn; _down = _virt;
            for (int b = 0; b < EQ_NODES; b++) {
                _hz0[b] = BandHz(p, b);
                _db0[b] = b < CHAIN_BANDS ? p->eq_db[b] : 0; _q0[b] = b < CHAIN_BANDS ? p->eq_q[b] : 1; _rg0[b] = b < CHAIN_BANDS ? p->eq_range[b] : 0;
            }
            [self setNeedsDisplay:YES]; return;
        }
    }
    switch (_mode) {
    case 2: {                                                            // selection rectangle
        _rubber = NSMakeRect(fmin(_down.x, pt.x), fmin(_down.y, pt.y), fabs(pt.x - _down.x), fabs(pt.y - _down.y));
        NSMutableIndexSet *s = [NSMutableIndexSet indexSet];
        for (int b = 0; b < EQ_NODES; b++) if (BandOn(p, b) > 0.5f && NSPointInRect([self node:b p:p], _rubber)) [s addIndex:(NSUInteger)b];
        if (![s isEqualToIndexSet:_picked]) [self selectSet:s];
        [self setNeedsDisplay:YES]; return;
    }
    case 3: {                                                            // the scale: up / down zooms at the clicked frequency, sideways moves
        double span0 = log(_z1 / _z0), span = span0 * exp((pt.y - _down.y) * 0.012);
        span = fmin(fmax(span, log(2)), log(EQ_F1 / EQ_F0));
        double frac = log(_zoomHz / _z0) / span0;                        // keep the clicked frequency under the mouse
        double a = _zoomHz / exp(frac * span);
        a /= exp((pt.x - _down.x) / pl.size.width * span);
        [self zoomTo:a :a * exp(span)];
        return;
    }
    case 4: {                                                            // the dynamic range bar
        float d = (float)([self dbOf:_virt.y] - [self dbOf:_down.y]);
        NSIndexSet *s = [self targets:_rangeBand];
        for (NSUInteger i = s.firstIndex; i != NSNotFound; i = [s indexGreaterThanIndex:i])
            if ((int)i < CHAIN_BANDS && BandDyn(p, (int)i)) [self set:BandKey((int)i, @"range") v:roundf(fminf(fmaxf(_rg0[i] + d, -30), 30) * 10) / 10];
        if (self.moved) self.moved(); [self setNeedsDisplay:YES]; return;
    }
    case 6: {                                                            // solo, as in Pro-Q 3: sideways moves the band, up / down the listening level, ⌘ up / down = Q
        int b = _soloBand; if (b < 0) return;
        _soloPt = pt;
        double hz = _hz0[b] * pow(_f1 / _f0, (pt.x - _down.x) / pl.size.width);
        [self set:BandKey(b, @"hz") v:ValOf(KeyInfo(BandKey(b, @"hz")), U_HZ, FracOf(KeyInfo(BandKey(b, @"hz")), U_HZ, (float)hz))];
        CGFloat dy = pt.y - _down.y;
        if ((e.modifierFlags & NSEventModifierFlagCommand) && b < CHAIN_BANDS) [self set:BandKey(b, @"q") v:roundf(fminf(fmaxf(_q0[b] * expf((float)dy * 0.012f), 0.025f), 40) * 100) / 100];
        else [self set:@"eq.sololvl" v:roundf(fminf(fmaxf(_solo0 + (float)dy * 0.15f, -24), 24) * 2) / 2];
        if (self.moved) self.moved(); [self setNeedsDisplay:YES]; return;
    }
    case 7: {                                                            // piano: drag in whole notes
        int b = _pianoBand; if (b < 0) return;
        [self set:BandKey(b, @"hz") v:(float)fmin(fmax(QuantNote([self hzOf:pt.x]), 5), 30000)];
        if (self.moved) self.moved(); [self setNeedsDisplay:YES]; return;
    }
    case 1: case 5: break;
    default: return;
    }
    if (_drag < 0) return;
    CGFloat dx = _virt.x - _down.x, dy = _virt.y - _down.y;
    if (opt && !_newBand) {                                              // ⌥: one direction only, the first one moved in
        if (!_axis && hypot(dx, dy) > 4) _axis = fabs(dx) > fabs(dy) ? 1 : 2;
        if (_axis == 1) dy = 0; else if (_axis == 2) dx = 0; else { dx = 0; dy = 0; }
    }
    int m = _drag;
    double ratio = pow(_f1 / _f0, dx / pl.size.width);
    float g0 = _db0[m], gNew = (float)([self dbOf:[self yOf:g0 * p->eq_scale / 100] + dy] / fmax(p->eq_scale / 100, 0.01));
    NSIndexSet *s = [self targets:m];
    BOOL dynCreate = _newBand && _dynNew;
    for (NSUInteger i = s.firstIndex; i != NSNotFound; i = [s indexGreaterThanIndex:i]) {
        int b = (int)i;
        NSString *hk = BandKey(b, @"hz"); const chain_key *ki = KeyInfo(hk);
        [self set:hk v:ValOf(ki, U_HZ, FracOf(ki, U_HZ, (float)(_hz0[b] * ratio)))];
        if (b >= CHAIN_BANDS) continue;
        if (cmd) { [self set:BandKey(b, @"q") v:roundf(fminf(fmaxf(_q0[b] * expf((float)dy * 0.012f), 0.025f), 40) * 100) / 100]; continue; }   // ⌘: vertical = Q
        if (!chain_has_gain(BandShape(p, b))) {                          // no gain (cuts, notch, band pass): up / down = Q, as in Pro-Q 3
            // Q by the same share per point everywhere: following the bump instead made Q leap 0.7 → 1.2 in two points,
            // where a steep cut's bump hardly grows (screen recording 31.12, 21:44)
            float q = CutQ(p, b) ? CutQOf([self dbOf:[self yOf:CutQDb(_q0[b])] + dy]) : _q0[b] * expf((float)dy * 0.012f);
            if (BandSlope(p, b) > 6.01f || BandShape(p, b) == EQ_NOTCH || BandShape(p, b) == EQ_BANDPASS)
                [self set:BandKey(b, @"q") v:roundf(fminf(fmaxf(q, 0.025f), 40) * 100) / 100];
            continue;
        }
        if (dynCreate && b == m) { [self set:BandKey(b, @"range") v:roundf(fminf(fmaxf(gNew, -30), 30) * 10) / 10]; if (fabsf(gNew) > 0.3f) [self set:BandKey(b, @"auto") v:1]; continue; }
        float g = b == m ? gNew : fabsf(g0) > 0.3f ? _db0[b] * gNew / g0 : _db0[b] + (gNew - g0);   // others scale with the dragged one
        [self set:BandKey(b, @"db") v:roundf(fminf(fmaxf(g, -30), 30) * 10) / 10];
    }
    if (self.moved) self.moved();
    [self setNeedsDisplay:YES];
}
- (void)mouseUp:(NSEvent *)e {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(holdGrab) object:nil];
    BOOL cmd = (e.modifierFlags & NSEventModifierFlagCommand) != 0;
    if (_mode == 2 && !_dragMoved && !cmd) { [self pick:-1]; if (_grabHover && !_permGrab) [self setGrab:NO]; }
    if (_mode == 1 && _clickBand >= 0 && !_dragMoved) {
        int h = _clickBand; chain_params *p = [self P];
        if (_clickMods == 1 && p) {                                      // ⌥-click: bypass
            float to = BandAct(p, h) ? 0 : 1;
            [self grouped:^{ for (NSNumber *x in [self arr:[self targets:h]]) [self set:ActKey(x.intValue) v:to]; }];
        } else if (_clickMods == 2) {                                    // ⌘-click: add to / take out of the selection
            NSMutableIndexSet *s = [_picked mutableCopy];
            if ([s containsIndex:(NSUInteger)h]) [s removeIndex:(NSUInteger)h]; else [s addIndex:(NSUInteger)h];
            [self selectSet:s];
        }
    }
    _clickBand = -1;
    if (_mode == 6 && _soloBand >= 0) { if (self.solo) self.solo(_soloBand, NO); _soloBand = -1; }
    if (_mode == 5 && !_permGrab) [self setGrab:NO];
    _mode = 0; _drag = -1; _dragR = 0; _newBand = NO; _dynNew = NO; _pianoBand = -1; _rangeBand = -1;
    [self setNeedsDisplay:YES];
}
- (BOOL)inBox:(NSPoint)pt { return !NSIsEmptyRect(_boxRect) && (NSPointInRect(pt, _boxRect) || [_tent containsPoint:pt]); }
- (BOOL)inTent:(NSPoint)pt { return !NSIsEmptyRect(_boxRect) && !NSPointInRect(pt, _boxRect) && [_tent containsPoint:pt]; }
- (void)mouseMoved:(NSEvent *)e {
    _mouse = [self convertPoint:e.locationInWindow fromView:nil]; _inside = YES;
    int h = [self hit:_mouse];
    if (NSPointInRect(_mouse, _boxRect) || NSPointInRect(_mouse, _stripRect)) h = -1;   // the box sits over other dots: they don't take it from under it
    if (h < 0 && [self inBox:_mouse]) h = -1; else if (h < 0) _boxBand = -1;   // the box, its tent and the dot keep it up
    _hover = h;
    if (self.grabOn && _mode == 0 && h < 0) {                            // rest the mouse on the spectrum: Spectrum Grab
        BOOL over = [self overSpectrum:_mouse];
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(grabTimer) object:nil];
        if (over && !self.grabbing) [self performSelector:@selector(grabTimer) withObject:nil afterDelay:1.5];
        else if (!over && _grabHover && !_permGrab) [self setGrab:NO];
    }
    [self setNeedsDisplay:YES];
}
- (void)mouseEntered:(NSEvent *)e { (void)e; _inside = YES; }
- (void)mouseExited:(NSEvent *)e {
    (void)e; _hover = -1; _inside = NO; _boxBand = -1;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(grabTimer) object:nil];
    if (_grabHover && !_permGrab) [self setGrab:NO];
    [self setNeedsDisplay:YES];
}
- (void)keyDown:(NSEvent *)e {
    NSString *c = e.charactersIgnoringModifiers;
    unichar k = c.length ? [c characterAtIndex:0] : 0;
    if ((k == NSDeleteCharacter || k == NSBackspaceCharacter || k == NSDeleteFunctionKey) && _picked.count) { [self deleteBands:_picked]; return; }
    if (k == 27) { [self pick:-1]; [self setGrab:NO]; return; }
    if ((k == NSLeftArrowFunctionKey || k == NSRightArrowFunctionKey) && self.sel >= 0) { [self pick:[self neighbour:self.sel dir:k == NSLeftArrowFunctionKey ? -1 : 1]]; return; }
    if (e.keyCode == kKeyA && (e.modifierFlags & NSEventModifierFlagCommand)) {   // by the key's place: any layout
        chain_params *p = [self P]; NSMutableIndexSet *s = [NSMutableIndexSet indexSet];
        for (int b = 0; p && b < EQ_NODES; b++) if (BandOn(p, b) > 0.5f) [s addIndex:(NSUInteger)b];
        [self selectSet:s]; return;
    }
    [super keyDown:e];
}
- (void)scrollWheel:(NSEvent *)e {                                      // wheel: Q; ⌘ gain; ⌥ range; ⌘⌥ gain traded for range; ⇧ fine
    NSPoint pt = [self convertPoint:e.locationInWindow fromView:nil];
    float d = (float)e.scrollingDeltaY * (e.hasPreciseScrollingDeltas ? 1 : 8);
    if (_mode == 6 && _soloBand >= 0) {                                  // soloing (Pro-Q 3): the wheel widens or narrows what is heard
        int b = _soloBand; chain_params *p = [self P]; if (b >= CHAIN_BANDS || !p) return;
        if (e.modifierFlags & NSEventModifierFlagShift) d *= 0.25f;
        [self set:BandKey(b, @"q") v:roundf(fminf(fmaxf(p->eq_q[b] * expf(-d * 0.01f), 0.025f), 40) * 100) / 100];
        _q0[b] = p->eq_q[b]; _hz0[b] = BandHz(p, b); _solo0 = p->eq_sololvl; _down = _soloPt;   // a drag after it goes on from here
        if (self.moved) self.moved(); [self setNeedsDisplay:YES]; return;
    }
    if (pt.y < self.plot.origin.y) {                                     // over the scale: zoom at the mouse
        double hz = [self hzOf:pt.x], span = log(_f1 / _f0) * exp(-d * 0.01), frac = log(hz / _f0) / log(_f1 / _f0);
        double a = hz / exp(frac * span); [self zoomTo:a :a * exp(span)]; return;
    }
    int i = _hover >= 0 ? _hover : self.sel;
    chain_params *p = [self P];
    if (i < 0 || i >= CHAIN_BANDS || !p) return;
    NSEventModifierFlags mf = e.modifierFlags;
    BOOL cmd = (mf & NSEventModifierFlagCommand) != 0, opt = (mf & NSEventModifierFlagOption) != 0;
    if (mf & NSEventModifierFlagShift) d *= 0.25f;
    NSIndexSet *s = [self targets:i];
    for (NSUInteger j = s.firstIndex; j != NSNotFound; j = [s indexGreaterThanIndex:j]) {
        int b = (int)j; if (b >= CHAIN_BANDS) continue;
        int ty = BandShape(p, b);
        float dd = d * 0.05f;
        if (cmd && opt) { if (chain_can_dyn(ty)) { [self set:BandKey(b, @"db") v:roundf(fmaxf(fminf(p->eq_db[b] + dd, 30), -30) * 10) / 10]; [self set:BandKey(b, @"range") v:roundf(fmaxf(fminf(p->eq_range[b] - dd, 30), -30) * 10) / 10]; } }
        else if (opt) { if (chain_can_dyn(ty)) { float r0 = p->eq_range[b]; [self set:BandKey(b, @"range") v:roundf(fmaxf(fminf(r0 + dd, 30), -30) * 10) / 10]; if (r0 == 0) [self set:BandKey(b, @"auto") v:1]; } }
        else if (cmd) { if (chain_has_gain(ty)) [self set:BandKey(b, @"db") v:roundf(fmaxf(fminf(p->eq_db[b] + dd, 30), -30) * 10) / 10]; }
        else [self set:BandKey(b, @"q") v:roundf(fminf(fmaxf(p->eq_q[b] * expf(-d * 0.01f), 0.025f), 40) * 100) / 100];
    }
    if (![_picked containsIndex:(NSUInteger)i]) [self pick:i];
    if (self.moved) self.moved();
    if (self.selChanged) self.selChanged(self.sel);
    [self setNeedsDisplay:YES];
}
@end

// The floating panel of the selected band: a dark glass card edged in the band's colour.
@interface MKBandPop : NSView
@property int band;
@property CGFloat pointerX;          // where the dot is, in the card's own coordinates
@end
@implementation MKBandPop
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { (void)e; return YES; }
- (void)mouseDown:(NSEvent *)e { (void)e; }                              // a click on the card stays on the card
- (void)drawRect:(NSRect)d {
    (void)d;
    NSRect b = NSInsetRect(self.bounds, 0.5, 0.5); b.origin.y += 6; b.size.height -= 6;   // 6 pt on top for the pointer
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:b xRadius:7 yRadius:7];
    CGFloat px = fmin(fmax(self.pointerX, 16), self.bounds.size.width - 16);
    NSBezierPath *tip = [NSBezierPath bezierPath];                       // a small pointer up to the band's dot
    [tip moveToPoint:NSMakePoint(px - 7, b.origin.y + 1)]; [tip lineToPoint:NSMakePoint(px, 0.5)]; [tip lineToPoint:NSMakePoint(px + 7, b.origin.y + 1)]; [tip closePath];
    [p appendBezierPath:tip];
    CGContextRef g = NSGraphicsContext.currentContext.CGContext;
    CGContextSaveGState(g); CGContextSetShadowWithColor(g, CGSizeMake(0, -3), 10, RGB(0, 0.7).CGColor);
    [[[NSGradient alloc] initWithStartingColor:RGB(0x202224, 0.94) endingColor:RGB(0x141516, 0.94)] drawInBezierPath:p angle:-90];
    CGContextRestoreGState(g);
    [[BandColor(self.band) colorWithAlphaComponent:0.55] setStroke]; p.lineWidth = 1; [p stroke];
    [[BandColor(self.band) colorWithAlphaComponent:0.8] setFill]; FillOver(NSMakeRect(10, b.origin.y, self.bounds.size.width - 20, 2));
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
        else TextMid(self.titles[i], NSMidX(sr), NSMidY(sr), F(9, NSFontWeightBold), c, 1, 0.5);
    }
}
- (void)mouseDown:(NSEvent *)e {
    NSPoint pt = [self convertPoint:e.locationInWindow fromView:nil];
    for (NSUInteger i = 0; i < self.titles.count; i++)
        if (NSPointInRect(pt, [self seg:i])) { self.value = self.values[i].floatValue; if (self.changed) self.changed(self.key, self.value); return; }
}
@end

// ---- a value picked from a menu ("Bell ▾"): band shape, slope, stereo placement
@interface MKPick : NSView
@property (copy) NSString *key;
@property (strong) NSArray<NSString *> *titles;
@property (strong) NSArray<NSNumber *> *values;
@property BOOL shapes;                        // values are EQ shapes: draw their pictures
@property (nonatomic) float value;
@property (copy) BOOL (^offer)(float v);      // which values the menu offers right now (nil: all)
@property (copy) void (^changed)(NSString *key, float v);
@end
@implementation MKPick
- (BOOL)acceptsFirstMouse:(NSEvent *)e { (void)e; return YES; }
- (void)setValue:(float)v { if (_value != v) { _value = v; [self setNeedsDisplay:YES]; } }
- (NSUInteger)cur { NSUInteger k = 0; float bd = 1e9; for (NSUInteger i = 0; i < self.values.count; i++) { float d = fabsf(self.values[i].floatValue - self.value); if (d < bd) { bd = d; k = i; } } return k; }
- (void)drawRect:(NSRect)r {
    (void)r;
    NSRect b = self.bounds;
    NSBezierPath *slot = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 0.5, 0.5) xRadius:5 yRadius:5];
    [[[NSGradient alloc] initWithStartingColor:RGB(0x2e3033, 1) endingColor:RGB(0x1d1f21, 1)] drawInBezierPath:slot angle:-90];
    [RGB(0x000000, 0.8) setStroke]; slot.lineWidth = 1; [slot stroke];
    if (!self.titles.count) return;
    NSUInteger k = [self cur];
    CGFloat x = 7;
    if (self.shapes) { ShapeIcon(self.values[k].intValue, NSMakeRect(5, NSMidY(b) - 6, 20, 12), RGB(0xf3dca0, 1)); x = 28; }
    TextMid(self.titles[k], x, NSMidY(b), F(9, NSFontWeightBold), kText, 0, 0.3);
    DownMark(b.size.width - 9, NSMidY(b), 6, kDim);
}
- (void)mouseDown:(NSEvent *)e {
    (void)e;
    NSMenu *m = [NSMenu new];
    for (NSUInteger i = 0; i < self.titles.count; i++) {
        float v = self.values[i].floatValue;
        if (self.offer && !self.offer(v)) continue;
        NSMenuItem *it = [m addItemWithTitle:self.titles[i] action:@selector(chose:) keyEquivalent:@""];
        it.target = self; it.tag = (NSInteger)i; it.state = i == [self cur];
        if (self.shapes) MenuImage(it, ShapeImage((int)v));
    }
    [m popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, self.bounds.size.height + 2) inView:self];
}
- (void)chose:(NSMenuItem *)it { self.value = self.values[(NSUInteger)it.tag].floatValue; if (self.changed) self.changed(self.key, self.value); }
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
    TextMid(self.title, NSMidX(self.bounds), NSMidY(self.bounds), F(9, NSFontWeightBold), self.down ? RGB(0x1a1a1a, 1) : kText, 1, 0.6);
}
- (void)mouseDown:(NSEvent *)e { (void)e; self.down = YES; if (self.began) self.began(); }
- (void)mouseUp:(NSEvent *)e { (void)e; self.down = NO; if (self.ended) self.ended(); }
@end

// ---- tabs of the EQ bands: HP, 1..6, LP; the colour and a dot for "on"

// ---- compressor transfer curve with the live operating point
// Compressor display, laid out like the level display of FabFilter Pro-C 2: the last ~4 s scroll from
// right to left — input level as a dark grey area, output as a light grey area with a light edge, gain
// reduction as a red line hanging from the top — on one dB scale (0 at the top, -60 at the bottom),
// with the threshold dashed. The transfer curve sits in a small window in the bottom-right corner on
// the same scale, with a dot at the current level.
static BOOL gDemoSignal;                               // tests: snapshots show a speech-like signal on every meter
static BOOL gSynthSpec;                                // tests: the analyser keeps a real-path spectrum (fftSynth) instead of the drawn demo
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
    // history, newest at the right edge; kept inside the plot (OUT above 0 dB, with makeup, ran up under the legend)
    if (_count > 1) {
        CGContextSaveGState(g); CGContextClipToRect(g, pl);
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
                NSPoint q = NSMakePoint(x0 + step * i, NSMaxY(pl) - 1.5 - (pl.size.height - 1.5) * fminf(_gr[idx], -lo) / -lo);   // 0 dB just under the edge: the whole line shows
                if (i == 0) [gl moveToPoint:q]; else [gl lineToPoint:q];
            }
            CGContextSaveGState(g); CGContextSetShadowWithColor(g, CGSizeZero, 4, RGB(0xe0544a, 0.7).CGColor);
            [RGB(0xe8574c, 1) setStroke]; gl.lineWidth = 1.6; [gl stroke];
            CGContextRestoreGState(g);
        }
        CGContextRestoreGState(g);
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
    NSString *grText = on ? [NSString stringWithFormat:@"GR %.1f dB", self.grDb > 0.05f ? -self.grDb : 0.0f] : @"OFF";
    CGFloat grW = [grText sizeWithAttributes:@{NSFontAttributeName: FM(11, NSFontWeightBold), NSKernAttributeName: @0.5}].width;
    if (box.size.width - grW - 12 < 112) legend = @[];                    // narrow screen: the GR read-out wins
    for (NSArray *l in legend) {
        [(NSColor *)l[1] setFill]; FillOver(NSMakeRect(lx, ly + 4, 8, 3)); lx += 11;
        Text(l[0], NSMakePoint(lx, ly), F(8.5, NSFontWeightSemibold), kDim, 0, 1);
        lx += [(NSString *)l[0] sizeWithAttributes:@{NSFontAttributeName: F(8.5, NSFontWeightSemibold)}].width + 9;
    }
    Text(grText, NSMakePoint(NSMaxX(box) - 2, ly - 1),
         FM(11, NSFontWeightBold), on && self.grDb > 0.3f ? RGB(0xe8574c, 1) : kFaint, 2, 0.5);
    NSString *kt = [NSString stringWithFormat:@"%.0f dB · %.1f:1", t, ra]; NSFont *kf = FM(8.5, NSFontWeightMedium);
    if ([kt sizeWithAttributes:@{NSFontAttributeName: kf, NSKernAttributeName: @0.3}].width > ki.size.width) {   // narrow window: two lines, both inside
        Text([NSString stringWithFormat:@"%.0f dB", t], NSMakePoint(ki.origin.x, NSMaxY(ki) - 9), kf, kDim, 0, 0.3);
        Text([NSString stringWithFormat:@"%.1f:1", ra], NSMakePoint(ki.origin.x, NSMaxY(ki) - 20), kf, kDim, 0, 0.3);
    } else Text(kt, NSMakePoint(ki.origin.x, NSMaxY(ki) - 9), kf, kDim, 0, 0.3);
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
@property (copy) void (^began)(void), (^ended)(void);                  // optional: act while held (FREEZE)
@property (nonatomic) BOOL lit;                                         // a mode is on: blue label and a blue line on top
@end
@implementation MKPush { BOOL _down; }
- (void)setLit:(BOOL)l { if (_lit == l) return; _lit = l; [self setNeedsDisplay:YES]; }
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
    if (self.lit) { [RGB(0x5aa7ff, 1) setFill]; FillOver(NSMakeRect(b.origin.x + 4, NSMaxY(b) - 2.5, b.size.width - 8, 1.5)); }
    NSColor *tc = _down ? RGB(0xf3dca0, 1) : self.lit ? RGB(0x8cc4ff, 1) : kSilk; CGFloat my = NSMidY(b) + (_down ? 0.5 : 0);
    if ([self.label isEqual:@"×"]) Cross(NSMidX(b), my, 3, 1.3, tc);
    else if ([self.label isEqual:@"›"] || [self.label isEqual:@"‹"]) {
        [NSGraphicsContext saveGraphicsState];
        if ([self.label isEqual:@"‹"]) { NSAffineTransform *t = [NSAffineTransform transform]; [t translateXBy:2 * NSMidX(b) yBy:0]; [t scaleXBy:-1 yBy:1]; [t concat]; }
        Chevron(NSMidX(b), my, 3.2, 1.3, tc);
        [NSGraphicsContext restoreGraphicsState];
    } else TextMid(self.label, NSMidX(b), my, F(8.5, NSFontWeightBold), tc, 1, 0.8);
}
- (void)mouseDown:(NSEvent *)e { (void)e; _down = YES; [self setNeedsDisplay:YES]; if (self.began) self.began(); }
- (void)mouseUp:(NSEvent *)e {
    BOOL in = NSPointInRect([self convertPoint:e.locationInWindow fromView:nil], self.bounds);
    _down = NO; [self setNeedsDisplay:YES];
    if (self.ended) self.ended();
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
        // the header's line: the middle of the ON lamp (y 20); the title's capitals sit on it, like the buttons beside it
        DrawAt(Silk(self.title), NSMakePoint(x, CapTop(F(11, NSFontWeightSemibold), 20)), ta);
        if (self.subtitle.length && x + s.width + 10 + 120 < W / 2 - 10)
            DrawAt(self.subtitle, NSMakePoint(x + s.width + 10, CapTop(F(10.5, NSFontWeightRegular), 20)), @{NSFontAttributeName: F(10.5, NSFontWeightRegular), NSForegroundColorAttributeName: kDim});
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

static NSString *PlugFullName(uint32_t t, uint32_t s, uint32_t m) {   // "Maker: Name", as the system lists it
    AudioComponentDescription d = {t, s, m, 0, 0};
    AudioComponent c = AudioComponentFindNext(NULL, &d);
    CFStringRef cn = NULL;
    if (c && !AudioComponentCopyName(c, &cn) && cn) return (__bridge_transfer NSString *)cn;
    return PlugName(t, s, m);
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
// On an app page the right end of this row holds the app's own switches (MUTE, TO MIC, MONO/STEREO/BOTH, HEARD ON),
// some of them under this view: clicks there are theirs, not the plugin row's.
- (NSView *)hitTest:(NSPoint)p {
    NSPoint q = [self convertPoint:p fromView:self.superview];
    if (self.hintEnd > 0 && q.x > self.hintEnd) return nil;
    return [super hitTest:p];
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
    chain_plug pl = {arc4random() | 1, d.componentType, d.componentSubType, d.componentManufacturer, 1, CHAIN_STAGES};   // new plugins go last, after the built-in chain
    e->plug[e->nplug++] = pl;
    self.changed(); [self setNeedsDisplay:YES];
    self.open(pl);
}
@end

// ------------------------------------------------------------------ the chain: built-in stages and plugins in one order
// Every stage and every plugin is a chip in processing order; the row wraps to a second line and ends with
// "+ PLUGIN". Any chip can be dragged to any place: it lifts and follows the mouse, the others slide aside to show
// where it lands, and on release the order is stored (built-in order as ord.N, a plugin's place as its pos).

typedef struct { int kind, idx; } FlowItem;                 // kind 0: stage (idx ST_*), 1: plugin (idx in entry), 2: "+ PLUGIN"
@interface MKChain : NSView
@property (copy) chain_entry *(^entry)(void);
@property (copy) void (^toggle)(NSString *key, float v);
@property (copy) void (^section)(NSString *key, BOOL on);          // EQ and Tube: on / off as a whole (the panel's switch does the same)
@property (copy) void (^select)(int tab);
@property (copy) void (^willChange)(void);                         // before an edit (undo)
@property (copy) void (^changed)(void);                            // after the order or a plugin changed
@property (copy) void (^open)(chain_plug pl);
@property (copy) void (^removed)(uint32_t pid);
@property (weak) MKPlugs *plugs;                                    // its plugin menu
@property CGFloat line2End;                                         // the last line stops here (app switches to the right); 0 = full width
- (int)sequence:(FlowItem *)out entry:(chain_entry *)e;
- (void)moveItem:(int)from to:(int)to;                              // indices into the sequence; to = insertion place
- (void)testDrag:(int)from to:(NSPoint)pt;                          // tests: a chip held and carried to pt (for a picture)
- (void)testRelease;                                                // tests: let it go there
@property (copy) void (^flushPlug)(uint32_t pid);                   // an open plugin window writes its state now (before a copy)
- (BOOL)key:(NSEvent *)ev;                                          // ⌘C ⌘X ⌘V ⌘D on the selected plugin
- (void)copyPlug:(int)idx;                                          // idx: into the entry's plugins
- (BOOL)pasteAt:(int)to;                                            // to: insertion place in the sequence
- (void)duplicatePlug:(int)idx;
@property uint32_t selected;                                        // the plugin clicked last (its id), 0: none
- (int)linesFor:(CGFloat)W end2:(CGFloat)end2;                      // how many lines the chain needs at that width
- (int)lines;
- (NSRect)rectOf:(int)i;                                            // tests: where chip i of the sequence is
@end
// The plugin clipboard: one plugin with its full state, kept for the window's life, so it can go to another page.
static chain_plug gClip; static NSData *gClipState; static BOOL gHasClip;
@implementation MKChain {
    NSMutableDictionary<NSString *, NSValue *> *_cur;               // where each chip is drawn now (animated)
    NSTimer *_anim;
    NSString *_tipSig;                                              // the chip places the tooltips were made for
    CGFloat _lastW, _lastEnd2; chain_entry *_lastE;                 // a new size or page: chips go straight to their places
    int _press, _drop; NSPoint _pressPt, _mouse; BOOL _moving; int _pressPart;   // part: 0 body, 1 lamp, 2 name, 3 ×
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { (void)e; return YES; }
- (int)sequence:(FlowItem *)out entry:(chain_entry *)e {
    int8_t ord[CHAIN_STAGES]; chain_order_of(&e->p, ord);
    int n = 0;
    for (int at = 0; at <= CHAIN_STAGES; at++) {
        for (int k = 0; k < e->nplug; k++) if (e->plug[k].pos == at || (at == CHAIN_STAGES && e->plug[k].pos > CHAIN_STAGES)) out[n++] = (FlowItem){1, k};
        if (at < CHAIN_STAGES) out[n++] = (FlowItem){0, ord[at]};
    }
    if (e->nplug < CHAIN_PLUGS) out[n++] = (FlowItem){2, 0};
    return n;
}
static NSString *FlowKey(FlowItem it, chain_entry *e) {
    return it.kind == 0 ? [NSString stringWithFormat:@"s%d", it.idx] : it.kind == 1 ? [NSString stringWithFormat:@"p%08x", e->plug[it.idx].id] : @"add";
}
static const ChipDef *StageChip(int st) {                   // kChips is in the default order: index = stage
    return st >= 0 && st < (int)NCHIPS ? &kChips[st] : &kChips[0];
}
- (NSString *)title:(FlowItem)it entry:(chain_entry *)e {
    if (it.kind == 0) return Two(StageChip(it.idx)->title);
    if (it.kind == 1) {                                        // the chip has an "AU" badge: Apple's "AUDelay" reads "Delay" next to it
        chain_plug pl = it.idx < 0 ? gClip : e->plug[it.idx];        // idx -1: the one copied
        NSString *n = PlugName(pl.type, pl.sub, pl.manu);
        if (n.length > 3 && [n hasPrefix:@"AU"] && [NSCharacterSet.uppercaseLetterCharacterSet characterIsMember:[n characterAtIndex:2]]) n = [n substringFromIndex:2];
        return n;
    }
    return @"+ PLUGIN";
}
- (CGFloat)width:(FlowItem)it entry:(chain_entry *)e cap:(CGFloat)cap {
    NSFont *f = F(11.5, NSFontWeightMedium);
    CGFloat t = [[self title:it entry:e] sizeWithAttributes:@{NSFontAttributeName: f}].width;
    return it.kind == 0 ? t + 34 : it.kind == 1 ? MIN(t, cap) + 80 : t + 26;   // a plugin: lamp, "AU" badge, name (cut to cap), ×
}
// A plugin's name gets shorter step by step before anything else gives way: cut in the middle ("bb-ex…362"), so both
// its start and its version stay; the whole name is in the tooltip. Only then do the chips shrink.
static const CGFloat kNameCaps[] = {150, 130, 115, 100, 88, 76, 66, 56, 48};
// Chips left to right over `lines` lines (the last one ends at end2). *readable: it fits with names of 76 pt or more.
- (NSArray<NSValue *> *)layout:(FlowItem *)seq n:(int)n entry:(chain_entry *)e width:(CGFloat)W end2:(CGFloat)end2 lines:(int)lines readable:(BOOL *)readable {
    CGFloat lh = 38, h = 30;
    NSMutableArray *r = [NSMutableArray array];
    int ncap = (int)(sizeof kNameCaps / sizeof *kNameCaps);
    for (int step = 0; step < ncap + 10; step++) {
        CGFloat cap = kNameCaps[MIN(step, ncap - 1)], sc = step < ncap ? 1 : 1 - 0.05 * (step - ncap + 1), gap = (step ? 14 : 18) * sc;
        [r removeAllObjects];
        int line = 0; CGFloat x = 0; BOOL fits = YES;
        for (int i = 0; i < n; i++) {
            CGFloat w = [self width:seq[i] entry:e cap:cap] * sc, lim = line == lines - 1 ? end2 : W;
            if (x > 0 && x + w > lim) { line++; x = 0; lim = line == lines - 1 ? end2 : W; }
            if (line >= lines || x + w > lim) { fits = NO; break; }
            [r addObject:[NSValue valueWithRect:NSMakeRect(x, 4 + line * lh, w, h)]];
            x += w + gap;
        }
        if (fits) { if (readable) *readable = step < ncap && cap >= 76; return r; }
    }
    if (readable) *readable = NO;
    return r;                                                  // does not fit even shrunk: what fits is drawn
}
- (int)lines { return MAX(2, (int)lround(self.bounds.size.height / 38)); }
- (NSArray<NSValue *> *)layout:(FlowItem *)seq n:(int)n entry:(chain_entry *)e {
    CGFloat W = self.bounds.size.width;
    return [self layout:seq n:n entry:e width:W end2:self.line2End > 0 ? self.line2End : W lines:[self lines] readable:NULL];
}
- (int)linesFor:(CGFloat)W end2:(CGFloat)end2 {               // two lines while the names stay readable, else three
    chain_entry *e = self.entry ? self.entry() : NULL; if (!e) return 2;
    FlowItem seq[CHAIN_STAGES + CHAIN_PLUGS + 1]; int n = [self sequence:seq entry:e];
    BOOL ok = NO; [self layout:seq n:n entry:e width:W end2:end2 > 0 ? end2 : W lines:2 readable:&ok];
    return ok ? 2 : 3;
}
- (BOOL)stageOn:(int)st p:(chain_params *)p {
    const char *k = StageChip(st)->key;
    if (!strcmp(k, "eq")) { for (int b = 0; b < CHAIN_BANDS; b++) if (p->eq_on[b] > 0.5f) return YES; return NO; }
    if (!strcmp(k, "tube.model")) return p->tube_model >= 1;
    return chain_get(p, k) > 0.5f;
}
// The sequence as it would be with item `from` moved to insertion place `to` (the dragged chip's preview).
static int Moved(const FlowItem *seq, int n, int from, int to, FlowItem *out) {
    int m = 0; FlowItem mv = seq[from];
    for (int i = 0; i <= n; i++) {
        if (i == to) out[m++] = mv;
        if (i < n && i != from) out[m++] = seq[i];
    }
    return m;
}
- (void)drawChip:(FlowItem)it at:(NSRect)c entry:(chain_entry *)e lifted:(BOOL)lifted {
    CGContextRef g = NSGraphicsContext.currentContext.CGContext;
    NSFont *f = F(11.5, NSFontWeightMedium);
    if (it.kind == 2) {
        NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(c, 0.5, 0.5) xRadius:7 yRadius:7];
        CGFloat dash[] = {3, 3}; [bp setLineDash:dash count:2 phase:0];
        [RGB(0x6a6e71, 1) setStroke]; bp.lineWidth = 1; [bp stroke];
        TextMid(@"+ PLUGIN", NSMidX(c), NSMidY(c), f, kDim, 1, 0);
        return;
    }
    BOOL on = it.kind == 0 ? [self stageOn:it.idx p:&e->p] && e->p.on > 0.5f : e->plug[it.idx].on && e->p.on > 0.5f;
    NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:c xRadius:7 yRadius:7];
    if (lifted) { CGContextSaveGState(g); CGContextSetShadowWithColor(g, CGSizeMake(0, 6), 12, RGB(0, 0.75).CGColor); [RGB(0x3a3d40, 1) setFill]; [bp fill]; CGContextRestoreGState(g); }
    BOOL pl = it.kind == 1;                                    // the user's own plugin: a cooler chip with an "AU" badge
    [[[NSGradient alloc] initWithStartingColor:pl ? (on ? RGB(0x313c46, 1) : RGB(0x222830, 1)) : on ? RGB(0x3a3d40, 1) : RGB(0x26282a, 1)
                                   endingColor:pl ? (on ? RGB(0x28313a, 1) : RGB(0x1b2026, 1)) : on ? RGB(0x2f3134, 1) : RGB(0x1d1e20, 1)] drawInBezierPath:bp angle:-90];
    BOOL sel = pl && !lifted && e->plug[it.idx].id == self.selected;   // the selected plugin (⌘C / ⌘D / ⌘V)
    [(lifted ? RGB(0xf7d58a, 0.9) : sel ? RGB(0xa9c8e2, 0.95) : pl ? (on ? RGB(0x56697a, 1) : RGB(0x2e3944, 1)) : on ? RGB(0x5b5f62, 1) : RGB(0x2f3234, 1)) setStroke];
    if (sel) bp.lineWidth = 1.6; bp.lineWidth = lifted ? 1.2 : 1; [bp stroke];
    NSRect led = NSMakeRect(c.origin.x + 10, NSMidY(c) - 3.5, 7, 7);
    CGContextSaveGState(g);
    if (on) CGContextSetShadowWithColor(g, CGSizeZero, 6, RGB(0xffb54a, 1).CGColor);
    [(on ? RGB(0xf7d58a, 1) : RGB(0x3b3426, 1)) setFill]; [[NSBezierPath bezierPathWithOvalInRect:led] fill];
    CGContextRestoreGState(g);
    NSString *t = [self title:it entry:e];
    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new]; ps.lineBreakMode = pl ? NSLineBreakByTruncatingMiddle : NSLineBreakByTruncatingTail;
    CGFloat tx = c.origin.x + 23;
    if (pl) {                                                  // the badge: this one is yours, not built into Mona
        NSRect bdg = NSMakeRect(tx, NSMidY(c) - 7, 21, 14);
        NSBezierPath *bb = [NSBezierPath bezierPathWithRoundedRect:bdg xRadius:3 yRadius:3];
        [RGB(0x8fb3d1, on ? 0.22 : 0.1) setFill]; [bb fill];
        [RGB(0x8fb3d1, on ? 0.7 : 0.35) setStroke]; bb.lineWidth = 0.8; [bb stroke];
        TextMid(@"AU", NSMidX(bdg), NSMidY(bdg), F(8.5, NSFontWeightBold), RGB(0xa9c8e2, on ? 1 : 0.5), 1, 0);
        tx += 27;
    }
    CGFloat tw = NSMaxX(c) - tx - (pl ? 22 : 8);
    CGFloat nameTop = CapTop(f, NSMidY(c));
    [t drawInRect:NSMakeRect(tx, nameTop, MAX(0, tw), ceil(f.ascender - f.descender + f.leading) + 1) withAttributes:@{NSFontAttributeName: f, NSForegroundColorAttributeName: on ? kText : kFaint, NSParagraphStyleAttributeName: ps}];
    if (it.kind == 1) Cross(NSMaxX(c) - 11, NSMidY(c), 3.2, 1.3, kDim);
}
- (void)drawRect:(NSRect)r {
    (void)r;
    chain_entry *e = self.entry ? self.entry() : NULL; if (!e) return;
    if (!_cur) _cur = [NSMutableDictionary dictionary];
    if (self.bounds.size.width != _lastW || self.line2End != _lastEnd2 || e != _lastE) { [_cur removeAllObjects]; _lastW = self.bounds.size.width; _lastEnd2 = self.line2End; _lastE = e; }
    FlowItem seq[CHAIN_STAGES + CHAIN_PLUGS + 1], view[CHAIN_STAGES + CHAIN_PLUGS + 2];
    int n = [self sequence:seq entry:e], vn = n;
    BOOL drag = _moving && _press >= 0 && _press < n && seq[_press].kind != 2;
    if (drag) vn = Moved(seq, n, _press, _drop, view); else memcpy(view, seq, sizeof(FlowItem) * (size_t)n);
    NSArray<NSValue *> *tg = [self layout:view n:vn entry:e];
    BOOL moving = NO; NSMutableSet *live = [NSMutableSet set];
    for (NSUInteger i = 0; i < tg.count; i++) {                 // ease every chip toward its place
        NSString *k = FlowKey(view[i], e); [live addObject:k];
        NSRect t = tg[i].rectValue, c = _cur[k] ? _cur[k].rectValue : t;
        if (fabs(c.origin.y - t.origin.y) > 20) c.origin.y = t.origin.y;   // another line: no diagonal flight through other chips
        c.origin.x += (t.origin.x - c.origin.x) * 0.3; c.origin.y += (t.origin.y - c.origin.y) * 0.3; c.size = t.size;
        if (fabs(c.origin.x - t.origin.x) < 0.4 && fabs(c.origin.y - t.origin.y) < 0.4) c = t; else moving = YES;
        _cur[k] = [NSValue valueWithRect:c];
    }
    for (NSString *k in _cur.allKeys) if (![live containsObject:k]) [_cur removeObjectForKey:k];
    for (NSUInteger i = 0; i < tg.count; i++) {
        NSRect c = _cur[FlowKey(view[i], e)].rectValue;
        BOOL isDragged = drag && view[i].kind == seq[_press].kind && view[i].idx == seq[_press].idx;
        if (isDragged) {                                        // its slot: a faint outline where it will land
            NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(tg[i].rectValue, 0.5, 0.5) xRadius:7 yRadius:7];
            CGFloat dash[] = {2, 3}; [bp setLineDash:dash count:2 phase:0]; [RGB(0xf7d58a, 0.5) setStroke]; [bp stroke];
            continue;
        }
        [self drawChip:view[i] at:c entry:e lifted:NO];
        if (i + 1 < tg.count && NSMinY(tg[i + 1].rectValue) == NSMinY(tg[i].rectValue) && view[i + 1].kind != 2)
            Chevron((NSMaxX(c) + NSMinX(_cur[FlowKey(view[i + 1], e)].rectValue)) / 2, NSMidY(c), 3.2, 1.3, RGB(0x55595c, 1));
    }
    if (drag) {                                                 // the lifted chip under the mouse
        [self drawChip:seq[_press] at:NSInsetRect([self liftedRect:seq n:n entry:e], -1, -0.5) entry:e lifted:YES];
    }
    if (!drag && tg.count == (NSUInteger)n && view[n - 1].kind == 2) {   // after "+ PLUGIN", when there is room: what is what
        NSRect add = tg.lastObject.rectValue;
        BOOL lastLine = NSMinY(add) > 38 * ([self lines] - 1);
        CGFloat end = lastLine && self.line2End > 0 ? self.line2End : self.bounds.size.width, hx = NSMaxX(add) + 16;
        NSFont *hf = F(10.5, NSFontWeightRegular);
        NSArray *full = e->nplug ? @[SS(@"— твои плагины (Audio Unit с этого Мака)", @"— your plugins (Audio Unit on this Mac)"), SS(@"· без значка — встроено в Mona · перетаскивай в любой порядок", @"· no badge: built into Mona · drag into any order")]
                                 : @[SS(@"— твои плагины с этого Мака", @"— your plugins from this Mac"), SS(@"· остальное встроено в Mona · перетаскивай в любой порядок", @"· the rest is built into Mona · drag into any order")];
        for (int variant = 0; variant < 3; variant++) {
            NSString *a = variant == 2 ? SS(@"— твои плагины", @"— your plugins") : full[0], *b = variant == 0 ? full[1] : nil;
            CGFloat w = 21 + 6 + [a sizeWithAttributes:@{NSFontAttributeName: hf}].width + (b ? 6 + [b sizeWithAttributes:@{NSFontAttributeName: hf}].width : 0);
            if (hx + w > end) continue;
            NSRect bdg = NSMakeRect(hx, NSMidY(add) - 7, 21, 14);
            NSBezierPath *bb = [NSBezierPath bezierPathWithRoundedRect:bdg xRadius:3 yRadius:3];
            [RGB(0x8fb3d1, 0.18) setFill]; [bb fill]; [RGB(0x8fb3d1, 0.6) setStroke]; bb.lineWidth = 0.8; [bb stroke];
            TextMid(@"AU", NSMidX(bdg), NSMidY(bdg), F(8.5, NSFontWeightBold), RGB(0xa9c8e2, 1), 1, 0);
            CGFloat x = NSMaxX(bdg) + 6;
            TextMid(a, x, NSMidY(add), hf, kDim, 0, 0);
            if (b) TextMid(b, x + [a sizeWithAttributes:@{NSFontAttributeName: hf}].width + 6, NSMidY(add), hf, kFaint, 0, 0);
            break;
        }
    }
    if (!drag && !moving) {                                     // a tooltip per chip: a plugin's full name and maker
        NSMutableString *sig = [NSMutableString string];
        for (NSValue *v in tg) [sig appendString:NSStringFromRect(v.rectValue)];
        if (![sig isEqual:_tipSig]) {
            _tipSig = sig; [self removeAllToolTips];
            for (NSValue *v in tg) [self addToolTipRect:v.rectValue owner:self userData:NULL];
        }
    }
    if (moving && !_anim) {
        __weak MKChain *w = self;
        _anim = [NSTimer scheduledTimerWithTimeInterval:1.0 / 60 repeats:YES block:^(NSTimer *t) { (void)t; [w setNeedsDisplay:YES]; }];
        [[NSRunLoop currentRunLoop] addTimer:_anim forMode:NSEventTrackingRunLoopMode];
    } else if (!moving && _anim && !_moving) { [_anim invalidate]; _anim = nil; }
}
// On an app page the right end of the second line holds the app's own switches: clicks there are theirs.
- (NSView *)hitTest:(NSPoint)p {
    NSPoint q = [self convertPoint:p fromView:self.superview];
    if (self.line2End > 0 && q.y > 38 * ([self lines] - 1) && q.x > self.line2End) return nil;
    return [super hitTest:p];
}
- (NSString *)view:(NSView *)v stringForToolTip:(NSToolTipTag)tag point:(NSPoint)pt userData:(void *)d {
    (void)v; (void)tag; (void)d;
    chain_entry *e = self.entry ? self.entry() : NULL; int part = 0, i = [self itemAt:pt part:&part];
    if (!e || i < 0) return nil;
    FlowItem seq[CHAIN_STAGES + CHAIN_PLUGS + 1]; [self sequence:seq entry:e];
    FlowItem it = seq[i];
    NSString *drag = SS(@"перетащи в любое место цепочки", @"drag it anywhere in the chain");
    if (it.kind == 2) return [NSString stringWithFormat:SS(@"Добавить плагин Audio Unit с этого Мака (до %d)", @"Add an Audio Unit plugin from this Mac (up to %d)"), CHAIN_PLUGS];
    if (it.kind == 0) return [NSString stringWithFormat:SS(@"%@ — встроено в Mona\nЩелчок — вкл./выкл. · %@", @"%@ — built into Mona\nClick: on / off · %@"), [self title:it entry:e], drag];
    chain_plug pl = e->plug[it.idx];
    return [NSString stringWithFormat:SS(@"%@\nТвой плагин (Audio Unit) · лампа — вкл./выкл. · имя — окно плагина · × — убрать · %@\nПравый щелчок или ⌘C / ⌘V / ⌘D — копировать, вставить, дублировать (с настройками, можно на другую страницу)", @"%@\nYour plugin (Audio Unit) · lamp: on / off · name: its window · ×: remove · %@\nRight click or ⌘C / ⌘V / ⌘D: copy, paste, duplicate (with its settings, also to another page)"),
            PlugFullName(pl.type, pl.sub, pl.manu), drag];
}
- (int)itemAt:(NSPoint)pt part:(int *)part {
    chain_entry *e = self.entry ? self.entry() : NULL; if (!e) return -1;
    FlowItem seq[CHAIN_STAGES + CHAIN_PLUGS + 1]; int n = [self sequence:seq entry:e];
    NSArray<NSValue *> *rs = [self layout:seq n:n entry:e];
    for (NSUInteger i = 0; i < rs.count; i++) {
        NSRect c = rs[i].rectValue; if (!NSPointInRect(pt, c)) continue;
        *part = seq[i].kind != 1 ? 0 : pt.x < c.origin.x + 22 ? 1 : pt.x > NSMaxX(c) - 22 ? 3 : 2;
        return (int)i;
    }
    return -1;
}
- (void)mouseDown:(NSEvent *)ev {
    NSPoint pt = [self convertPoint:ev.locationInWindow fromView:nil];
    _press = [self itemAt:pt part:&_pressPart]; _pressPt = _mouse = pt; _moving = NO; _drop = _press;
}
- (void)mouseDragged:(NSEvent *)ev { [self dragTo:[self convertPoint:ev.locationInWindow fromView:nil]]; }
- (void)testDrag:(int)from to:(NSPoint)pt {
    int part; NSRect c = NSZeroRect; chain_entry *e = self.entry ? self.entry() : NULL; if (!e) return;
    FlowItem seq[CHAIN_STAGES + CHAIN_PLUGS + 1]; int n = [self sequence:seq entry:e];
    if (from < 0 || from >= n) return;
    c = [self layout:seq n:n entry:e][from].rectValue;
    _press = from; _pressPart = 0; _pressPt = NSMakePoint(NSMidX(c), NSMidY(c)); _moving = NO; (void)part;
    for (int i = 1; i <= 30; i++) [self dragTo:NSMakePoint(_pressPt.x + (pt.x - _pressPt.x) * i / 30, _pressPt.y + (pt.y - _pressPt.y) * i / 30)];
    for (int i = 0; i < 40; i++) [self display];                  // let the others slide into place
}
// The lifted chip: its home place moved with the mouse, kept inside the strip (it never slides under the panels).
- (NSRect)liftedRect:(FlowItem *)seq n:(int)n entry:(chain_entry *)e {
    NSRect home = [self layout:seq n:n entry:e][_press].rectValue;
    NSRect m = NSOffsetRect(home, _mouse.x - _pressPt.x, _mouse.y - _pressPt.y - 3);
    NSRect b = self.bounds;
    m.origin.x = MAX(1, MIN(m.origin.x, NSMaxX(b) - m.size.width - 1));
    m.origin.y = MAX(1, MIN(m.origin.y, NSMaxY(b) - m.size.height - 1));
    if (self.line2End > 0 && NSMidY(m) > 38 * ([self lines] - 1)) m.origin.x = MAX(1, MIN(m.origin.x, self.line2End - m.size.width));   // not over the app's switches
    return m;
}
// Where it lands: of all the places, the one whose dashed slot (the layout with the chip put there) is nearest to it.
// So the slot under the chip is the place, whatever the wrapping, the end of the chain included.
- (int)dropFor:(NSRect)lift seq:(FlowItem *)seq n:(int)n entry:(chain_entry *)e {
    int best = _press, maxTo = n - (seq[n - 1].kind == 2 ? 1 : 0);
    double bd = 1e18;
    NSArray<NSValue *> *now = [self layout:seq n:n entry:e];        // on "+ PLUGIN" or past the last chip: the end
    if ((int)now.count == n) {
        NSRect last = now[n - 1].rectValue;
        if (fabs(NSMidY(lift) - NSMidY(last)) < 19 && NSMidX(lift) > NSMinX(last) - 6) return maxTo;
    }
    for (int to = 0; to <= maxTo; to++) {
        FlowItem v[CHAIN_STAGES + CHAIN_PLUGS + 2]; int vn = Moved(seq, n, _press, to, v);
        NSArray<NSValue *> *r = [self layout:v n:vn entry:e];
        int at = to > _press ? to - 1 : to;
        if (at >= (int)r.count) continue;
        NSRect sl = r[at].rectValue;
        double ox = MAX(0, fabs(NSMidX(lift) - NSMidX(sl)) - sl.size.width / 2), oy = MAX(0, fabs(NSMidY(lift) - NSMidY(sl)) - sl.size.height / 2);
        double d = hypot(ox, oy * 2.5) + 0.1 * hypot(NSMidX(lift) - NSMidX(sl), (NSMidY(lift) - NSMidY(sl)) * 2.5);   // inside a slot wins
        if (d < bd) { bd = d; best = to; }
    }
    return best;
}
- (void)testRelease { if (_moving && _press >= 0) [self moveItem:_press to:_drop]; _press = -1; _moving = NO; [self setNeedsDisplay:YES]; }
- (NSRect)rectOf:(int)i {
    chain_entry *e = self.entry ? self.entry() : NULL; if (!e) return NSZeroRect;
    FlowItem seq[CHAIN_STAGES + CHAIN_PLUGS + 1]; int n = [self sequence:seq entry:e];
    NSArray<NSValue *> *r = [self layout:seq n:n entry:e];
    return i >= 0 && i < (int)r.count ? r[i].rectValue : NSZeroRect;
}
- (void)dragTo:(NSPoint)pt {
    chain_entry *e = self.entry ? self.entry() : NULL;
    if (_press < 0 || !e) return;
    FlowItem seq[CHAIN_STAGES + CHAIN_PLUGS + 1]; int n = [self sequence:seq entry:e];
    if (seq[_press].kind == 2) return;
    if (!_moving && hypot(pt.x - _pressPt.x, pt.y - _pressPt.y) < 5) return;
    _moving = YES; _mouse = pt;
    _drop = [self dropFor:[self liftedRect:seq n:n entry:e] seq:seq n:n entry:e];
    [[NSCursor closedHandCursor] set];
    [self setNeedsDisplay:YES];
}
- (void)mouseUp:(NSEvent *)ev {
    (void)ev;
    chain_entry *e = self.entry ? self.entry() : NULL;
    int from = _press; _press = -1;
    if (!e || from < 0) { _moving = NO; return; }
    FlowItem seq[CHAIN_STAGES + CHAIN_PLUGS + 1]; int n = [self sequence:seq entry:e];
    if (from >= n) { _moving = NO; return; }
    if (_moving) {
        _moving = NO; [[NSCursor arrowCursor] set];
        [self moveItem:from to:_drop];
        [self setNeedsDisplay:YES];
        return;
    }
    FlowItem it = seq[from];
    if (it.kind == 2) { NSRect c = [self layout:seq n:n entry:e][from].rectValue; [[self.plugs pluginMenu] popUpMenuPositioningItem:nil atLocation:NSMakePoint(c.origin.x, NSMaxY(c) + 4) inView:self]; return; }
    if (it.kind == 0) {
        const ChipDef *cd = StageChip(it.idx); const char *k = cd->key;
        if ((!strcmp(k, "eq") || !strcmp(k, "tube.model")) && self.section) self.section([NSString stringWithUTF8String:k], ![self stageOn:it.idx p:&e->p]);
        else self.toggle([NSString stringWithUTF8String:k], chain_get(&e->p, k) > 0.5f ? 0 : 1);
        if (cd->tab >= 0 && self.select) self.select(cd->tab);
    }
    if (it.kind == 1) self.selected = e->plug[it.idx].id; else self.selected = 0;   // the plugin ⌘C / ⌘D / ⌘V work on
    if (it.kind == 1 && _pressPart == 1) { if (self.willChange) self.willChange(); e->plug[it.idx].on = !e->plug[it.idx].on; self.changed(); }
    else if (it.kind == 1 && _pressPart == 3) [self removePlug:it.idx];
    else if (it.kind == 1) self.open(e->plug[it.idx]);
    [self setNeedsDisplay:YES];
}
- (void)moveItem:(int)from to:(int)to { [self reorder:from to:to record:YES]; }
- (void)reorder:(int)from to:(int)to record:(BOOL)rec {
    chain_entry *e = self.entry ? self.entry() : NULL; if (!e) return;
    FlowItem seq[CHAIN_STAGES + CHAIN_PLUGS + 1], nw[CHAIN_STAGES + CHAIN_PLUGS + 2];
    int n = [self sequence:seq entry:e];
    if (from < 0 || from >= n || seq[from].kind == 2) return;
    if (to == from || to == from + 1) { if (!rec) self.changed(); return; }
    int m = Moved(seq, n, from, to, nw);
    if (m && nw[m - 1].kind != 2 && e->nplug < CHAIN_PLUGS) return;   // nothing goes after "+ PLUGIN"
    if (rec && self.willChange) self.willChange();
    chain_plug np[CHAIN_PLUGS]; int k = 0, st = 0;
    for (int i = 0; i < m; i++) {
        if (nw[i].kind == 0) e->p.ord[st++] = nw[i].idx;
        else if (nw[i].kind == 1) { np[k] = e->plug[nw[i].idx]; np[k].pos = st; k++; }
    }
    memcpy(e->plug, np, sizeof(chain_plug) * (size_t)k);
    self.changed();
}
// ---- copy and paste: a copy is the same plugin with its whole state, under a new id (its own state file)
static NSData *PlugState(uint32_t pid) { char p[1200]; ph_state_path(pid, p, sizeof p); return [NSData dataWithContentsOfFile:@(p)]; }
- (BOOL)insertCopyOf:(chain_plug)src state:(NSData *)st at:(int)to {
    chain_entry *e = self.entry ? self.entry() : NULL;
    if (!e || e->nplug >= CHAIN_PLUGS) { NSBeep(); return NO; }
    if (self.willChange) self.willChange();
    chain_plug pl = src; pl.id = arc4random() | 1; pl.pos = CHAIN_STAGES;
    if (st) {
        char p[1200]; ph_state_path(pl.id, p, sizeof p); NSString *ps = @(p);
        [[NSFileManager defaultManager] createDirectoryAtPath:ps.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
        [st writeToFile:ps atomically:YES];
    }
    e->plug[e->nplug++] = pl;                                  // last of all (after the last stage), then to its place
    FlowItem seq[CHAIN_STAGES + CHAIN_PLUGS + 1]; int n = [self sequence:seq entry:e], from = -1;
    for (int i = 0; i < n; i++) if (seq[i].kind == 1 && seq[i].idx == e->nplug - 1) from = i;
    [self reorder:from to:MIN(to, from) record:NO];
    self.selected = pl.id;
    [self setNeedsDisplay:YES];
    return YES;
}
- (void)copyPlug:(int)idx {
    chain_entry *e = self.entry ? self.entry() : NULL; if (!e || idx < 0 || idx >= e->nplug) return;
    if (self.flushPlug) self.flushPlug(e->plug[idx].id);
    gClip = e->plug[idx]; gClipState = PlugState(gClip.id); gHasClip = YES;
}
- (BOOL)pasteAt:(int)to { if (!gHasClip) { NSBeep(); return NO; } return [self insertCopyOf:gClip state:gClipState at:to]; }
- (void)duplicatePlug:(int)idx {
    chain_entry *e = self.entry ? self.entry() : NULL; if (!e || idx < 0 || idx >= e->nplug) return;
    if (self.flushPlug) self.flushPlug(e->plug[idx].id);
    int at = [self seqIndexOfPlug:idx];
    [self insertCopyOf:e->plug[idx] state:PlugState(e->plug[idx].id) at:at + 1];
}
- (void)removePlug:(int)idx {
    chain_entry *e = self.entry ? self.entry() : NULL; if (!e || idx < 0 || idx >= e->nplug) return;
    if (self.willChange) self.willChange();
    uint32_t pid = e->plug[idx].id;
    memmove(&e->plug[idx], &e->plug[idx + 1], (size_t)(e->nplug - idx - 1) * sizeof(chain_plug));
    e->nplug--;
    if (self.selected == pid) self.selected = 0;
    self.changed(); self.removed(pid);
    [self setNeedsDisplay:YES];
}
- (int)seqIndexOfPlug:(int)idx {
    chain_entry *e = self.entry ? self.entry() : NULL; if (!e) return -1;
    FlowItem seq[CHAIN_STAGES + CHAIN_PLUGS + 1]; int n = [self sequence:seq entry:e];
    for (int i = 0; i < n; i++) if (seq[i].kind == 1 && seq[i].idx == idx) return i;
    return -1;
}
- (int)selectedIdx {
    chain_entry *e = self.entry ? self.entry() : NULL; if (!e || !self.selected) return -1;
    for (int k = 0; k < e->nplug; k++) if (e->plug[k].id == self.selected) return k;
    return -1;
}
- (int)endPlace {
    chain_entry *e = self.entry ? self.entry() : NULL; if (!e) return 0;
    FlowItem seq[CHAIN_STAGES + CHAIN_PLUGS + 1]; int n = [self sequence:seq entry:e];
    return n - (n && seq[n - 1].kind == 2 ? 1 : 0);
}
// By the key's place (any keyboard layout): C 8, X 7, V 9, D 2.
- (BOOL)key:(NSEvent *)ev {
    if (!(ev.modifierFlags & NSEventModifierFlagCommand) || (ev.modifierFlags & (NSEventModifierFlagShift | NSEventModifierFlagOption | NSEventModifierFlagControl))) return NO;
    if (self.hidden || [self.window.firstResponder isKindOfClass:[NSTextView class]]) return NO;
    int sel = [self selectedIdx];
    switch (ev.keyCode) {
    case 8: if (sel < 0) return NO; [self copyPlug:sel]; return YES;
    case 7: if (sel < 0) return NO; [self copyPlug:sel]; [self removePlug:sel]; return YES;
    case 2: if (sel < 0) return NO; [self duplicatePlug:sel]; return YES;
    case 9: if (!gHasClip) return NO; [self pasteAt:sel >= 0 ? [self seqIndexOfPlug:sel] + 1 : [self endPlace]]; return YES;
    }
    return NO;
}
// Right click: what can be done with this chip, and pasting before or after it.
- (NSMenu *)menuForEvent:(NSEvent *)ev {
    chain_entry *e = self.entry ? self.entry() : NULL; if (!e) return nil;
    int part = 0, i = [self itemAt:[self convertPoint:ev.locationInWindow fromView:nil] part:&part];
    FlowItem seq[CHAIN_STAGES + CHAIN_PLUGS + 1]; int n = [self sequence:seq entry:e];
    NSMenu *m = [NSMenu new]; m.autoenablesItems = NO;
    NSMenuItem *(^add)(NSString *, NSString *, void (^)(void)) = ^NSMenuItem *(NSString *t, NSString *k, void (^act)(void)) {
        NSMenuItem *it = [m addItemWithTitle:t action:@selector(menuAct:) keyEquivalent:k ?: @""]; it.target = self; it.representedObject = act;
        return it;
    };
    __weak MKChain *w = self;
    BOOL full = e->nplug >= CHAIN_PLUGS;
    NSString *clip = gHasClip ? [self title:(FlowItem){1, -1} entry:e] : nil;
    if (i >= 0 && seq[i].kind == 1) {
        int idx = seq[i].idx; chain_plug pl = e->plug[idx];
        self.selected = pl.id; [self setNeedsDisplay:YES];
        add(SS(@"Открыть окно плагина", @"Open the plugin's window"), nil, ^{ w.open(pl); });
        add(pl.on ? SS(@"Выключить", @"Switch off") : SS(@"Включить", @"Switch on"), nil, ^{ chain_entry *x = w.entry(); if (w.willChange) w.willChange(); x->plug[idx].on = !x->plug[idx].on; w.changed(); [w setNeedsDisplay:YES]; });
        [m addItem:NSMenuItem.separatorItem];
        add(SS(@"Копировать", @"Copy"), @"c", ^{ [w copyPlug:idx]; });
        add(SS(@"Вырезать", @"Cut"), @"x", ^{ [w copyPlug:idx]; [w removePlug:idx]; });
        add(SS(@"Дублировать", @"Duplicate"), @"d", ^{ [w duplicatePlug:idx]; }).enabled = !full;
    }
    if (i >= 0 && seq[i].kind != 2) {
        if (m.numberOfItems) [m addItem:NSMenuItem.separatorItem];
        add([NSString stringWithFormat:SS(@"Вставить перед «%@»", @"Paste before “%@”"), [self title:seq[i] entry:e]], nil, ^{ [w pasteAt:i]; }).enabled = gHasClip && !full;
        add([NSString stringWithFormat:SS(@"Вставить после «%@»", @"Paste after “%@”"), [self title:seq[i] entry:e]], seq[i].kind == 1 ? @"v" : nil, ^{ [w pasteAt:i + 1]; }).enabled = gHasClip && !full;
    } else {
        add(SS(@"Вставить в конец цепочки", @"Paste at the end of the chain"), @"v", ^{ [w pasteAt:[w endPlace]]; }).enabled = gHasClip && !full;
    }
    if (i >= 0 && seq[i].kind == 1) { [m addItem:NSMenuItem.separatorItem]; int idx = seq[i].idx; add(SS(@"Удалить", @"Remove"), nil, ^{ [w removePlug:idx]; }); }
    if (clip) { [m addItem:NSMenuItem.separatorItem]; [m addItemWithTitle:[NSString stringWithFormat:SS(@"В буфере: %@", @"Copied: %@"), clip] action:nil keyEquivalent:@""].enabled = NO; }
    if (full) [m addItemWithTitle:[NSString stringWithFormat:SS(@"В цепочке уже %d плагинов — больше нельзя", @"The chain already has %d plugins: no more fit"), CHAIN_PLUGS] action:nil keyEquivalent:@""].enabled = NO;
    (void)n;
    return m;
}
- (void)menuAct:(NSMenuItem *)it { void (^act)(void) = it.representedObject; if (act) act(); }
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
        if ([row[@"badge"] length]) {                                  // an update: the new version, lit
            NSString *bt = [@"↑ " stringByAppendingString:row[@"badge"]];
            CGFloat bw = ceil([bt sizeWithAttributes:@{NSFontAttributeName: FM(9.5, NSFontWeightSemibold)}].width) + 10;
            NSRect br = NSMakeRect(NSMaxX(rr) - 8 - bw, y + 7, bw, 15);
            NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:br xRadius:4 yRadius:4];
            [RGB(0xf7d58a, 0.9) setFill]; [bp fill];
            TextMid(bt, NSMidX(br), NSMidY(br), FM(9.5, NSFontWeightSemibold), RGB(0x2a2418, 1), 1, 0);
        } else if (fx) {
            NSRect br = NSMakeRect(NSMaxX(rr) - 46, y + 7, 38, 15);
            NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:br xRadius:4 yRadius:4];
            [RGB(0x4d4630, 1) setStroke]; [bp stroke];
            TextMid([NSString stringWithFormat:@"%d fx", fx], NSMidX(br), NSMidY(br), FM(9.5, NSFontWeightSemibold), kGold, 1, 0);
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
@property (strong) NSMutableDictionary *sectionMem;               // what EQ / Tube had on before their switch turned them off, per page
@property (strong) MKRoot *root;
@property (copy) NSString *target;
@property (strong) MKSidebar *side;
@property (strong) NSTextField *heading, *sub, *inLabel, *outLabel;
@property (strong) NSPopUpButton *preset;
@property (strong) NSButton *reset, *undoBtn, *redoBtn;
@property (strong) NSMutableArray<NSData *> *undoStack, *redoStack;
@property (copy) NSString *userPreset;     // user preset last loaded (until the next edit)
@property (strong) id keyMonitor;
@property (strong) id titleMonitor;
@property (strong) MKLed *bypass, *vuGR, *vuOut, *gateOpen, *dsPower;
@property (strong) MKMeter *inMeter, *outMeter, *compGR, *dsGR;
@property (strong) MKKnob *outKnob, *model, *panKnob;
@property (strong) MKChain *chain;
@property (strong) MKPlugs *plugs;
@property (strong) NSMutableDictionary<NSNumber *, MKPlugEditor *> *editors;
@property (strong) MKPanel *eqPanel, *compPanel, *dynPanel, *tubePanel, *fxPanel;
@property (strong) MKEQ *eq;
@property (strong) MKTransfer *transfer;
@property (strong) MKVU *vu;
@property (strong) NSMutableArray<MKKnob *> *knobs;
@property (strong) NSMutableArray<MKLed *> *leds, *bandLeds, *fxTabs;
@property (strong) MKBandPop *bandPop;
@property (copy) NSString *bandPage;
@property (strong) NSTextField *bandHint;      // the page the band selection was made on
@property (strong) MKLed *bandPower, *fxPower;
@property (strong) MKPick *bandType, *slopeSeg, *bandPlace;
@property (strong) MKPush *bandPrev, *bandNext, *bandDel, *anaBtn, *bandSplit;
@property (strong) MKPush *freezeBtn;
@property (strong) MKPush *abA, *abB, *abCopy;                          // A / B compare of the equalizer, as in Pro-Q 3
@property (strong) NSMutableDictionary<NSString *, NSData *> *abOther;   // per page: the EQ of the slot not in use
@property (strong) NSMutableDictionary<NSString *, NSNumber *> *abSlot;  // per page: 0 = A, 1 = B
@property BOOL freezeMax;                                               // Freeze on: the analyser only rises
@property (strong) MKLed *bandAuto, *bandDynOff, *bandGq;            // Auto threshold, bypass dynamics, gain-Q interaction
@property (strong) MKPush *bandStatic;                                  // clear dynamics: range back to 0
@property (strong) NSMutableArray<MKPick *> *picks;
@property BOOL matching;                       // EQ Match is listening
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
@property (strong) MKPush *filesBtn, *resetAppsBtn, *scopeBtn, *webBtn, *updBtn;
@property (strong) NSTextField *updNote;                          // under the update button: a new version and what is new in it
@property BOOL updQuiet;                                          // the check was the window's own: a failure is not shown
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

// A level readout that reads like a meter's peak display: it holds the peak for a second, changes at most four
// times a second, and goes to "−∞" only after 1.5 s of real silence (it used to flip between a number and "—"
// many times a second at the edge of silence, so the text kept changing its width).
typedef struct { float peak; double peakT, shownT, quietT; NSString *text; } ReadoutHold;
static NSString *Readout(ReadoutHold *h, float db, BOOL live, double now) {
    if (!live) db = -200;
    if (db > -90) h->quietT = 0; else if (!h->quietT) h->quietT = now;
    if (db >= h->peak || now - h->peakT > 1.0) { h->peak = db; h->peakT = now; }
    if (h->text && now - h->shownT < 0.25) return h->text;
    BOOL silent = h->quietT && now - h->quietT > 1.5;
    float v = fmaxf(h->peak, -89.9f);
    h->text = silent || h->peak <= -120 ? @"−∞ dB" : [NSString stringWithFormat:@"%+.1f dB", v];
    h->shownT = now;
    return h->text;
}

@implementation MonaSettings {
    ReadoutHold _inHold, _outHold; NSString *_inVal, *_outVal;
    chain_file _f;
    int64_t _mtime;
    BOOL _dirty; double _lastFlush, _lastPoll, _lastList;
    FFTSetup _fft; float _spec[256], _hold[256], _holdT[256];
    float _eqDyn[MM_BANDS], _eqLvl[MM_BANDS]; float _winN[8192]; int _winLen;
    float _pre[256], _ext[256], _match[256], _mIn[256], _mRef[256]; int _mN; BOOL _grouping, _direct;
    BOOL _gesture; NSString *_lastKey; double _lastSetT;
}

// ---- model

- (NSString *)chainTarget { return [self.target isEqual:@"setup"] ? @"voice" : self.target; }
- (chain_params *)P { return chain_find(&_f, self.chainTarget.UTF8String, true); }
- (BOOL)isApp { return chain_is_app(self.chainTarget.UTF8String); }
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
    [self.plugs setNeedsDisplay:YES]; [self.chain setNeedsDisplay:YES];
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
// Everything you can click: knobs, lamps, buttons, segments, lists, the EQ display, the plugin row, the sidebar.
- (void)collectClickables:(NSView *)v into:(NSMutableArray *)out {
    if (v.hidden || v.alphaValue < 0.05 || v.frame.size.width < 2 || v.frame.size.height < 2) return;
    for (Class c in @[[MKKnob class], [MKLed class], [MKSeg class], [MKPick class], [MKHold class], [MKPush class], [MKBandPop class],
                      [NSButton class], [NSPopUpButton class], [MKEQ class], [MKPlugs class], [MKChain class], [MKSidebar class]])
        if ([v isKindOfClass:c]) { [out addObject:v]; if (![v isKindOfClass:[MKEQ class]]) return; break; }   // the EQ display holds its own controls
    for (NSView *c in v.subviews) [self collectClickables:c into:out];
}
// A click in the middle of a control (and near both ends of a wide one) must reach that control, not a view on top of it.
static int gHitChecked;
- (int)hitCheckNamed:(NSString *)name {
    NSView *root = self.window.contentView; int bad = 0;
    NSMutableArray<NSView *> *cs = [NSMutableArray array]; [self collectClickables:root into:cs];
    gHitChecked += (int)cs.count;
    for (NSView *v in cs) {
        NSRect b = v.bounds;
        if ([v isKindOfClass:[MKPlugs class]] && ((MKPlugs *)v).hintEnd > 0) b.size.width = ((MKPlugs *)v).hintEnd;   // its right end belongs to the app's switches
        NSMutableArray *pts = [NSMutableArray arrayWithObject:[NSValue valueWithPoint:NSMakePoint(NSMidX(b), NSMidY(b))]];
        if ([v isKindOfClass:[MKChain class]]) { [pts removeAllObjects]; b = NSMakeRect(0, 4, b.size.width, 30); [pts addObject:[NSValue valueWithPoint:NSMakePoint(NSMidX(b), NSMidY(b))]]; }   // its first line (the second ends at the app switches)
        if (b.size.width > 60 && ![v isKindOfClass:[MKKnob class]])
            for (NSNumber *f in @[@0.12, @0.88]) [pts addObject:[NSValue valueWithPoint:NSMakePoint(NSMinX(b) + b.size.width * f.doubleValue, NSMidY(b))]];
        for (NSValue *pv in pts) {
            NSPoint inRoot = [root.superview convertPoint:pv.pointValue fromView:v];
            if (!NSPointInRect([root convertPoint:inRoot fromView:root.superview], root.visibleRect)) continue;   // scrolled away
            NSView *h = [root hitTest:inRoot];
            if (h == v || [h isDescendantOf:v]) continue;
            NSString *vn = [v isKindOfClass:[MKLed class]] ? ((MKLed *)v).title : [v isKindOfClass:[MKKnob class]] ? ((MKKnob *)v).key : [v isKindOfClass:[MKPush class]] ? ((MKPush *)v).label : @"";
            printf("  [%s] click does not reach %s \"%s\": %s is on top\n", name.UTF8String, NSStringFromClass(v.class).UTF8String, vn.UTF8String, NSStringFromClass(h.class).UTF8String ?: "nothing");
            bad++; break;
        }
    }
    return bad;
}
// ---- evenness: what is drawn inside a control sits on the control's middle line.
// A view is drawn alone (at 4x) into a bitmap; in a region, the "ink" (pixels brighter than halfway between the
// region's darkest and brightest) is counted per row: see below for top and bottom. Returns NAN when there is no ink.
static double InkMidY(NSBitmapImageRep *rep, NSView *v, NSRect r) {
    CGFloat sc = rep.pixelsHigh / v.bounds.size.height;
    if (!v.isFlipped) r.origin.y = v.bounds.size.height - NSMaxY(r);
    int x0 = (int)floor(NSMinX(r) * sc), x1 = (int)ceil(NSMaxX(r) * sc), y0 = (int)floor(NSMinY(r) * sc), y1 = (int)ceil(NSMaxY(r) * sc);
    x0 = MAX(0, x0); y0 = MAX(0, y0); x1 = MIN((int)rep.pixelsWide, x1); y1 = MIN((int)rep.pixelsHigh, y1);
    if (x1 - x0 < 2 || y1 - y0 < 2) return NAN;
    double lo = 1, hi = 0;
    NSMutableData *lum = [NSMutableData dataWithLength:sizeof(double) * (size_t)((x1 - x0) * (y1 - y0))]; double *L = lum.mutableBytes;
    for (int y = y0; y < y1; y++) for (int x = x0; x < x1; x++) {
        NSUInteger px[4] = {0}; [rep getPixel:px atX:x y:y];
        double l = (0.3 * px[0] + 0.59 * px[1] + 0.11 * px[2]) / 255.0;
        L[(y - y0) * (x1 - x0) + (x - x0)] = l; lo = MIN(lo, l); hi = MAX(hi, l);
    }
    if (hi - lo < 0.18) return NAN;
    double th = lo + 0.5 * (hi - lo); int cnt[4096] = {0}, mx = 0;
    for (int y = y0; y < y1 && y - y0 < 4096; y++) { for (int x = x0; x < x1; x++) if (L[(y - y0) * (x1 - x0) + (x - x0)] > th) cnt[y - y0]++; mx = MAX(mx, cnt[y - y0]); }
    // top: the first row with some ink (capitals and tall letters); bottom: the last dense row (the baseline, not
    // the thin descenders of g, p, y). For text that is its capital height; for a lamp or a × the shape itself.
    int f = -1, l = -1;
    for (int y = 0; y < y1 - y0 && y < 4096; y++) { if (f < 0 && cnt[y] >= MAX(1, 0.12 * mx)) f = y; if (cnt[y] >= MAX(1, 0.3 * mx)) l = y; }
    if (f < 0) return NAN;
    double c = (y0 + (f + l + 1) / 2.0) / sc;
    return v.isFlipped ? c : v.bounds.size.height - c;
}
static int gInkChecked;
- (void)collectInk:(NSView *)v into:(NSMutableArray *)out {
    if (v.hidden || v.alphaValue < 0.05 || v.frame.size.width < 2) return;
    for (Class c in @[[MKPush class], [MKSeg class], [MKLed class], [MKChain class], [MKPick class], [MKHold class]]) if ([v isKindOfClass:c]) { [out addObject:v]; return; }
    if ([v isKindOfClass:[MKPanel class]]) [out addObject:v];          // its header row, then what is inside
    for (NSView *c in v.subviews) [self collectInk:c into:out];
}
- (int)inkCheckNamed:(NSString *)name {
    NSMutableArray<NSView *> *vs = [NSMutableArray array]; [self collectInk:self.window.contentView into:vs];
    int bad = 0;
    for (NSView *v in vs) {
        NSSize bs = v.bounds.size;                                      // drawn at 4x: quarter-point steps, not whole pixels
        NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:(NSInteger)ceil(bs.width * 4) pixelsHigh:(NSInteger)ceil(bs.height * 4)
                                                                     bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
        rep.size = bs;
        [v cacheDisplayInRect:v.bounds toBitmapImageRep:rep];
        NSMutableArray *parts = [NSMutableArray array];            // {what, region, the middle line it must sit on}
        void (^part)(NSString *, NSRect, CGFloat) = ^(NSString *w, NSRect r, CGFloat mid) { [parts addObject:@[w, [NSValue valueWithRect:r], @(mid)]]; };
        NSRect b = v.bounds; CGFloat tol = 0.5;
        if ([v isKindOfClass:[MKPush class]]) {
            NSRect in = NSInsetRect(b, 1, 1.5);
            part(((MKPush *)v).label, NSMakeRect(in.origin.x + 4, in.origin.y + 2.5, in.size.width - 8, in.size.height - 5.5), NSMidY(in));
        } else if ([v isKindOfClass:[MKSeg class]]) {
            MKSeg *sg = (MKSeg *)v;
            for (NSUInteger i = 0; i < sg.titles.count; i++) { NSRect sr = NSInsetRect([sg seg:i], 4, 3.5); part(sg.titles[i], sr, NSMidY(b)); }
        } else if ([v isKindOfClass:[MKLed class]]) {
            MKLed *ld = (MKLed *)v; CGFloat cy = v.isFlipped ? 10 : b.size.height - 10;
            if (ld.title.length || ld.stateText) part([@"lamp label " stringByAppendingString:ld.title ?: @""], NSMakeRect(22, 0, b.size.width - 22, b.size.height), cy);
        } else if ([v isKindOfClass:[MKPick class]] || [v isKindOfClass:[MKHold class]]) {
            part(NSStringFromClass(v.class), NSInsetRect(b, 4, 3), NSMidY(b));
        } else if ([v isKindOfClass:[MKPanel class]]) {
            // the header row: the ON lamp, the printed title and every button or lamp on that row share one line
            MKPanel *pn = (MKPanel *)v; if (!pn.title.length) continue;
            CGFloat line = pn.power ? NSMinY(pn.power.frame) + 10 : NAN, tx = pn.power ? NSMaxX(pn.power.frame) + 10 : 24;
            CGFloat tw = [Silk(pn.title) sizeWithAttributes:@{NSFontAttributeName: F(11, NSFontWeightSemibold), NSKernAttributeName: @0.9}].width;
            if (isnan(line)) {                                          // no lamp: the title's own line is the row's
                for (NSView *sv in pn.subviews) sv.hidden = YES;       // measure the title alone
                NSBitmapImageRep *r2 = [pn bitmapImageRepForCachingDisplayInRect:pn.bounds]; [pn cacheDisplayInRect:pn.bounds toBitmapImageRep:r2];
                for (NSView *sv in pn.subviews) sv.hidden = NO;
                line = InkMidY(r2, pn, NSMakeRect(tx, 4, tw, 24));
                if (isnan(line)) continue;
            } else part([pn.title stringByAppendingString:@" title"], NSMakeRect(tx, 4, tw, 26), line);
            for (NSView *sv in pn.subviews) {
                if (sv.hidden || sv == pn.power || NSMinY(sv.frame) > 24 || NSMaxY(sv.frame) < 14) continue;
                CGFloat m = [sv isKindOfClass:[MKLed class]] ? NSMinY(sv.frame) + 10 : NSMidY(sv.frame);
                if (![sv isKindOfClass:[MKLed class]] && ![sv isKindOfClass:[MKPush class]] && ![sv isKindOfClass:[MKPick class]]) continue;
                if (fabs(m - line) > 0.5) {
                    NSString *nm = [sv isKindOfClass:[MKPush class]] ? ((MKPush *)sv).label : [sv isKindOfClass:[MKLed class]] ? ((MKLed *)sv).title : @"menu";
                    printf("  [%s] not level: \"%s\" in the %s header sits %+.1f pt off its line\n", name.UTF8String, nm.UTF8String, pn.title.UTF8String, m - line);
                    bad++;
                }
                gInkChecked++;
            }
        } else if ([v isKindOfClass:[MKChain class]]) {
            MKChain *ch = (MKChain *)v; chain_entry *e = ch.entry ? ch.entry() : NULL; if (!e) continue;
            FlowItem seq[CHAIN_STAGES + CHAIN_PLUGS + 1]; int n = [ch sequence:seq entry:e];
            NSArray<NSValue *> *rs = [ch layout:seq n:n entry:e];
            for (NSUInteger i = 0; i < rs.count; i++) {
                NSRect c = rs[i].rectValue; NSString *t = [ch title:seq[i] entry:e]; CGFloat m = NSMidY(c);
                if (seq[i].kind == 2) { part(@"+ PLUGIN", NSInsetRect(c, 6, 4), m); continue; }
                part([t stringByAppendingString:@" lamp"], NSMakeRect(c.origin.x + 8, m - 6, 12, 12), m);
                CGFloat tx = c.origin.x + 23;
                if (seq[i].kind == 1) { part([t stringByAppendingString:@" AU badge"], NSMakeRect(tx + 3, c.origin.y + 9, 15, c.size.height - 18), m); tx += 27; }
                part(t, NSMakeRect(tx, c.origin.y + 4, NSMaxX(c) - tx - (seq[i].kind == 1 ? 22 : 8), c.size.height - 8), m);
                if (seq[i].kind == 1) part([t stringByAppendingString:@" ×"], NSMakeRect(NSMaxX(c) - 18, c.origin.y + 4, 14, c.size.height - 8), m);
                if (i + 1 < rs.count && NSMinY(rs[i + 1].rectValue) == NSMinY(c))
                    part(@"›", NSMakeRect(NSMaxX(c) + 2, c.origin.y + 4, NSMinX(rs[i + 1].rectValue) - NSMaxX(c) - 4, c.size.height - 8), m);
            }
        }
        for (NSArray *pt in parts) {
            gInkChecked++;
            double y = InkMidY(rep, v, [pt[1] rectValue]), want = [pt[2] doubleValue];
            if (isnan(y) || fabs(y - want) <= tol) continue;
            printf("  [%s] not level: \"%s\" in %s sits %+.1f pt off its middle line\n", name.UTF8String, [pt[0] UTF8String], NSStringFromClass(v.class).UTF8String, y - want);
            bad++;
        }
    }
    return bad;
}
- (int)layoutCheckNamed:(NSString *)name {
    NSView *root = self.window.contentView;
    int rbad = 0;
    if (!self.inLabel.hidden) {                                        // the level readouts with their longest values must fit
        NSString *si = _inVal, *so = _outVal; _inVal = _outVal = @"-88.8 dB"; [self showReadouts];
        for (NSTextField *t in @[self.inLabel, self.outLabel]) {
            CGFloat need = [t.stringValue sizeWithAttributes:@{NSFontAttributeName: t.font}].width;
            if (need > t.frame.size.width - 4) { printf("  [%s] level readout cut: \"%s\" needs %.0f pt, has %.0f\n", name.UTF8String, t.stringValue.UTF8String, need, t.frame.size.width); rbad++; }
        }
        _inVal = si; _outVal = so; [self showReadouts];
    }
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
    int bad = rbad;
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
                bad += [self hitCheckNamed:name];
                if (tab == 0) bad += [self inkCheckNamed:name];
            }
        }
    }
    printf("clicks checked on %d controls (all pages, sizes and effect tabs)\n", gHitChecked);
    printf("evenness checked on %d labels, lamps and marks\n", gInkChecked);
    printf("%s (%d)\n", bad ? "layout problems found" : "layout clean", bad);
    return bad == 0;
}
- (BOOL)selfTest {
    int fails = 0; gSelfTesting = YES;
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
            {   // EQ in the Pro-Q layout: the band panel follows the selection and shows what the band uses
                [self selectBand:-1];
                CHECK(self.bandPop.hidden && !self.bandHint.hidden, "no band selected: the card is away, the hint is there");
                [self selectBand:2]; [self set:@"eq3.range" value:0]; [self flush]; [self placePop];
                int vis = 0; for (MKKnob *k in self.bandKnobs) vis += !k.hidden;
                CHECK(!self.bandPop.hidden && vis == 4, "static band: Freq, Gain, Q, Range");
                [self set:@"eq3.range" value:-6]; [self flush]; [self placePop];
                vis = 0; for (MKKnob *k in self.bandKnobs) vis += !k.hidden;
                CHECK(vis == 5 && self.bandAuto.hidden == NO, "dynamic band, set threshold: the Threshold knob appears");
                CHECK(!self.bandDynOff.hidden && !self.bandStatic.hidden && !self.bandGq.hidden, "dynamic bell: Gain-Q, Auto, Dyn off and Static in the card");
                CHECK(NSMaxX(self.bandStatic.frame) < self.bandPrev.frame.origin.x - 4 && NSMaxX(self.bandKnobs[4].frame) < self.bandStatic.frame.origin.x, "dynamic bell: the switch column sits between the knobs and the band buttons");
                self.bandStatic.pressed(); [self flush];
                CHECK([self P]->eq_range[2] == 0 && self.bandStatic.hidden, "Static: the band is plain again");
                [self set:@"eq3.range" value:-6]; [self flush]; [self placePop];
                [self set:@"eq3.auto" value:1]; [self flush]; [self placePop];
                vis = 0; for (MKKnob *k in self.bandKnobs) vis += !k.hidden;
                CHECK(vis == 4, "auto threshold: the Threshold knob goes away");
                [self set:@"eq3.auto" value:0]; [self set:@"eq3.type" value:EQ_NOTCH]; [self flush]; [self placePop];
                vis = 0; for (MKKnob *k in self.bandKnobs) vis += !k.hidden;
                CHECK(vis == 2 && self.bandAuto.hidden && self.bandGq.hidden, "notch: frequency and Q only, no Gain-Q");
                [self set:@"eq3.type" value:EQ_LOWSHELF]; [self set:@"eq3.slope" value:6]; [self flush]; [self placePop];
                CHECK(self.bandKnobs[2].hidden && !self.bandKnobs[1].hidden, "6 dB/oct shelf: no Q knob (Q changes nothing there)");
                [self set:@"eq3.slope" value:12]; [self flush];
                [self set:@"eq3.type" value:EQ_BELL]; [self flush];
                [self selectBand:EQ_HP];
                vis = 0; for (MKKnob *k in self.bandKnobs) vis += !k.hidden;
                CHECK(vis == 1 && !self.slopeSeg.hidden && self.bandType.hidden, "high-pass: frequency and slope only");
                CHECK(self.bandPop.frame.origin.y >= NSMaxY(self.eq.frame) && NSMaxY(self.bandPop.frame) <= self.eqPanel.bounds.size.height
                      && self.bandPop.frame.origin.x >= self.eq.frame.origin.x - 0.5 && NSMaxX(self.bandPop.frame) <= NSMaxX(self.eq.frame) + 0.5,
                      "band card sits under the display, inside the module");
                float r0 = self.eq.range; self.eq.range = 6;
                [self set:@"eq3.db" value:12]; [self set:@"eq3.on" value:1]; [self flush];
                CHECK([self.eq shownRange:[self P]] >= 12, "display range opens up for a band past it");
                self.eq.range = r0;
                [self set:@"eq3.range" value:0]; [self set:@"eq3.db" value:0]; [self set:@"eq3.on" value:0]; [self flush];
                [self selectBand:-1];
                fails += [self eqSelfTest];
            }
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
    {   // the tube's meter: dark while the module is off, whichever scale (GR / OUTPUT) is picked; lit when it is on
        float m0 = [self P]->tube_model;
        [self section:@"tube.model" on:NO]; [self flush]; [self sync];
        [self vuMode:1]; BOOL outOff = !self.vu.lamp; [self vuMode:0]; BOOL grOff = !self.vu.lamp;
        [self section:@"tube.model" on:YES]; [self flush]; [self sync];
        [self vuMode:1]; BOOL outOn = self.vu.lamp; [self vuMode:0]; BOOL grOn = self.vu.lamp;
        CHECK(outOff && grOff && outOn && grOn, "tube meter: dark while the module is off (GR and OUTPUT), lit when it is on");
        [self set:@"tube.model" value:m0]; [self flush]; [self sync];
    }
    {   // the chain: drag Reverb to the front, a plugin in front of the EQ; undo puts both back
        chain_entry *ce = [self E]; ce->nplug = 1; ce->plug[0] = (chain_plug){0x200, 'aufx', 'dely', 'appl', 1, CHAIN_STAGES};
        for (int i = 0; i < CHAIN_STAGES; i++) ce->p.ord[i] = i;
        [self plugsChanged]; [self.chain layout]; [self.chain display];
        FlowItem sq[CHAIN_STAGES + CHAIN_PLUGS + 1]; int n = [self.chain sequence:sq entry:ce];
        int rev = -1; for (int i = 0; i < n; i++) if (sq[i].kind == 0 && sq[i].idx == ST_REV) rev = i;
        [self.chain moveItem:rev to:0];
        ce = [self E]; BOOL revFirst = (int)lroundf(ce->p.ord[0]) == ST_REV && (int)lroundf(ce->p.ord[1]) == ST_GATE;
        n = [self.chain sequence:sq entry:ce];
        int pl = -1, eqAt = -1; for (int i = 0; i < n; i++) { if (sq[i].kind == 1) pl = i; if (sq[i].kind == 0 && sq[i].idx == ST_EQ) eqAt = i; }
        [self.chain moveItem:pl to:eqAt];
        ce = [self E]; BOOL plBeforeEq = ce->plug[0].pos == 4;            // Reverb, Gate, Pitch, HPF, then the plugin, then EQ
        char m1[160]; snprintf(m1, sizeof m1, "chain: Reverb dragged to the front (%d), plugin before the EQ (place %d)", revFirst, ce->plug[0].pos);
        CHECK(revFirst && plBeforeEq, m1);
        [self undo:nil]; [self undo:nil]; ce = [self E];
        BOOL back = ce->plug[0].pos == CHAIN_STAGES; for (int i = 0; i < CHAIN_STAGES; i++) if ((int)lroundf(ce->p.ord[i]) != i) back = NO;
        CHECK(back, "chain: undo brings back the default order and the plugin at the end");
        // two plugins; the first is carried from the front onto "+ PLUGIN": it lands last, after the other one
        ce->nplug = 2; ce->plug[0] = (chain_plug){0x201, 'aufx', 'dely', 'appl', 1, 0}; ce->plug[1] = (chain_plug){0x202, 'aufx', 'dely', 'appl', 1, CHAIN_STAGES};
        [self plugsChanged];
        n = [self.chain sequence:sq entry:ce];
        NSRect add = [self.chain rectOf:n - 1];
        [self.chain testDrag:0 to:NSMakePoint(NSMidX(add), NSMidY(add))]; [self.chain testRelease];
        ce = [self E]; n = [self.chain sequence:sq entry:ce];
        BOOL atEnd = ce->plug[1].id == 0x201 && ce->plug[1].pos == CHAIN_STAGES && sq[n - 2].kind == 1 && sq[n - 2].idx == 1;
        CHECK(atEnd, "chain: a plugin dropped on \"+ PLUGIN\" goes to the very end");
        ce = [self E]; ce->nplug = 0; [self plugsChanged];

        // copy a plugin with its state, paste it at the front of the chain; duplicate it; ⌘V pastes after the selected one
        ce->nplug = 1; ce->plug[0] = (chain_plug){0x301, 'aufx', 'dely', 'appl', 0, 5};
        [@"<plist>copied</plist>" writeToFile:PluginStatePath(0x301) atomically:YES encoding:NSUTF8StringEncoding error:nil];
        [self plugsChanged];
        [self.chain copyPlug:0];
        [self.chain pasteAt:0]; ce = [self E];
        n = [self.chain sequence:sq entry:ce];
        uint32_t nid = sq[0].kind == 1 ? ce->plug[sq[0].idx].id : 0;
        NSString *st = nid ? [NSString stringWithContentsOfFile:PluginStatePath(nid) encoding:NSUTF8StringEncoding error:nil] : nil;
        CHECK(ce->nplug == 2 && nid && nid != 0x301 && [st isEqual:@"<plist>copied</plist>"] && ce->plug[sq[0].idx].on == 0,
              "plugins: a copy pasted at the front, with its state under a new id and switched off like the original");
        [self.chain duplicatePlug:sq[0].idx]; ce = [self E]; n = [self.chain sequence:sq entry:ce];
        CHECK(ce->nplug == 3 && sq[0].kind == 1 && sq[1].kind == 1 && ce->plug[sq[1].idx].id == self.chain.selected, "plugins: Duplicate puts the copy right after it");
        NSEvent *cv = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:NSEventModifierFlagCommand timestamp:0 windowNumber:self.window.windowNumber
                                        context:nil characters:@"м" charactersIgnoringModifiers:@"м" isARepeat:NO keyCode:9];   // ⌘V, Russian layout
        BOOL took = [self.chain key:cv]; ce = [self E]; n = [self.chain sequence:sq entry:ce];
        CHECK(took && ce->nplug == 4 && sq[2].kind == 1 && ce->plug[sq[2].idx].id == self.chain.selected, "plugins: ⌘V (any layout) pastes after the selected plugin");
        for (int k = 0; k < 3; k++) [self undo:nil];
        ce = [self E]; CHECK(ce->nplug == 1 && ce->plug[0].id == 0x301, "plugins: undo takes the pasted copies away");
        ce->nplug = 0; [self plugsChanged];
    }
    // presets
    chain_entry *e = [self E];
    e->nplug = 3;
    for (int i = 0; i < 3; i++) { e->plug[i] = (chain_plug){0x100 + (uint32_t)i, 'aufx', 'dely', 'appl', 1, CHAIN_STAGES}; }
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
    {   // a double click on the top strip zooms the window and back, as any Mac title bar (real events through the queue)
        NSWindow *win = self.window; [win makeKeyAndOrderFront:nil];
        NSString *act = [[NSUserDefaults standardUserDefaults] persistentDomainForName:NSGlobalDomain][@"AppleActionOnDoubleClick"];
        BOOL zoomWanted = !act || [act isEqual:@"Maximize"] || [act isEqual:@"Fill"];
        NSRect before = win.frame;
        void (^dbl)(NSPoint) = ^(NSPoint pt) {
            for (int c = 1; c <= 2; c++) for (int k = 0; k < 2; k++)
                [NSApp postEvent:[NSEvent mouseEventWithType:k ? NSEventTypeLeftMouseUp : NSEventTypeLeftMouseDown location:pt modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:win.windowNumber context:nil eventNumber:0 clickCount:c pressure:k ? 0 : 1] atStart:NO];
            NSDate *end = [NSDate dateWithTimeIntervalSinceNow:0.8];        // pump the queue as the app's run loop does
            for (NSEvent *ev; (ev = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:end inMode:NSDefaultRunLoopMode dequeue:YES]) || end.timeIntervalSinceNow > 0; ) if (ev) [NSApp sendEvent:ev];
        };
        NSPoint top = NSMakePoint(NSWidth(self.root.bounds) / 2, NSHeight(self.root.bounds) - 10);
        dbl(top);
        if (zoomWanted) {
            CHECK(!NSEqualRects(win.frame, before), "double click on the title strip zooms the window");
            dbl(NSMakePoint(NSWidth(win.frame) / 2, NSHeight(win.frame) - 10));   // the window is taller now (its views follow a beat later)
            CHECK(NSEqualRects(win.frame, before), "a second double click puts it back");
        }
        NSRect f2 = win.frame; dbl(NSMakePoint(NSWidth(self.root.bounds) / 2, NSHeight(self.root.bounds) / 2));
        CHECK(NSEqualRects(win.frame, f2), "a double click in the panels does not zoom");
        [win setFrame:before display:YES];
    }
    printf("%s\n", fails ? "selftest FAILED" : "all selftest checks passed");
    return fails == 0;
    #undef CHECK
}
// Pro-Q style EQ: creating, shapes by position, 24 bands, text entry, several bands at once, zoom, grab, match.
- (int)eqSelfTest {
    __block int fails = 0;
    #define ECHECK(c, ...) do { if (c) printf("ok   "); else { printf("FAIL "); fails++; } printf(__VA_ARGS__); printf("\n"); } while (0)
    MKEQ *q = self.eq; NSRect pl = q.plot;
    [self defaults:@[@"eq", @"hpf.", @"lpf."]]; [self flush];
    {                                                                    // the panels' own switches: EQ and Tube off and back on, as they were
        [self set:@"eq2.on" value:1]; [self set:@"eq7.on" value:1]; [self set:@"tube.model" value:TUBE_MU_WARM - 1 > 0 ? TUBE_MU_WARM - 1 : 1]; [self flush];
        float m0 = [self P]->tube_model; NSMutableIndexSet *b0 = [NSMutableIndexSet indexSet];
        for (int b = 0; b < CHAIN_BANDS; b++) if ([self P]->eq_on[b] > 0.5f) [b0 addIndex:(NSUInteger)b];
        BOOL leds = self.eqPanel.power && self.tubePanel.power;
        [self section:@"eq" on:NO]; [self section:@"tube.model" on:NO]; [self flush]; [self sync];
        BOOL allOff = YES; for (int b = 0; b < CHAIN_BANDS; b++) if ([self P]->eq_on[b] > 0.5f) allOff = NO;
        BOOL dark = !self.eqPanel.power.on && !self.tubePanel.power.on && [self P]->tube_model < 1;
        [self section:@"eq" on:YES]; [self section:@"tube.model" on:YES]; [self flush]; [self sync];
        NSMutableIndexSet *b1 = [NSMutableIndexSet indexSet]; for (int b = 0; b < CHAIN_BANDS; b++) if ([self P]->eq_on[b] > 0.5f) [b1 addIndex:(NSUInteger)b];
        ECHECK(leds && allOff && dark && [b1 isEqualToIndexSet:b0] && [self P]->tube_model == m0 && self.eqPanel.power.on && self.tubePanel.power.on,
               "panel switches: EQ and Tube go off and come back with the same %lu bands and model %.0f", (unsigned long)b0.count, m0);
        [self defaults:@[@"eq", @"tube."]]; [self flush];
    }
    NSPoint mid = NSMakePoint(NSMidX(pl), [q yOf:4]);
    int b = [q createAt:NSMakePoint(pl.origin.x + 3, [q yOf:-6]) dynamic:NO]; [self flush];   // off the curve: on it the edges make shelves
    ECHECK(b >= 0 && BandShape([self P], b) == EQ_LOWCUT, "double-click at the far left (off the curve) makes a low cut");
    int b2 = [q createAt:NSMakePoint(NSMaxX(pl) - 3, [q yOf:-6]) dynamic:NO];
    int b3 = [q createAt:NSMakePoint(NSMidX(pl), pl.origin.y + 4) dynamic:NO];
    int b4 = [q createAt:mid dynamic:NO];
    int b5 = [q createAt:NSMakePoint(NSMidX(pl) + 40, [q yOf:-5]) dynamic:YES]; [self flush];
    chain_params *p = [self P];
    ECHECK(b2 >= 0 && b3 >= 0 && b4 >= 0 && BandShape(p, b2) == EQ_HIGHCUT && BandShape(p, b3) == EQ_NOTCH && BandShape(p, b4) == EQ_BELL && fabsf(p->eq_db[b4] - 4) < 0.3f,
          "far right = high cut, far low = notch, elsewhere a bell at the mouse's gain (%.1f dB)", b4 >= 0 ? p->eq_db[b4] : 0);
    ECHECK(b5 >= 0 && p->eq_db[b5] == 0 && fabsf(p->eq_range[b5] + 5) < 0.4f && p->eq_auto[b5] == 1, "⌥ while creating: a dynamic band (range %.1f, auto threshold)", b5 >= 0 ? p->eq_range[b5] : 0);
    int made = 5; while ([q createAt:NSMakePoint(NSMidX(pl) - 60 + made * 3, NSMidY(pl)) dynamic:NO] >= 0) made++;
    ECHECK(made == CHAIN_BANDS, "24 bands, then no more (%d)", made);
    [self undo:nil]; [self flush];
    ECHECK([self P]->eq_on[CHAIN_BANDS - 1] == 0 && [self P]->eq_on[CHAIN_BANDS - 2] == 1, "creating a band is one undo step");
    [q deleteBands:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(5, CHAIN_BANDS - 5)]]; [self flush];
    p = [self P];
    int on = 0; for (int i = 0; i < CHAIN_BANDS; i++) on += p->eq_on[i] > 0.5f;
    ECHECK(on == 5 && p->eq_db[10] == 0 && p->eq_type[10] == EQ_BELL && q.sel < 0, "deleting bands: they go back to free (%d left)", on);
    // text entry
    [q enter:@"A4" field:0 band:b4]; ECHECK(fabsf([self P]->eq_hz[b4] - 440) < 0.5f, "text entry: A4 = 440 Hz");
    [q enter:@"2k" field:0 band:b4]; ECHECK(fabsf([self P]->eq_hz[b4] - 2000) < 0.5f, "text entry: 2k = 2000 Hz");
    [q enter:@"C#2+13" field:0 band:b4]; ECHECK(fabsf([self P]->eq_hz[b4] - 69.82f) < 0.2f, "text entry: C#2+13 = %.2f Hz", [self P]->eq_hz[b4]);
    [q enter:@"2x" field:1 band:b4]; ECHECK(fabsf([self P]->eq_db[b4] - 6.02f) < 0.05f, "text entry: 2x = +6 dB");
    [q enter:@"-3,5" field:1 band:b4]; ECHECK(fabsf([self P]->eq_db[b4] + 3.5f) < 0.01f, "text entry: -3,5 dB");
    [q enter:@"4" field:2 band:b4]; ECHECK(fabsf([self P]->eq_q[b4] - 4) < 0.01f, "text entry: Q 4");
    ECHECK([NoteName(440) isEqual:@"A4"] && [NoteName(445) isEqual:@"A4+20"] && fabs(QuantNote(445) - 440) < 0.01, "notes: A4, A4+20, quantised back to 440 Hz");
    // several bands: a card control moves all of them (gain by the same step, frequency in proportion)
    [self flush]; p = [self P];
    float d0 = p->eq_db[b5], h0 = p->eq_hz[b5], hb = p->eq_hz[b4];
    [q selectSet:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, 0)]];
    NSMutableIndexSet *two = [NSMutableIndexSet indexSetWithIndex:(NSUInteger)b4]; [two addIndex:(NSUInteger)b5];
    [q selectSet:two];
    int lead = q.sel, other = lead == b4 ? b5 : b4;
    float lo = [self P]->eq_db[other], lh = [self P]->eq_hz[other];
    [self set:BandKey(lead, @"db") value:[self P]->eq_db[lead] + 2];
    [self set:BandKey(lead, @"hz") value:[self P]->eq_hz[lead] * 2]; [self flush];
    ECHECK(fabsf([self P]->eq_db[other] - (lo + 2)) < 0.05f && fabsf([self P]->eq_hz[other] / lh - 2) < 0.02f, "two bands selected: the card moves both");
    (void)d0; (void)h0; (void)hb;
    [q selectSet:[NSIndexSet indexSet]];
    // the mouse, as real events: drag a dot, ⌥ keeps one axis, a rectangle picks two, both move together
    NSEvent *(^ev)(NSEventType, NSPoint, NSEventModifierFlags, NSInteger) = ^NSEvent *(NSEventType t, NSPoint v, NSEventModifierFlags m, NSInteger n) {
        return [NSEvent mouseEventWithType:t location:[q convertPoint:v toView:nil] modifierFlags:m timestamp:0 windowNumber:q.window.windowNumber context:nil eventNumber:0 clickCount:n pressure:1];
    };
    void (^drag)(NSPoint, NSPoint, NSEventModifierFlags) = ^(NSPoint a, NSPoint z, NSEventModifierFlags m) {
        [q mouseDown:ev(NSEventTypeLeftMouseDown, a, m, 1)];
        for (int i = 1; i <= 8; i++) [q mouseDragged:ev(NSEventTypeLeftMouseDragged, NSMakePoint(a.x + (z.x - a.x) * i / 8, a.y + (z.y - a.y) * i / 8), m, 1)];
        [q mouseUp:ev(NSEventTypeLeftMouseUp, z, m, 1)];
    };
    [q zoomTo:EQ_F0 :EQ_F1]; [self flush];
    p = [self P]; [self set:BandKey(b4, @"hz") value:1000]; [self set:BandKey(b4, @"db") value:0]; [self flush];
    NSPoint n4 = [q node:b4 p:[self P]];
    drag(n4, NSMakePoint(n4.x + 40, n4.y + 30), 0); [self flush];
    ECHECK([self P]->eq_hz[b4] > 1150 && [self P]->eq_db[b4] > 1, "mouse: dragging a dot moves frequency and gain (%.0f Hz, %+.1f dB)", [self P]->eq_hz[b4], [self P]->eq_db[b4]);
    float hz1 = [self P]->eq_hz[b4], db1 = [self P]->eq_db[b4];
    n4 = [q node:b4 p:[self P]];
    drag(n4, NSMakePoint(n4.x + 60, n4.y + 12), NSEventModifierFlagOption); [self flush];
    ECHECK([self P]->eq_hz[b4] > hz1 * 1.1f && fabsf([self P]->eq_db[b4] - db1) < 0.05f, "mouse: ⌥-drag keeps to one direction");
    hz1 = [self P]->eq_hz[b4]; float q1 = [self P]->eq_q[b4];
    n4 = [q node:b4 p:[self P]];
    drag(n4, NSMakePoint(n4.x, n4.y + 40), NSEventModifierFlagCommand); [self flush];
    ECHECK([self P]->eq_q[b4] > q1 * 1.3f && fabsf([self P]->eq_db[b4] - db1) < 0.05f, "mouse: ⌘-drag up narrows the band (Q %.2f → %.2f)", q1, [self P]->eq_q[b4]);
    NSPoint n5 = [q node:b5 p:[self P]]; n4 = [q node:b4 p:[self P]];
    NSPoint ra = NSMakePoint(fmin(n4.x, n5.x) - 15, fmin(n4.y, n5.y) - 15), rb = NSMakePoint(fmax(n4.x, n5.x) + 15, fmax(n4.y, n5.y) + 15);
    BOOL clear = YES; for (int i = 0; i < EQ_NODES; i++) if (i != b4 && i != b5 && BandOn([self P], i) > 0.5f && NSPointInRect([q node:i p:[self P]], NSMakeRect(ra.x, ra.y, rb.x - ra.x, rb.y - ra.y))) clear = NO;
    if (clear) {
        drag(ra, rb, 0);
        ECHECK(q.picked.count == 2 && [q.picked containsIndex:(NSUInteger)b4] && [q.picked containsIndex:(NSUInteger)b5], "mouse: a rectangle selects the two bands in it");
        float h4 = [self P]->eq_hz[b4], h5 = [self P]->eq_hz[b5];
        n4 = [q node:b4 p:[self P]];
        drag(n4, NSMakePoint(n4.x - 30, n4.y), 0); [self flush];
        ECHECK([self P]->eq_hz[b4] < h4 && fabsf([self P]->eq_hz[b5] / h5 - [self P]->eq_hz[b4] / h4) < 0.02f, "mouse: dragging one of them moves both");
    } else ECHECK(NO, "mouse: room for the selection rectangle");
    [q mouseDown:ev(NSEventTypeLeftMouseDown, NSMakePoint(NSMidX(pl), NSMaxY(pl) - 5), 0, 1)]; [q mouseUp:ev(NSEventTypeLeftMouseUp, NSMakePoint(NSMidX(pl), NSMaxY(pl) - 5), 0, 1)];
    ECHECK(q.sel < 0 && q.picked.count == 0, "mouse: a click on the background puts the selection away");
    n4 = [q node:b4 p:[self P]];
    [q mouseDown:ev(NSEventTypeLeftMouseDown, n4, NSEventModifierFlagOption, 1)]; [q mouseUp:ev(NSEventTypeLeftMouseUp, n4, NSEventModifierFlagOption, 1)]; [self flush];
    ECHECK([self P]->eq_act[b4] < 0.5f && [self P]->eq_on[b4] > 0.5f, "mouse: ⌥-click bypasses a band");
    [q mouseDown:ev(NSEventTypeLeftMouseDown, n4, NSEventModifierFlagOption, 1)]; [q mouseUp:ev(NSEventTypeLeftMouseUp, n4, NSEventModifierFlagOption, 1)]; [self flush];
    [q mouseDown:ev(NSEventTypeLeftMouseDown, n4, 0, 1)]; [q mouseUp:ev(NSEventTypeLeftMouseUp, n4, 0, 1)];
    n5 = [q node:b5 p:[self P]];
    [q mouseDown:ev(NSEventTypeLeftMouseDown, n5, NSEventModifierFlagCommand, 1)]; [q mouseUp:ev(NSEventTypeLeftMouseUp, n5, NSEventModifierFlagCommand, 1)];
    ECHECK([self P]->eq_act[b4] > 0.5f && q.picked.count == 2, "mouse: ⌥-click again brings it back; ⌘-click adds a band to the selection");
    [q mouseDown:ev(NSEventTypeLeftMouseDown, NSMakePoint(NSMidX(pl), NSMaxY(pl) - 5), 0, 1)]; [q mouseUp:ev(NSEventTypeLeftMouseUp, NSMakePoint(NSMidX(pl), NSMaxY(pl) - 5), 0, 1)];
    // a new band by dragging the yellow curve, and with ⌘-click
    on = 0; for (int i = 0; i < CHAIN_BANDS; i++) on += [self P]->eq_on[i] > 0.5f;
    double cx = SpecF(0.25), cy = [q yOf:[q curveAt:cx]];
    NSPoint cp = NSMakePoint([q xOf:cx], cy);
    drag(cp, NSMakePoint(cp.x, cp.y - 25), 0); [self flush];
    int on2 = 0; for (int i = 0; i < CHAIN_BANDS; i++) on2 += [self P]->eq_on[i] > 0.5f;
    ECHECK(on2 == on + 1 && q.sel >= 0 && [self P]->eq_db[q.sel] < -1, "mouse: dragging the yellow curve down makes a cut there (%+.1f dB)", q.sel >= 0 ? [self P]->eq_db[q.sel] : 0);
    NSPoint cc = NSMakePoint([q xOf:5000], [q yOf:-6]);
    [q mouseDown:ev(NSEventTypeLeftMouseDown, cc, NSEventModifierFlagCommand, 1)]; [q mouseUp:ev(NSEventTypeLeftMouseUp, cc, NSEventModifierFlagCommand, 1)]; [self flush];
    ECHECK(q.sel >= 0 && fabsf([self P]->eq_hz[q.sel] - 5000) < 150, "mouse: ⌘-click makes a band");
    // the value display's buttons: bypass, then delete
    int vb = q.sel; NSPoint vp = [q node:vb p:[self P]];
    [q mouseMoved:ev(NSEventTypeMouseMoved, vp, 0, 0)]; [q display];
    NSRect bb = [q boxButton:0];
    if (!NSIsEmptyRect(bb)) {
        NSPoint bp = NSMakePoint(NSMidX(bb), NSMidY(bb));
        [q mouseMoved:ev(NSEventTypeMouseMoved, bp, 0, 0)]; [q display];
        [q mouseDown:ev(NSEventTypeLeftMouseDown, bp, 0, 1)]; [q mouseUp:ev(NSEventTypeLeftMouseUp, bp, 0, 1)]; [self flush];
        ECHECK([self P]->eq_act[vb] < 0.5f && [self P]->eq_on[vb] > 0.5f, "value display: the lamp bypasses the band (it stays on the display)");
        [q mouseDown:ev(NSEventTypeLeftMouseDown, bp, 0, 1)]; [q mouseUp:ev(NSEventTypeLeftMouseUp, bp, 0, 1)]; [self flush];   // back on
        [q display]; NSRect sb2 = [q boxButton:2]; NSPoint sp = NSMakePoint(NSMidX(sb2), NSMidY(sb2));
        float hz0 = [self P]->eq_hz[vb];
        [q mouseDown:ev(NSEventTypeLeftMouseDown, sp, 0, 1)]; [self flush];
        BOOL soloOn = (int)([self P]->eq_solo + 0.5f) == vb + 1;
        [q mouseDragged:ev(NSEventTypeLeftMouseDragged, NSMakePoint(sp.x, sp.y + 40), 0, 1)]; [self flush];
        float lvl = [self P]->eq_sololvl, hz1 = [self P]->eq_hz[vb];
        [q mouseUp:ev(NSEventTypeLeftMouseUp, NSMakePoint(sp.x, sp.y + 40), 0, 1)]; [self flush];
        ECHECK(soloOn && fabsf(lvl - 6) < 0.6f && fabsf(hz1 - hz0) < 1 && [self P]->eq_solo == 0, "solo: held = solo, up 40 pt = +%.1f dB listening level, frequency kept, released = off", lvl);
        [self set:@"eq.sololvl" value:0]; [self flush];
        {                                                                // solo + wheel (Pro-Q 3): Q changes, the heard edges follow, a drag goes on without a jump
            [self set:BandKey(vb, @"type") value:EQ_BELL]; [self set:BandKey(vb, @"q") value:1]; [self flush];
            [q mouseDown:ev(NSEventTypeLeftMouseDown, sp, 0, 1)]; [self flush];
            double lo0, hi0; [q soloEdges:vb p:[self P] lo:&lo0 hi:&hi0];
            CGEventRef ce = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitPixel, 1, -40);
            [q scrollWheel:[NSEvent eventWithCGEvent:ce]]; CFRelease(ce); [self flush];
            float qw = [self P]->eq_q[vb]; double lo1, hi1; [q soloEdges:vb p:[self P] lo:&lo1 hi:&hi1];
            [q mouseDragged:ev(NSEventTypeLeftMouseDragged, sp, NSEventModifierFlagCommand, 1)]; [self flush];
            float qd = [self P]->eq_q[vb];
            [q mouseUp:ev(NSEventTypeLeftMouseUp, sp, 0, 1)]; [self flush];
            float hz = [self P]->eq_hz[vb];
            ECHECK(qw > 1.2f && hi1 / lo1 < hi0 / lo0 && fabs(lo1 * hi1 / (hz * hz) - 1) < 0.01 && fabsf(qd - qw) < 0.02f && [self P]->eq_solo == 0,
                   "solo wheel: Q 1 → %.2f, heard span %.2f → %.2f oct around the band, ⌘-drag goes on from it (%.2f)", qw, log2(hi0 / lo0), log2(hi1 / lo1), qd);
            [self set:BandKey(vb, @"q") value:1]; [self flush];
        }
        // dragging past the top of the range (the 31.12 screen recording): the range opens up once, the gain never jumps or swings back
        {
            float r0 = q.range; q.range = 12;
            [self set:BandKey(vb, @"type") value:EQ_BELL]; [self set:BandKey(vb, @"db") value:0]; [self set:BandKey(vb, @"q") value:1]; [self flush]; [q display];
            NSPoint d0 = [q node:vb p:[self P]];
            [q mouseDown:ev(NSEventTypeLeftMouseDown, d0, 0, 1)];
            float last = 0, worst = 0; BOOL mono = YES; int opened = 0; float rPrev = [q curRange];
            for (int k = 1; k <= 160; k++) {                             // up 2 pt a step, then back down
                CGFloat y = d0.y + (k <= 80 ? k : 160 - k) * 2;
                [q mouseDragged:ev(NSEventTypeLeftMouseDragged, NSMakePoint(d0.x, y), 0, 1)]; [self flush];
                float g = [self P]->eq_db[vb], rn = [q curRange];
                if (rn != rPrev) { opened++; rPrev = rn; }
                worst = fmaxf(worst, fabsf(g - last));
                if ((k <= 80 && g < last - 0.05f) || (k > 80 && g > last + 0.05f)) mono = NO;
                last = g;
            }
            [q mouseUp:ev(NSEventTypeLeftMouseUp, d0, 0, 1)]; [self flush];
            ECHECK(mono && worst < 1.5f && opened <= 1, "drag past the range: gain moves with the mouse only (biggest step %.1f dB, range changed %d time(s) while held)", worst, opened);
            q.range = r0; [self set:BandKey(vb, @"db") value:0]; [self flush];
        }
        {                                                                // the tent under the box keeps it up and holds the band (Pro-Q 3)
            [self set:BandKey(vb, @"type") value:EQ_BELL]; [self set:BandKey(vb, @"db") value:0]; [self set:BandKey(vb, @"hz") value:1000]; [self flush];
            float onW[CHAIN_BANDS]; for (int b = 0; b < CHAIN_BANDS; b++) { onW[b] = [self P]->eq_on[b]; if (b != vb) [self set:BandKey(b, @"on") value:0]; }   // nothing else near
            [self flush]; [q pick:-1]; NSPoint t0 = [q node:vb p:[self P]];
            [q mouseMoved:ev(NSEventTypeMouseMoved, t0, 0, 0)]; [q display];
            NSRect b0 = [q boxButton:0];
            NSPoint tp = NSMakePoint(t0.x - 22, t0.y + 6);                  // in the tent: beside the dot, under the box
            [q mouseMoved:ev(NSEventTypeMouseMoved, tp, 0, 0)]; [q display];
            BOOL kept = !NSIsEmptyRect([q boxButton:0]);
            [q mouseDown:ev(NSEventTypeLeftMouseDown, tp, 0, 1)]; [q mouseUp:ev(NSEventTypeLeftMouseUp, tp, 0, 1)]; [self flush];
            NSPoint away = NSMakePoint(t0.x - 140, t0.y - 60);
            [q mouseMoved:ev(NSEventTypeMouseMoved, away, 0, 0)]; [q display];
            ECHECK(!NSIsEmptyRect(b0) && kept && q.sel == vb && ![q inBox:NSMakePoint(NSMidX(b0), NSMidY(b0))] && NSIsEmptyRect([q boxButton:0]),
                   "tent: the box stays while the mouse is in its tent, a click there picks the band, away it goes");
            for (int b = 0; b < CHAIN_BANDS; b++) if (b != vb) [self set:BandKey(b, @"on") value:onW[b]];
            [self flush];
        }
        {                                                                // dynamic band (Pro-Q 3): the reach is a filled shape, its ▲▼ handle past the tip sets the range
            [self set:BandKey(vb, @"type") value:EQ_BELL]; [self set:BandKey(vb, @"hz") value:1000]; [self set:BandKey(vb, @"db") value:0];
            [self set:BandKey(vb, @"range") value:-6]; [self flush]; [q display];
            NSPoint t0 = [q node:vb p:[self P]]; CGFloat ry = [q yOf:-6 * [self P]->eq_scale / 100];
            NSPoint hp = NSMakePoint(t0.x, ry - 5);                      // on the handle, just below the tip
            BOOL hit = [q hitRangeBar:hp] == vb;
            [q mouseDown:ev(NSEventTypeLeftMouseDown, hp, 0, 1)];
            int mode = [q dragMode];
            for (int k = 1; k <= 10; k++) { [q mouseDragged:ev(NSEventTypeLeftMouseDragged, NSMakePoint(hp.x, hp.y - 2 * k), 0, 1)]; [self flush]; }
            [q mouseUp:ev(NSEventTypeLeftMouseUp, NSMakePoint(hp.x, hp.y - 20), 0, 1)]; [self flush];
            float rg = [self P]->eq_range[vb], want = (float)([q dbOf:ry - 20] * 100 / [self P]->eq_scale);
            ECHECK(hit && rg < -6.5f && fabsf(rg - want) < 1.0f, "dynamic handle: grabbed past the tip, dragged down 20 pt the range goes -6 → %.1f dB (mouse says %.1f)", rg, want); (void)mode;
            [self set:BandKey(vb, @"range") value:0]; [self flush];
        }
        {                                                                // the shape button opens a row of shape pictures; one click there sets the shape
            [self set:BandKey(vb, @"type") value:EQ_BELL]; [self set:BandKey(vb, @"hz") value:1000]; [self flush];
            [q pick:vb]; NSPoint t0 = [q node:vb p:[self P]];
            [q mouseMoved:ev(NSEventTypeMouseMoved, t0, 0, 0)]; [q display];
            NSRect sb = [q boxButton:1]; NSPoint sp = NSMakePoint(NSMidX(sb), NSMidY(sb));
            [q mouseDown:ev(NSEventTypeLeftMouseDown, sp, 0, 1)]; [q mouseUp:ev(NSEventTypeLeftMouseUp, sp, 0, 1)];
            [q mouseMoved:ev(NSEventTypeMouseMoved, sp, 0, 0)]; [q display];   // another band's dot under the box must not take it
            BOOL open = [q stripBand] == vb; NSRect hb = [q stripButton:4];   // kShapeOrder[4] = high cut
            NSPoint hp = NSMakePoint(NSMidX(hb), NSMidY(hb));
            [q mouseMoved:ev(NSEventTypeMouseMoved, hp, 0, 0)]; [q display];
            BOOL kept = [q stripBand] == vb;                             // the box stays while the mouse is over the strip
            [q mouseDown:ev(NSEventTypeLeftMouseDown, hp, 0, 1)]; [q mouseUp:ev(NSEventTypeLeftMouseUp, hp, 0, 1)]; [self flush];
            BOOL set = (int)([self P]->eq_type[vb] + 0.5f) == EQ_HIGHCUT;
            [self undo:nil]; [self flush];
            BOOL undone = (int)([self P]->eq_type[vb] + 0.5f) == EQ_BELL;
            ECHECK(open && !NSIsEmptyRect(hb) && kept && set && [q stripBand] < 0 && undone,
                   "shape strip: opens from the box, stays under the mouse, sets the shape in one click, ⌘Z undoes it (%d %d %d %d %d)", open, kept, set, [q stripBand] < 0, undone);
        }
        {                                                                // ⌘Z after a mouse drag, typed with the Russian layout ("я" on the Z key)
            [self set:BandKey(vb, @"type") value:EQ_BELL]; [self set:BandKey(vb, @"db") value:0]; [self flush]; [q display];
            NSPoint u0 = [q node:vb p:[self P]];
            gTestMouse = YES; _gesture = NO;                              // as with a real button held: one drag = one undo step
            [q mouseDown:ev(NSEventTypeLeftMouseDown, u0, 0, 1)];
            for (int k = 1; k <= 10; k++) [q mouseDragged:ev(NSEventTypeLeftMouseDragged, NSMakePoint(u0.x, u0.y + k * 3), 0, 1)];
            [q mouseUp:ev(NSEventTypeLeftMouseUp, NSMakePoint(u0.x, u0.y + 30), 0, 1)]; [self flush];
            gTestMouse = NO; _gesture = NO;                               // the 60 Hz tick does this once the button is up
            float moved = [self P]->eq_db[vb];
            NSEvent *(^key)(NSEventModifierFlags) = ^NSEvent *(NSEventModifierFlags m) {
                return [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:m timestamp:0 windowNumber:self.window.windowNumber
                                         context:nil characters:@"я" charactersIgnoringModifiers:@"я" isARepeat:NO keyCode:kKeyZ];
            };
            [self.window makeFirstResponder:q];
            BOOL took = [self historyKey:key(NSEventModifierFlagCommand)]; [self flush]; float undone = [self P]->eq_db[vb];
            [self historyKey:key(NSEventModifierFlagCommand | NSEventModifierFlagShift)]; [self flush]; float redone = [self P]->eq_db[vb];
            ECHECK(took && moved > 1 && fabsf(undone) < 0.05f && fabsf(redone - moved) < 0.05f,
                   "⌘Z with the Russian layout: a dragged band (%+.1f dB) goes back (%+.1f), ⇧⌘Z brings it again (%+.1f)", moved, undone, redone);
            [self set:BandKey(vb, @"db") value:0]; [self flush];
        }
        {                                                                // a +30 dB bell at 5 Hz opens the range: it counts down to the display's 5 Hz edge
            float r0 = q.range; q.range = 12;
            [self set:BandKey(vb, @"type") value:EQ_BELL]; [self set:BandKey(vb, @"hz") value:5.5f]; [self set:BandKey(vb, @"db") value:20]; [self flush];
            float rr = [q shownRange:[self P]];
            ECHECK(rr >= 20, "range: a +20 dB bell at 5.5 Hz opens the range to %g dB", rr);
            q.range = r0; [self set:BandKey(vb, @"db") value:0]; [self set:BandKey(vb, @"hz") value:1000]; [self flush];
        }
        {                                                                // new band shapes by place (Pro-Q 3): curve ends = shelf, far edge away from it = cut
            NSRect pl = q.plot; CGFloat xl = pl.origin.x + pl.size.width * 0.03, xh = NSMaxX(pl) - pl.size.width * 0.03;
            double lm = [q curRange] * 1.15;
            CGFloat yl = [q yOf:fmin(fmax([q curveAt:[q hzOf:xl]], -lm), lm)], yh = [q yOf:fmin(fmax([q curveAt:[q hzOf:xh]], -lm), lm)], off = pl.size.height * 0.3;
            int onLine = [q shapeAt:NSMakePoint(xl, yl)];
            int edge = [q shapeAt:NSMakePoint(xl, yl > NSMidY(pl) ? yl - off : yl + off)];
            CGFloat x10 = [q xOf:10], y10 = [q yOf:[q curveAt:10]];
            int at10 = [q shapeAt:NSMakePoint(x10, y10 > NSMidY(pl) ? y10 - off : y10 + off)];
            int hiLine = [q shapeAt:NSMakePoint(xh, yh)];
            ECHECK(onLine == EQ_LOWSHELF && edge == EQ_LOWCUT && at10 == EQ_BELL && hiLine == EQ_HIGHSHELF,
                   "new band shape: on the curve at the edge = shelf, far edge off it = cut, 10 Hz off it = bell (%d %d %d %d)", onLine, edge, at10, hiLine);
        }
        // a cut's dot goes up and down with its Q (Pro-Q 3), the notch's Q follows the mouse too
        [self set:BandKey(vb, @"type") value:EQ_LOWCUT]; [self set:BandKey(vb, @"slope") value:12]; [self set:BandKey(vb, @"q") value:0.71f]; [self flush]; [q display];
        NSPoint c0 = [q node:vb p:[self P]];
        [q mouseDown:ev(NSEventTypeLeftMouseDown, c0, 0, 1)];
        [q mouseDragged:ev(NSEventTypeLeftMouseDragged, NSMakePoint(c0.x, c0.y + 30), 0, 1)]; [self flush];
        float cq = [self P]->eq_q[vb]; NSPoint c1 = [q node:vb p:[self P]];
        [q mouseUp:ev(NSEventTypeLeftMouseUp, NSMakePoint(c0.x, c0.y + 30), 0, 1)]; [self flush];
        ECHECK(cq > 1.2f && fabs(c1.y - (c0.y + 30)) < 1.5, "cut: dragging the dot up 30 pt raises Q to %.2f and the dot stays under the mouse (%.1f pt)", cq, c1.y - c0.y);
        {                                                                // and smoothly: no point of the way moves Q by more than a few per cent
            [self set:BandKey(vb, @"slope") value:48]; [self set:BandKey(vb, @"q") value:0.71f]; [self flush]; [q display];
            NSPoint s0 = [q node:vb p:[self P]]; float qPrev = 0.71f, worst = 0;
            [q mouseDown:ev(NSEventTypeLeftMouseDown, s0, 0, 1)];
            for (int k = 1; k <= 60; k++) {
                [q mouseDragged:ev(NSEventTypeLeftMouseDragged, NSMakePoint(s0.x, s0.y + (k <= 30 ? k : 60 - k)), 0, 1)]; [self flush];
                float qn = [self P]->eq_q[vb]; worst = fmaxf(worst, fabsf(logf(qn / qPrev))); qPrev = qn;
            }
            [q mouseUp:ev(NSEventTypeLeftMouseUp, s0, 0, 1)]; [self flush];
            ECHECK(worst < 0.03f && fabsf(qPrev - 0.71f) < 0.02f, "cut 48 dB/oct: Q moves at most %.1f %% a point and comes back to %.2f", worst * 100, qPrev);
            [self set:BandKey(vb, @"slope") value:12];
        }
        [self set:BandKey(vb, @"type") value:EQ_NOTCH]; [self set:BandKey(vb, @"q") value:2]; [self flush]; [q display];
        c0 = [q node:vb p:[self P]];
        [q mouseDown:ev(NSEventTypeLeftMouseDown, c0, 0, 1)];
        [q mouseDragged:ev(NSEventTypeLeftMouseDragged, NSMakePoint(c0.x, c0.y - 40), 0, 1)]; [self flush];
        float nq = [self P]->eq_q[vb];
        [q mouseUp:ev(NSEventTypeLeftMouseUp, NSMakePoint(c0.x, c0.y - 40), 0, 1)]; [self flush];
        ECHECK(nq < 1.5f, "notch: dragging down widens it (Q 2 → %.2f)", nq);
        [self set:BandKey(vb, @"type") value:EQ_BELL]; [self set:BandKey(vb, @"q") value:1]; [self flush];
        [q mouseMoved:ev(NSEventTypeMouseMoved, [q node:vb p:[self P]], 0, 0)]; [q display]; NSRect db2 = [q boxButton:3];
        NSPoint dp = NSMakePoint(NSMidX(db2), NSMidY(db2));
        [q mouseDown:ev(NSEventTypeLeftMouseDown, dp, 0, 1)]; [q mouseUp:ev(NSEventTypeLeftMouseUp, dp, 0, 1)]; [self flush];
        ECHECK([self P]->eq_on[vb] < 0.5f && [self P]->eq_hz[vb] == KeyInfo(BandKey(vb, @"hz"))->def, "value display: × deletes the band");
    } else ECHECK(NO, "value display shows up next to the dot under the mouse");
    [q mouseExited:ev(NSEventTypeMouseMoved, NSZeroPoint, 0, 0)];
    // zoom by dragging the frequency scale up
    NSPoint sp = NSMakePoint([q xOf:1000], pl.origin.y - 8);
    drag(sp, NSMakePoint(sp.x, sp.y - 60), 0);
    ECHECK(q.zoomHi / q.zoomLo < EQ_F1 / EQ_F0 * 0.5 && fabs([q xOf:1000] - sp.x) < 3, "mouse: dragging the scale zooms in at the clicked frequency (%.0f – %.0f Hz)", q.zoomLo, q.zoomHi);
    [q mouseDown:ev(NSEventTypeLeftMouseDown, sp, 0, 2)]; [q mouseUp:ev(NSEventTypeLeftMouseUp, sp, 0, 2)];
    ECHECK(fabs(q.zoomLo - EQ_F0) < 0.01, "mouse: double-click on the scale zooms back out");
    // zoom
    [q zoomTo:100 :1000];
    ECHECK(fabs([q xOf:100] - pl.origin.x) < 1 && fabs([q xOf:1000] - NSMaxX(pl)) < 1, "zoom: 100 Hz – 1 kHz fills the display");
    [q zoomTo:2 :100]; ECHECK(fabs(q.zoomLo - EQ_F0) < 0.01 && q.zoomHi > 90, "zoom stays inside 5 Hz – 30 kHz");
    [q resetZoom]; ECHECK(fabs(q.zoomLo - EQ_F0) < 0.01 && fabs(q.zoomHi - EQ_F1) < 1, "zoom: back to the whole range");
    // Spectrum Grab: a clear peak becomes a bell
    BOOL ss = q.showSpec; q.showSpec = YES;
    for (int i = 0; i < 256; i++) _spec[i] = -60 - 0.05f * i;
    for (int i = 126; i <= 130; i++) _spec[i] = -30 - 3 * abs(i - 128);
    NSArray *pk = [q peaks];
    ECHECK(pk.count && abs([pk[0] intValue] - 128) <= 1, "Spectrum Grab finds the peak (bin %d)", pk.count ? [pk[0] intValue] : -1);
    int gb = pk.count ? [q grabPeak:[pk[0] intValue]] : -1; [self flush];
    double ghz = SpecF(128.5 / 256);
    ECHECK(gb >= 0 && BandShape([self P], gb) == EQ_BELL && fabs([self P]->eq_hz[gb] / ghz - 1) < 0.05 && [self P]->eq_q[gb] > 2, "grabbed peak: a narrow bell at %.0f Hz (Q %.1f)", gb >= 0 ? [self P]->eq_hz[gb] : 0, gb >= 0 ? [self P]->eq_q[gb] : 0);
    q.showSpec = ss;
    // EQ Match: a 6 dB bump at ~630 Hz in the difference gets a bell there
    for (int i = 0; i < 256; i++) _match[i] = 6 * expf(-powf((i - 100) / 6.0f, 2));
    _mN = 40; NSMenuItem *mi = [NSMenuItem new]; mi.tag = 4;
    [self defaults:@[@"eq"]];
    [self matchApply:mi]; [self flush];
    p = [self P]; int mb = -1; for (int i = 0; i < CHAIN_BANDS; i++) if (p->eq_on[i] > 0.5f) { mb = i; break; }
    double mhz = SpecF(100.5 / 256);
    ECHECK(mb >= 0 && fabs(p->eq_hz[mb] / mhz - 1) < 0.1 && p->eq_db[mb] > 4, "EQ Match: a bell at %.0f Hz, %+.1f dB", mb >= 0 ? p->eq_hz[mb] : 0, mb >= 0 ? p->eq_db[mb] : 0);
    _mN = 0;
    // analyser settings
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults]; NSInteger r0 = [d integerForKey:@"eqRTA"];
    [d setInteger:3 forKey:@"eqRTA"]; [self applyRTA];
    ECHECK(q.showSpec && q.showPre, "analyser: pre and post together");
    {                                                                    // A / B compare of the equalizer
        [self defaults:@[@"eq", @"hpf.", @"lpf."]]; [self set:@"eq2.on" value:1]; [self set:@"eq2.db" value:5]; [self set:@"comp.thr" value:-20]; [self flush];
        float c0 = [self P]->comp_thr;
        self.abB.pressed(); float b1 = [self P]->eq_db[1];                 // B starts as a copy of A
        [self set:@"eq2.db" value:-5]; [self set:@"comp.thr" value:-30]; [self flush];
        self.abA.pressed(); float a1 = [self P]->eq_db[1], ca = [self P]->comp_thr;
        self.abB.pressed(); float b2 = [self P]->eq_db[1];
        self.abCopy.pressed(); self.abA.pressed(); float a2 = [self P]->eq_db[1];
        ECHECK(b1 == 5 && a1 == 5 && b2 == -5 && a2 == -5 && ca == -30 && self.abA.lit && !self.abB.lit,
               "A/B: B starts as A, each keeps its own EQ (A %+g, B %+g), Copy B → A, the compressor is not part of it", a1, b2);
        [self set:@"comp.thr" value:c0]; [self defaults:@[@"eq", @"hpf.", @"lpf."]]; [self flush];
    }
    {                                                                    // output pan words, L / R and M / S
        BOOL g0 = gPanMS; gPanMS = NO; NSString *a1 = Format(U_PAN, -0.3f), *a2 = Format(U_PAN, 0); gPanMS = YES; NSString *a3 = Format(U_PAN, 0.5f); gPanMS = g0;
        ECHECK([a1 isEqual:@"L 30"] && [a2 isEqual:@"C"] && [a3 isEqual:@"S 50"] && fabsf(Parse(U_PAN, @"L 30") + 0.3f) < 1e-4f, "pan: %s, %s, %s and typed L 30", a1.UTF8String, a2.UTF8String, a3.UTF8String);
    }
    {                                                                    // display option: a fixed range does not open up by itself
        [self set:@"eq2.on" value:1]; [self set:@"eq2.db" value:20]; [self flush];
        float r0 = q.range; q.range = 12; float au = [q shownRange:[self P]]; q.fixedRange = YES; float fx = [q shownRange:[self P]]; q.fixedRange = NO; q.range = r0;
        ECHECK(au >= 20 && fx == 12, "display: auto range opens to %g dB for a +20 dB band, fixed stays at %g", au, fx);
        [self defaults:@[@"eq"]]; [self flush];
    }
    {                                                                    // split: L / R copies of a band, one undo step
        [self defaults:@[@"eq", @"hpf.", @"lpf."]]; [self flush];
        int sb = 1; [self set:BandKey(sb, @"on") value:1]; [self set:BandKey(sb, @"db") value:-3]; [self flush];
        p = [self P];
        int made = [q splitBands:[NSIndexSet indexSetWithIndex:(NSUInteger)sb]]; [self flush]; p = [self P];
        int other = -1; for (int b = 0; b < CHAIN_BANDS; b++) if (b != sb && p->eq_on[b] > 0.5f && fabsf(p->eq_hz[b] - p->eq_hz[sb]) < 0.5f && (int)(p->eq_place[b] + 0.5f) == EQ_RIGHT) other = b;
        ECHECK(made == 1 && (int)(p->eq_place[sb] + 0.5f) == EQ_LEFT && other >= 0 && fabsf(p->eq_db[other] - p->eq_db[sb]) < 0.01f, "split: band 2 into L and R copies");
        [self undo:nil]; [self flush]; p = [self P];
        ECHECK((int)(p->eq_place[sb] + 0.5f) == EQ_STEREO && (other < 0 || p->eq_on[other] < 0.5f), "split: one undo puts it back");
        [self set:BandKey(sb, @"place") value:EQ_MID]; [self flush];
        [q splitBands:[NSIndexSet indexSetWithIndex:(NSUInteger)sb]]; [self flush]; p = [self P];
        int side = -1; for (int b = 0; b < CHAIN_BANDS; b++) if (b != sb && p->eq_on[b] > 0.5f && (int)(p->eq_place[b] + 0.5f) == EQ_SIDE) side = b;
        ECHECK((int)(p->eq_place[sb] + 0.5f) == EQ_MID && side >= 0, "split: a Mid band into M and S");
        [self defaults:@[@"eq", @"hpf.", @"lpf."]]; [self flush]; p = [self P];
    }
    {                                                                    // the shape list: every shape and slope has its own curve
        NSMenu *bm = [q bandMenu:4]; int imgs = 0, top = 0;               // the ▾ menu: Shape and Slope submenus with curves, no flat list of shapes
        for (NSMenuItem *it in bm.itemArray) { if (it.image) top++; for (NSMenuItem *x in it.submenu.itemArray) if (x.image) imgs++; }
        int hidden = 0;                                                  // macOS 27 hides item images unless told to show them
        for (NSMenuItem *it in bm.itemArray) for (NSMenuItem *x in it.submenu.itemArray) if (x.image && MenuImageHidden(x)) hidden++;
        ECHECK(imgs >= EQ_TYPES + N_SLOPES - 1 && top == 0 && hidden == 0, "band menu: shapes and slopes in submenus, %d with curves, none flat at the top (%d), all set to show (%d hidden)", imgs, top, hidden);
        const char *dump = getenv("MONA_DUMP_SHAPES");                  // tests: the curves as one picture, to look at
        if (dump) {
            NSImage *all = [NSImage imageWithSize:NSMakeSize(10 * 50, 2 * 24) flipped:NO drawingHandler:^BOOL(NSRect r) {
                [RGB(0x2a2b2d, 1) setFill]; NSRectFill(r);
                for (int k = 0; k < EQ_TYPES; k++) [ResponseImage(kShapeOrder[k], 12) drawAtPoint:NSMakePoint(k * 50 + 2, 26) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1];
                for (int k = 0; k < N_SLOPES; k++) [ResponseImage(EQ_LOWCUT, kSlopes[k]) drawAtPoint:NSMakePoint(k * 50 + 2, 2) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1];
                return YES;
            }];
            NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:1000 pixelsHigh:96 bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
            rep.size = all.size; [NSGraphicsContext saveGraphicsState]; NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
            [all drawAtPoint:NSZeroPoint fromRect:NSZeroRect operation:NSCompositingOperationCopy fraction:1]; [NSGraphicsContext restoreGraphicsState];
            [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[NSString stringWithUTF8String:dump] atomically:YES];
        }
    }
    {                                                                    // the analyser reaches 5 Hz and has no steps in the lows
        float sp[256]; [self fftSynth:sp];
        int lo = 0; while (lo < 255 && SpecF((lo + 0.5) / 256) < 18) lo++;
        float jump = 0; for (int i = 1; i < 60; i++) jump = fmaxf(jump, fabsf(sp[i] - sp[i - 1]));
        int flat = 0; for (int i = 1; i < 60; i++) if (fabsf(sp[i] - sp[i - 1]) < 0.01f) flat++;
        ECHECK(sp[0] > -110 && sp[lo / 2] > -110, "analyser: spectrum below 20 Hz (%.0f dB at 5 Hz)", sp[0]);
        ECHECK(flat < 6 && jump < 6, "analyser: smooth lows (%d flat steps, biggest jump %.1f dB)", flat, jump);
        static float zero[MM_RING]; float keep = sp[128];
        self.freezeMax = YES; for (int k = 0; k < 10; k++) [self fft:zero w:8192 rate:48000 into:sp hold:NO]; [self decay:sp];
        float frozen = sp[128];
        self.freezeMax = NO; for (int k = 0; k < 10; k++) [self fft:zero w:8192 rate:48000 into:sp hold:NO];
        ECHECK(fabsf(frozen - keep) < 0.01f && sp[128] < keep - 5, "Freeze: the spectrum holds its maximum (%.1f → %.1f), falls again after (%.1f)", keep, frozen, sp[128]);
    }
    [d setInteger:r0 forKey:@"eqRTA"]; [self applyRTA];
    [self defaults:@[@"eq", @"hpf.", @"lpf."]]; [self flush];
    [self selectBand:-1];
    #undef ECHECK
    return fails;
}
// ⌘Z / ⇧⌘Z by the key's place, not its letter: with the Russian layout the same key types "я", and the letter test missed it.
- (BOOL)historyKey:(NSEvent *)e {
    if (!(e.modifierFlags & NSEventModifierFlagCommand) || e.keyCode != kKeyZ) return NO;
    if ([self.window.firstResponder isKindOfClass:[NSTextView class]]) return NO;   // typing a value: the field's own undo
    if (e.modifierFlags & NSEventModifierFlagShift) [self redo:nil]; else [self undo:nil];
    return YES;
}
- (void)undo:(id)s { (void)s; if (!self.undoStack.count) { NSBeep(); return; } NSData *d = self.undoStack.lastObject; [self.undoStack removeLastObject]; [self restore:d pushTo:self.redoStack]; }
- (void)redo:(id)s { (void)s; if (!self.redoStack.count) { NSBeep(); return; } NSData *d = self.redoStack.lastObject; [self.redoStack removeLastObject]; [self restore:d pushTo:self.undoStack]; }
- (void)updateHistoryButtons {
    self.undoBtn.enabled = self.undoStack.count > 0; self.redoBtn.enabled = self.redoStack.count > 0;
    self.undoBtn.toolTip = [NSString stringWithFormat:@"Отменить (⌘Z) · шагов: %lu", (unsigned long)self.undoStack.count];
    self.redoBtn.toolTip = [NSString stringWithFormat:@"Повторить (⇧⌘Z) · шагов: %lu", (unsigned long)self.redoStack.count];
}
static BOOL gSelfTesting;
static BOOL gTestMouse;                             // selftest: a mouse button held (one gesture = one undo step)
// One drag of a knob or an EQ point is one step; so is a burst of wheel turns on the same control.
- (void)noteEdit:(NSString *)key {
    if ([key isEqual:@"eq.solo"] || _grouping) return;
    double now = CACurrentMediaTime();
    BOOL mouse = gSelfTesting ? gTestMouse : NSEvent.pressedMouseButtons != 0;   // the selftest must not depend on the real mouse
    BOOL same = (mouse && _gesture) || (!mouse && [key isEqual:_lastKey] && now - _lastSetT < 0.6);
    if (!same) [self record];
    _gesture = mouse; _lastKey = key; _lastSetT = now;
}

- (void)setDirect:(NSString *)key value:(float)v { BOOL g = _direct; _direct = YES; [self set:key value:v]; _direct = g; }
- (void)set:(NSString *)key value:(float)v {
    if (IsUIKey(key)) { [self setUI:key value:v]; return; }
    [self noteEdit:key];
    chain_params *p = [self P];
    if (!_grouping && !_direct && self.eq.picked.count > 1 && self.eq.sel >= 0 && [key hasPrefix:BandKey(self.eq.sel, @"")]) {   // a card control moves every selected band
        NSString *field = [key substringFromIndex:BandKey(self.eq.sel, @"").length];
        float old = chain_get(p, key.UTF8String);
        NSIndexSet *s = self.eq.picked;
        for (NSUInteger i = s.firstIndex; i != NSNotFound; i = [s indexGreaterThanIndex:i]) {
            if ((int)i == self.eq.sel) continue;
            NSString *k2 = BandKey((int)i, field); const chain_key *ki = KeyInfo(k2); if (!ki) continue;
            float o2 = chain_get(p, k2.UTF8String), v2 = v;
            if ([field isEqual:@"hz"] || [field isEqual:@"q"]) v2 = old > 0 ? o2 * v / old : v;            // in proportion
            else if ([field isEqual:@"db"] || [field isEqual:@"range"] || [field isEqual:@"thr"]) v2 = o2 + (v - old);   // by the same step
            if ([field isEqual:@"type"] && (int)i >= CHAIN_BANDS) continue;
            chain_set(p, k2.UTF8String, v2);
        }
    }
    chain_set(p, key.UTF8String, v);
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
// EQ ("eq") and the tube compressor ("tube.model") have no single on key: off remembers which bands / which model were on,
// on brings exactly that back (first time: bands 1, 4, 5 and MU WARM, as before). The chain chip and the panel's switch share it.
- (void)section:(NSString *)k on:(BOOL)on {
    chain_params *p = [self P]; if (!p) return;
    if (!self.sectionMem) self.sectionMem = [NSMutableDictionary dictionary];
    NSString *mk = [NSString stringWithFormat:@"%@|%@", self.target ?: @"", k];
    if ([k isEqual:@"eq"]) {
        if (on) {
            NSIndexSet *was = self.sectionMem[mk]; if (!was.count) { NSMutableIndexSet *d = [NSMutableIndexSet indexSet]; [d addIndex:0]; [d addIndex:3]; [d addIndex:4]; was = d; }
            for (NSUInteger b = was.firstIndex; b != NSNotFound; b = [was indexGreaterThanIndex:b]) [self set:[NSString stringWithFormat:@"eq%d.on", (int)b + 1] value:1];
        } else {
            NSMutableIndexSet *was = [NSMutableIndexSet indexSet];
            for (int b = 0; b < CHAIN_BANDS; b++) if (p->eq_on[b] > 0.5f) { [was addIndex:(NSUInteger)b]; [self set:[NSString stringWithFormat:@"eq%d.on", b + 1] value:0]; }
            if (was.count) self.sectionMem[mk] = was;
        }
    } else if ([k isEqual:@"tube.model"]) {
        if (on) [self set:k value:self.sectionMem[mk] ? [self.sectionMem[mk] floatValue] : TUBE_MU_WARM];
        else { if (p->tube_model >= 1) self.sectionMem[mk] = @(p->tube_model); [self set:k value:0]; }
    }
    [self.chain setNeedsDisplay:YES];
}
- (MKPanel *)panel:(NSString *)title sub:(NSString *)sub power:(NSString *)key {
    MKPanel *p = [MKPanel new]; p.title = title; p.subtitle = sub;
    if (key) { p.power = [self led:key title:nil in:p]; p.power.stateText = YES; [p.power setFrameOrigin:NSMakePoint(18, 10)]; }
    if ([key isEqual:@"eq"] || [key isEqual:@"tube.model"]) { __weak MonaSettings *w = self; p.power.changed = ^(NSString *k, BOOL on) { [w section:k on:on]; }; }
    [self.root addSubview:p];
    return p;
}
- (id)screen:(MKScreen *)s in:(NSView *)v {
    __weak MonaSettings *w = self;
    s.params = ^chain_params *{ return [w P]; };
    s.changed = ^(NSString *key, float val) { [w setDirect:key value:val]; };   // a display sets each band itself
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
    // The content reaches under the title bar (full-size content view), so a double click there came to our views
    // and the system never zoomed. A double click in the top strip, off any control, does what System Settings →
    // Desktop & Dock → "Double-click a window's title bar to" says: zoom (default) / fill, minimize, or nothing.
    self.titleMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDown handler:^NSEvent *(NSEvent *e) {
        MonaSettings *s = w; NSWindow *win = s.window;
        if (!s || e.window != win || e.clickCount != 2) return e;
        NSView *cv = win.contentView;
        NSPoint p = [cv convertPoint:e.locationInWindow fromView:nil];
        CGFloat bar = NSHeight(cv.bounds) - NSMaxY(win.contentLayoutRect); if (bar < 1) bar = 28;   // the title bar's height
        if ((cv.isFlipped ? p.y : NSHeight(cv.bounds) - p.y) > bar) return e;   // the root is flipped: y counts from the top
        NSView *hit = [cv hitTest:p];
        for (NSView *v = hit; v; v = v.superview) if ([v isKindOfClass:NSControl.class]) return e;   // a button up there keeps its click
        NSString *act = [[NSUserDefaults standardUserDefaults] persistentDomainForName:NSGlobalDomain][@"AppleActionOnDoubleClick"];
        if ([act isEqual:@"Minimize"]) [win performMiniaturize:nil];
        else if ([act isEqual:@"None"] || [act isEqual:@"Do Nothing"]) return e;
        else [win zoom:nil];
        return nil;
    }];
    self.keyMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *e) {
        MonaSettings *me = ws;
        return me && e.window == me.window && ([me historyKey:e] || [me.chain key:e]) ? nil : e;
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
    self.inMeter.scale = self.outMeter.scale = YES;
    self.inLabel = [NSTextField labelWithString:@""]; self.outLabel = [NSTextField labelWithString:@""];
    for (NSTextField *t in @[self.inLabel, self.outLabel]) { t.font = FM(9.5, NSFontWeightSemibold); t.textColor = kDim; [self.root addSubview:t]; }
    self.outKnob = [self knob:@"out.db" title:@"Output" unit:U_DB dia:28 in:self.root]; self.outKnob.alwaysValue = YES;
    // output pan, as in Pro-Q 3: left / right balance, or mid / side (right-click switches)
    self.panKnob = [self knob:@"out.pan" title:@"Pan" unit:U_PAN dia:28 in:self.root]; self.panKnob.alwaysValue = YES;
    {
        NSMenu *pm = [NSMenu new];
        NSMenuItem *a = [pm addItemWithTitle:SS(@"Лево / право", @"Left / right") action:@selector(panMode:) keyEquivalent:@""]; a.target = self; a.tag = 0;
        NSMenuItem *b = [pm addItemWithTitle:SS(@"Середина / бока (ширина)", @"Mid / side (width)") action:@selector(panMode:) keyEquivalent:@""]; b.target = self; b.tag = 1;
        self.panKnob.menu = pm;
    }

    // chain strip
    self.chain = [MKChain new];
    self.chain.entry = ^chain_entry *{ return [w E]; };
    self.chain.toggle = ^(NSString *k, float v) { [w set:k value:v]; };
    self.chain.section = ^(NSString *k, BOOL on) { [w section:k on:on]; };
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
    [self.root addSubview:self.plugs]; self.plugs.hidden = YES;        // its chips now live in the chain; it keeps the plugin menu
    self.chain.plugs = self.plugs;
    self.chain.willChange = self.plugs.willChange; self.chain.changed = self.plugs.changed;
    self.chain.open = self.plugs.open; self.chain.removed = self.plugs.removed;
    self.chain.flushPlug = ^(uint32_t pid) { MKPlugEditor *ed = w.editors[@(pid)]; [ed saveState]; };

    // EQ
    self.eqPanel = [self panel:@"Equalizer" sub:nil power:@"eq"];
    self.eq = [self screen:[MKEQ new] in:self.eqPanel];
    self.eq.dyn = _eqDyn; self.eq.hold = _hold; self.eq.pre = _pre; self.eq.ext = _ext;
    self.eq.selChanged = ^(int i) { [w selectBand:i]; };
    self.eq.moved = ^{ [w placePop]; };
    self.eq.group = ^(void (^b)(void)) { [w grouped:b]; };
    self.eq.solo = ^(int band, BOOL on) { [w soloBand:band on:on]; };
    self.eq.anaMenu = ^(NSMenu *m) { [w analyserItems:m]; };
    {
        NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
        float rg = [d floatForKey:@"eqRange"];
        self.eq.range = rg >= 18 ? 30 : rg > 0 ? rg : 12;                // the old ±18 is ±30 now
        self.eq.rangeChanged = ^(float r) { [[NSUserDefaults standardUserDefaults] setFloat:r forKey:@"eqRange"]; };
        self.eq.piano = [d boolForKey:@"eqPiano"];
        self.eq.pianoChanged = ^(BOOL on) { [[NSUserDefaults standardUserDefaults] setBool:on forKey:@"eqPiano"]; };
    }
    self.eq.toolTip = SS(@"Двойной клик или ⌘-клик — новая полоса (⌥ — динамическая) · тяни жёлтую кривую — новая полоса · тяни точки (⇧ точнее, ⌥ по одной оси, ⌘ вверх-вниз = Q) · рамкой, ⌘- и ⇧-кликом — несколько полос · колесо Q, ⌘ усиление, ⌥ диапазон, ⌘⌥ обмен · ⌥-клик обход, ⌘⌥-клик форма, ⌥⇧-клик крутизна · двойной клик по точке — ввод чисел · тяни шкалу частот — масштаб · правый клик — меню",
                         @"Double-click or ⌘-click = new band (⌥ = dynamic) · drag the yellow curve = new band · drag dots (⇧ fine, ⌥ one axis, ⌘ vertical = Q) · rectangle, ⌘- and ⇧-click = several bands · wheel Q, ⌘ gain, ⌥ range, ⌘⌥ trade · ⌥-click bypass, ⌘⌥-click shape, ⌥⇧-click slope · double-click a dot = type values · drag the frequency scale = zoom · right-click = menu");
    self.bandPop = [MKBandPop new]; self.bandPop.hidden = YES; [self.eqPanel addSubview:self.bandPop];
    self.bandHint = [NSTextField labelWithString:SS(@"Выбери точку на кривой · двойной клик по пустому месту — новая полоса", @"Pick a dot on the curve · double-click the background for a new band")];
    self.bandHint.font = F(10, NSFontWeightRegular); self.bandHint.textColor = kFaint; self.bandHint.alignment = NSTextAlignmentCenter;
    self.bandHint.lineBreakMode = NSLineBreakByTruncatingTail; [self.eqPanel addSubview:self.bandHint];
    self.segs = [NSMutableArray array]; self.rtaSegs = [NSMutableArray array]; self.picks = [NSMutableArray array];
    // analyser: one button with its settings (as Pro-Q's bottom bar), and Freeze while held
    self.anaBtn = [[MKPush alloc] initWithLabel:@"ANALYSER ▾"];
    self.anaBtn.pressed = ^{ NSMenu *m = [NSMenu new]; [w analyserItems:m]; [m popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, w.anaBtn.bounds.size.height + 2) inView:w.anaBtn]; };
    [self.eqPanel addSubview:self.anaBtn];
    self.freezeBtn = [[MKPush alloc] initWithLabel:@"FREEZE"];
    self.freezeBtn.toolTip = SS(@"Клик — спектр перестаёт падать и копит максимум (ещё клик — выключить). Удержание — замереть, пока держишь", @"Click: the spectrum stops falling and builds a maximum (click again to stop). Hold: freeze while held");
    // as in Pro-Q 3: a click toggles Freeze (the spectrum stops falling and builds a maximum), holding it freezes until released
    __block double fdown = 0;
    self.freezeBtn.began = ^{ fdown = CACurrentMediaTime(); w.eq.freeze = YES; };
    self.freezeBtn.ended = ^{ w.eq.freeze = NO; if (CACurrentMediaTime() - fdown < 0.35) { w.freezeMax = !w.freezeMax; w.freezeBtn.lit = w.freezeMax; } };
    [self.eqPanel addSubview:self.freezeBtn];
    self.abA = [[MKPush alloc] initWithLabel:@"A"]; self.abB = [[MKPush alloc] initWithLabel:@"B"]; self.abCopy = [[MKPush alloc] initWithLabel:@"COPY"];
    for (MKPush *b in @[self.abA, self.abB]) [b setFrameSize:NSMakeSize(24, b.frame.size.height)];
    self.abA.pressed = ^{ [w abSwitch:0]; }; self.abB.pressed = ^{ [w abSwitch:1]; }; self.abCopy.pressed = ^{ [w abCopyOver]; };
    self.abA.toolTip = self.abB.toolTip = SS(@"Сравнение A / B: две версии эквалайзера на этой странице, переключай и слушай", @"A / B: two versions of the equalizer on this page, switch and listen");
    self.abCopy.toolTip = SS(@"Скопировать эту версию эквалайзера в другую (A → B или B → A)", @"Copy this version of the equalizer to the other one (A → B or B → A)");
    for (MKPush *b in @[self.abA, self.abB, self.abCopy]) [self.eqPanel addSubview:b];
    // the band card under the display
    self.bandPower = [self led:@"eq2.on" title:@"Band 2" in:self.bandPop]; self.bandPower.stateText = YES;
    NSMutableArray *sn = [NSMutableArray array], *sv = [NSMutableArray array];
    for (int k = 0; k < EQ_TYPES; k++) { [sn addObject:ShapeName(kShapeOrder[k])]; [sv addObject:@(kShapeOrder[k])]; }
    self.bandType = [MKPick new]; self.bandType.titles = sn; self.bandType.values = sv; self.bandType.shapes = YES; self.bandType.key = @"eq2.type";
    [self.bandType setFrameSize:NSMakeSize(104, 22)];
    NSMutableArray *ln = [NSMutableArray array], *lv = [NSMutableArray array];
    for (int k = 0; k < N_SLOPES; k++) { [ln addObject:kSlopes[k] >= EQ_BRICKWALL ? SS(@"Стена", @"Wall") : [NSString stringWithFormat:@"%g dB", kSlopes[k]]]; [lv addObject:@(kSlopes[k])]; }
    self.slopeSeg = [MKPick new]; self.slopeSeg.titles = ln; self.slopeSeg.values = lv; self.slopeSeg.key = @"eq2.slope";
    [self.slopeSeg setFrameSize:NSMakeSize(58, 22)];
    self.slopeSeg.offer = ^BOOL(float v) {                                // brickwall only for cuts
        int i = w.eq.sel; chain_params *p = [w P];
        if (v < EQ_BRICKWALL || !p || i < 0) return YES;
        int t = BandShape(p, i); return t == EQ_LOWCUT || t == EQ_HIGHCUT;
    };
    self.bandPlace = [MKPick new]; self.bandPlace.titles = @[@"L+R", @"L", @"R", @"M", @"S"];
    self.bandPlace.values = @[@(EQ_STEREO), @(EQ_LEFT), @(EQ_RIGHT), @(EQ_MID), @(EQ_SIDE)]; self.bandPlace.key = @"eq2.place";
    [self.bandPlace setFrameSize:NSMakeSize(50, 22)];
    for (MKPick *pk in @[self.bandType, self.slopeSeg, self.bandPlace]) {
        pk.changed = ^(NSString *k, float v) { [w set:k value:v]; [w selectBand:w.eq.sel]; };
        [self.bandPop addSubview:pk]; [self.picks addObject:pk];
    }
    self.bandType.toolTip = SS(@"Форма полосы", @"Band shape");
    self.slopeSeg.toolTip = SS(@"Крутизна, дБ на октаву (у всех форм; «стена» — только у срезов)", @"Slope, dB per octave (every shape; brickwall for cuts)");
    self.bandPlace.toolTip = SS(@"На какие каналы действует полоса: оба, левый, правый, середина (M), бока (S)", @"Which channels the band works on: both, left, right, mid, side");
    self.solo = [MKHold new]; self.solo.title = @"SOLO"; [self.solo setFrameSize:NSMakeSize(42, 22)];
    self.solo.toolTip = SS(@"Пока держишь — слышно только эту полосу (у среза — то, что он убирает)", @"Hold to hear only this band (for a cut: what it removes)");
    self.solo.began = ^{ [w soloOn:YES]; }; self.solo.ended = ^{ [w soloOn:NO]; };
    [self.bandPop addSubview:self.solo];
    self.bandPrev = [[MKPush alloc] initWithLabel:@"‹"]; self.bandNext = [[MKPush alloc] initWithLabel:@"›"]; self.bandDel = [[MKPush alloc] initWithLabel:@"×"];
    for (MKPush *b in @[self.bandPrev, self.bandNext, self.bandDel]) { [b setFrameSize:NSMakeSize(24, 20)]; [self.bandPop addSubview:b]; }
    self.bandSplit = [[MKPush alloc] initWithLabel:@"SPLIT"]; [self.bandSplit setFrameSize:NSMakeSize(50, 20)]; [self.bandPop addSubview:self.bandSplit];
    self.bandSplit.toolTip = SS(@"Разделить: две одинаковые копии полосы — для левого и правого канала (или середины и боков)", @"Split: two identical copies of the band, for left and right (or mid and side)");
    self.bandSplit.pressed = ^{ NSMutableIndexSet *ps = [w.eq.picked mutableCopy]; if (w.eq.sel >= 0) [ps addIndex:(NSUInteger)w.eq.sel]; if ([w.eq splitBands:ps]) [w selectBand:w.eq.sel]; };
    self.bandPrev.pressed = ^{ int n = [w.eq neighbour:w.eq.sel dir:-1]; if (n >= 0) { w.eq.sel = n; [w selectBand:n]; } };
    self.bandNext.pressed = ^{ int n = [w.eq neighbour:w.eq.sel dir:1]; if (n >= 0) { w.eq.sel = n; [w selectBand:n]; } };
    self.bandDel.pressed = ^{ [w.eq deleteBands:w.eq.picked]; };
    self.bandPrev.toolTip = SS(@"Предыдущая полоса", @"Previous band"); self.bandNext.toolTip = SS(@"Следующая полоса", @"Next band");
    self.bandDel.toolTip = SS(@"Удалить выбранные полосы", @"Delete the selected bands");
    self.bandAuto = [self led:@"eq2.auto" title:@"Auto" in:self.bandPop];
    self.bandAuto.toolTip = SS(@"Авто-порог: порог сам подстраивается под сигнал полосы. Выключи — появится ручка порога. Атака и восстановление всегда подстраиваются сами, как в Pro-Q 3", @"Auto threshold: the threshold follows the band's own signal. Turn off to set it by hand. Attack and release always follow the program, as in Pro-Q 3");
    self.bandDynOff = [self led:@"eq2.dynoff" title:@"Dyn off" in:self.bandPop];
    self.bandDynOff.toolTip = SS(@"Обойти динамику: полоса работает как обычная, настройки динамики сохраняются", @"Bypass dynamics: the band works as a static one, its dynamic settings are kept");
    self.bandGq = [self led:@"eq2.gq" title:@"Gain-Q" in:self.bandPop];
    self.bandGq.toolTip = SS(@"Связь усиления и Q, как на аналоговых пультах: чем больше усиление, тем уже колокол", @"Gain-Q interaction, as on analog consoles: more gain makes the bell narrower");
    self.bandStatic = [[MKPush alloc] initWithLabel:@"STATIC"]; [self.bandPop addSubview:self.bandStatic];
    self.bandStatic.toolTip = SS(@"Сделать полосу обычной: диапазон динамики в 0", @"Make the band static: dynamic range back to 0");
    self.bandStatic.pressed = ^{                                         // every selected band, one undo step
        NSMutableIndexSet *ts = [w.eq.picked mutableCopy]; if (w.eq.sel >= 0) [ts addIndex:(NSUInteger)w.eq.sel];
        [w grouped:^{ for (NSUInteger b = ts.firstIndex; b != NSNotFound; b = [ts indexGreaterThanIndex:b]) if (b < CHAIN_BANDS) [w setDirect:BandKey((int)b, @"range") value:0]; }];
        [w selectBand:w.eq.sel];
    };
    self.bandKnobs = @[[self knob:@"eq2.hz" title:@"Freq" unit:U_HZ dia:32 in:self.bandPop],
                       [self knob:@"eq2.db" title:@"Gain" unit:U_DB dia:32 in:self.bandPop],
                       [self knob:@"eq2.q" title:@"Q" unit:U_Q dia:32 in:self.bandPop],
                       [self knob:@"eq2.range" title:@"Range" unit:U_DB dia:32 in:self.bandPop],
                       [self knob:@"eq2.thr" title:@"Threshold" unit:U_DB dia:32 in:self.bandPop]];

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
    self.tubePanel = [self panel:@"Tube compressor" sub:nil power:@"tube.model"];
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
    [self.fxPower setFrameOrigin:NSMakePoint(18, 10)]; self.fxPanel.power = self.fxPower;   // in the header like every panel's ON; it switches the open tab's effect
    // the chain makes its own tooltips, one per chip
    self.plugs.toolTip = SS(@"Лампа — вкл./выкл. · имя — окно плагина · × — убрать", @"Lamp = on/off · name = plugin window · × = remove");

    // spectrum analyser
    _fft = vDSP_create_fftsetup(13, kFFTRadix2);                         // up to 8192 points
    for (int i = 0; i < 256; i++) _spec[i] = _hold[i] = _pre[i] = _ext[i] = -120;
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
    [self selectBand:-1];
    [self applyRTA];
}
// Analyser settings live in the window's defaults: eqRTA 0 post / 1 pre / 2 off / 3 pre + post, eqAnaRange 60/90/120,
// eqRes 1024…8192, eqSpeed 0 fast / 1 slow, eqTilt dB/oct, eqHold, eqGrab (1 = off), eqExt (bundle, "voice" or ""), eqCollide.
// Display: eqAutoRange (1 = off), eqBox (parameter display, 1 = off), eqHoverHz (frequency under the mouse, 1 = off).
- (void)applyRTA {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    NSInteger src = [d integerForKey:@"eqRTA"];
    self.eq.showHold = [d integerForKey:@"eqHold"] == 1;
    self.eq.showSpec = src == 0 || src == 3;
    self.eq.showPre = src == 1 || src == 3;
    float ar = [d floatForKey:@"eqAnaRange"]; self.eq.anaRange = ar >= 60 ? ar : 90;
    self.eq.grabOn = [d integerForKey:@"eqGrab"] != 1;
    NSString *ext = [d stringForKey:@"eqExt"];
    BOOL extOK = ext.length && ![ext isEqual:self.target];
    self.eq.showExt = extOK; self.eq.collide = [d integerForKey:@"eqCollide"] != 1;
    self.eq.fixedRange = [d integerForKey:@"eqAutoRange"] == 1; self.eq.noBox = [d integerForKey:@"eqBox"] == 1; self.eq.noHoverHz = [d integerForKey:@"eqHoverHz"] == 1;
    self.eq.extName = extOK ? ([ext isEqual:@"voice"] ? SS(@"Голос", @"Voice") : [self appName:ext]) : nil;
    self.eq.stereo = self.target && ![self.target isEqual:@"voice"];
    mona_meters *mu = mm_open_ui();                                        // which apps the bridge copies for the analyser
    if (mu) {
        BOOL app = self.target && ![self.target isEqual:@"voice"] && ![self.target isEqual:@"setup"];
        snprintf(mu->tap[0].bundle, sizeof mu->tap[0].bundle, "%s", app ? self.target.UTF8String : "");
        snprintf(mu->tap[1].bundle, sizeof mu->tap[1].bundle, "%s", extOK && ![ext isEqual:@"voice"] ? ext.UTF8String : "");
    }
    for (int i = 0; i < 256; i++) _hold[i] = _ext[i] = -120;
    [self.eq setNeedsDisplay:YES];
}
- (NSString *)appName:(NSString *)bundle {
    for (NSDictionary *r in self.side.rows) if ([r[@"key"] isEqual:bundle] && [r[@"name"] length]) return r[@"name"];
    return bundle.pathExtension.length ? bundle.pathExtension : bundle;
}
- (void)anaSet:(NSMenuItem *)it {
    NSArray *kv = it.representedObject; NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    if ([kv[1] isKindOfClass:NSString.class]) [d setObject:kv[1] forKey:kv[0]]; else [d setFloat:[kv[1] floatValue] forKey:kv[0]];
    [self applyRTA];
}
- (void)anaToggle:(NSMenuItem *)it { NSUserDefaults *d = [NSUserDefaults standardUserDefaults]; NSString *k = it.representedObject; [d setInteger:[d integerForKey:k] == 1 ? 0 : 1 forKey:k]; [self applyRTA]; }
- (void)eqFlag:(NSMenuItem *)it { NSString *k = it.representedObject; [self set:k value:chain_get([self P], k.UTF8String) > 0.5f ? 0 : 1]; [self.eq setNeedsDisplay:YES]; }
- (void)eqScale:(NSMenuItem *)it { [self set:@"eq.scale" value:(float)it.tag]; [self.eq setNeedsDisplay:YES]; }
// The analyser's settings, as a menu (the ANALYSER button and a right-click on the display's background).
- (void)analyserItems:(NSMenu *)m {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    if (m.numberOfItems) [m addItem:NSMenuItem.separatorItem];
    NSMenuItem *(^sub)(NSString *, NSString *, NSArray *, NSArray *, float) = ^NSMenuItem *(NSString *title, NSString *key, NSArray *names, NSArray *vals, float cur) {
        NSMenuItem *top = [m addItemWithTitle:title action:nil keyEquivalent:@""]; NSMenu *sm = [NSMenu new];
        for (NSUInteger i = 0; i < names.count; i++) {
            NSMenuItem *it = [sm addItemWithTitle:names[i] action:@selector(anaSet:) keyEquivalent:@""];
            it.target = self; it.representedObject = @[key, vals[i]]; it.state = fabsf([vals[i] floatValue] - cur) < 0.01f;
        }
        top.submenu = sm; return top;
    };
    sub(SS(@"Спектр", @"Spectrum"), @"eqRTA", @[SS(@"После обработки", @"Post"), SS(@"До обработки", @"Pre"), SS(@"До и после", @"Pre + post"), SS(@"Выключен", @"Off")], @[@0, @1, @3, @2], [d integerForKey:@"eqRTA"]);
    sub(SS(@"Диапазон", @"Range"), @"eqAnaRange", @[@"60 dB", @"90 dB", @"120 dB"], @[@60, @90, @120], self.eq.anaRange);
    float res = [d floatForKey:@"eqRes"]; res = res >= 1024 ? res : 4096;
    sub(SS(@"Разрешение", @"Resolution"), @"eqRes", @[SS(@"Низкое · 1024", @"Low · 1024"), SS(@"Среднее · 2048", @"Medium · 2048"), SS(@"Высокое · 4096", @"High · 4096"), SS(@"Максимум · 8192", @"Maximum · 8192")], @[@1024, @2048, @4096, @8192], res);
    sub(SS(@"Скорость", @"Speed"), @"eqSpeed", @[SS(@"Быстро", @"Fast"), SS(@"Средне", @"Medium"), SS(@"Медленно", @"Slow")], @[@0, @2, @1], [d integerForKey:@"eqSpeed"]);
    float tilt = [d objectForKey:@"eqTilt"] ? [d floatForKey:@"eqTilt"] : 4.5f;
    sub(SS(@"Наклон", @"Tilt"), @"eqTilt", @[@"0 dB/oct", @"1.5 dB/oct", @"3 dB/oct", @"4.5 dB/oct", @"6 dB/oct"], @[@0, @1.5, @3, @4.5, @6], tilt);
    NSMenuItem *h = [m addItemWithTitle:SS(@"Держать пики", @"Peak hold") action:@selector(anaToggle:) keyEquivalent:@""]; h.target = self; h.representedObject = @"eqHold"; h.state = [d integerForKey:@"eqHold"] == 1;
    NSMenuItem *g = [m addItemWithTitle:SS(@"Захват спектра (мышь на спектре)", @"Spectrum Grab") action:@selector(anaToggle:) keyEquivalent:@""]; g.target = self; g.representedObject = @"eqGrab"; g.state = [d integerForKey:@"eqGrab"] != 1;
    // the external spectrum: the voice or any app, to compare with
    NSMenuItem *ex = [m addItemWithTitle:SS(@"Внешний спектр", @"External spectrum") action:nil keyEquivalent:@""]; NSMenu *em = [NSMenu new];
    NSString *cur = [d stringForKey:@"eqExt"] ?: @"";
    NSMutableArray *keys = [NSMutableArray arrayWithObject:@""], *names = [NSMutableArray arrayWithObject:SS(@"Нет", @"None")];
    if (![self.target isEqual:@"voice"]) { [keys addObject:@"voice"]; [names addObject:SS(@"Голос", @"Voice")]; }
    for (NSDictionary *r in self.side.rows) { NSString *k = r[@"key"]; if (![k isEqual:@"voice"] && ![k isEqual:self.target] && ![k isEqual:@"setup"] && k.length) { [keys addObject:k]; [names addObject:[self appName:k]]; } }
    for (NSUInteger i = 0; i < keys.count; i++) { NSMenuItem *it = [em addItemWithTitle:names[i] action:@selector(anaSet:) keyEquivalent:@""]; it.target = self; it.representedObject = @[@"eqExt", keys[i]]; it.state = [keys[i] isEqual:cur]; }
    ex.submenu = em;
    NSMenuItem *co = [m addItemWithTitle:SS(@"Показывать пересечения", @"Show collisions") action:@selector(anaToggle:) keyEquivalent:@""]; co.target = self; co.representedObject = @"eqCollide"; co.state = [d integerForKey:@"eqCollide"] != 1;
    NSMenuItem *dv = [m addItemWithTitle:SS(@"Дисплей", @"Display") action:nil keyEquivalent:@""]; NSMenu *dm = [NSMenu new];
    NSMenuItem *d1 = [dm addItemWithTitle:SS(@"Шкала сама расширяется", @"Auto-adjust range") action:@selector(anaToggle:) keyEquivalent:@""]; d1.target = self; d1.representedObject = @"eqAutoRange"; d1.state = [d integerForKey:@"eqAutoRange"] != 1;
    NSMenuItem *d2 = [dm addItemWithTitle:SS(@"Значения у точки полосы", @"Show parameter display") action:@selector(anaToggle:) keyEquivalent:@""]; d2.target = self; d2.representedObject = @"eqBox"; d2.state = [d integerForKey:@"eqBox"] != 1;
    NSMenuItem *d3 = [dm addItemWithTitle:SS(@"Частота под мышью", @"Show frequency under the mouse") action:@selector(anaToggle:) keyEquivalent:@""]; d3.target = self; d3.representedObject = @"eqHoverHz"; d3.state = [d integerForKey:@"eqHoverHz"] != 1;
    dv.submenu = dm;
    [m addItem:NSMenuItem.separatorItem];
    // EQ Match: listen to this page and a reference for a while, then add bands that make one sound like the other
    NSMenuItem *mt = [m addItemWithTitle:SS(@"Подгонка под образец (EQ Match)", @"EQ Match") action:nil keyEquivalent:@""]; NSMenu *mm2 = [NSMenu new];
    NSMenuItem *st = [mm2 addItemWithTitle:self.matching ? SS(@"Остановить", @"Stop listening") : SS(@"Слушать (образец — внешний спектр)", @"Listen (reference = external spectrum)") action:@selector(matchToggle) keyEquivalent:@""]; st.target = self;
    st.enabled = self.matching || self.eq.showExt || [d arrayForKey:@"eqRefSpec"].count == 256;
    NSMenuItem *sv = [mm2 addItemWithTitle:SS(@"Запомнить этот звук как образец", @"Save input as reference") action:@selector(matchSaveRef) keyEquivalent:@""]; sv.target = self; sv.enabled = _mN > 30;
    for (NSNumber *n in @[@4, @8, @12]) {
        NSMenuItem *ap = [mm2 addItemWithTitle:[NSString stringWithFormat:SS(@"Подогнать: %@ полос", @"Match with %@ bands"), n] action:@selector(matchApply:) keyEquivalent:@""];
        ap.target = self; ap.tag = n.integerValue; ap.enabled = _mN > 30;
    }
    mt.submenu = mm2;
    [m addItem:NSMenuItem.separatorItem];
    chain_params *p = [self P];
    NSMenuItem *na = [m addItemWithTitle:SS(@"Natural Phase (как аналог, без задержки)", @"Natural Phase (analog-matched, no latency)") action:@selector(eqFlag:) keyEquivalent:@""]; na.target = self; na.representedObject = @"eq.natural"; na.state = p && p->eq_natural > 0.5f;
    NSMenuItem *ag = [m addItemWithTitle:SS(@"Авто-громкость", @"Auto gain") action:@selector(eqFlag:) keyEquivalent:@""]; ag.target = self; ag.representedObject = @"eq.autogain"; ag.state = p && p->eq_autogain > 0.5f;
    NSMenuItem *gs = [m addItemWithTitle:SS(@"Масштаб усиления", @"Gain scale") action:nil keyEquivalent:@""]; NSMenu *gm = [NSMenu new];
    for (NSNumber *v in @[@0, @25, @50, @75, @100, @125, @150, @200]) { NSMenuItem *it = [gm addItemWithTitle:[NSString stringWithFormat:@"%@%%", v] action:@selector(eqScale:) keyEquivalent:@""]; it.target = self; it.tag = v.integerValue; it.state = p && fabsf(p->eq_scale - v.floatValue) < 0.5f; }
    gs.submenu = gm;
    if (![m.itemArray.firstObject.title isEqual:SS(@"Сбросить масштаб частот", @"Reset frequency zoom")]) {
        NSMenuItem *pi = [m addItemWithTitle:SS(@"Клавиатура пианино", @"Piano display") action:@selector(togglePiano) keyEquivalent:@""]; pi.target = self; pi.state = self.eq.piano;
    }
}
- (void)panMode:(NSMenuItem *)it { [self set:@"out.panms" value:(float)it.tag]; [self flush]; [self syncPan]; }
- (void)syncPan {                                                       // the pan knob's words follow its mode
    chain_params *p = [self P]; BOOL ms = p && p->out_panms > 0.5f;
    gPanMS = ms;
    for (NSMenuItem *it in self.panKnob.menu.itemArray) it.state = it.tag == (ms ? 1 : 0);
    self.panKnob.titleField.stringValue = Silk(ms ? @"Width" : @"Pan");
    self.panKnob.toolTip = ms ? SS(@"Ширина: влево — уже (меньше боков, до моно), вправо — шире (меньше середины). Правый клик — режим", @"Width: left = narrower (less side, down to mono), right = wider (less mid). Right-click for the mode")
                              : SS(@"Баланс: влево — тише правый канал, вправо — левый. Правый клик — середина / бока", @"Balance: left turns the right channel down, right the left one. Right-click for mid / side");
    [self.panKnob setNeedsDisplay:YES];
}
- (void)togglePiano { self.eq.piano = !self.eq.piano; [[NSUserDefaults standardUserDefaults] setBool:self.eq.piano forKey:@"eqPiano"]; [self placePop]; [self.eq setNeedsDisplay:YES]; }
// ---- EQ Match
- (void)matchToggle {
    self.matching = !self.matching;
    if (self.matching) { _mN = 0; for (int i = 0; i < 256; i++) _mIn[i] = _mRef[i] = 0; }
    [self.eq setNeedsDisplay:YES];
}
- (void)matchSaveRef {
    NSMutableArray *a = [NSMutableArray array]; for (int i = 0; i < 256; i++) [a addObject:@(_mIn[i] / MAX(_mN, 1))];
    [[NSUserDefaults standardUserDefaults] setObject:a forKey:@"eqRefSpec"];
}
// Average both spectra (dB) while listening; the difference, smoothed to a third of an octave, is what to match.
- (void)matchFeed {
    if (!self.matching) return;
    NSArray *saved = [[NSUserDefaults standardUserDefaults] arrayForKey:@"eqRefSpec"];
    BOOL useExt = self.eq.showExt;
    if (!useExt && saved.count != 256) return;
    if (_spec[128] < -110 && _pre[128] < -110) return;                   // silence: nothing to learn
    const float *in = self.eq.showPre && !self.eq.showSpec ? _pre : _pre[64] > -119 ? _pre : _spec;
    for (int i = 0; i < 256; i++) { _mIn[i] += in[i]; _mRef[i] += useExt ? _ext[i] : [saved[i] floatValue]; }
    _mN++;
    for (int i = 0; i < 256; i++) {
        double s = 0; int c = 0;
        for (int k = -9; k <= 9; k++) if (i + k >= 0 && i + k < 256) { s += (_mRef[i + k] - _mIn[i + k]) / _mN; c++; }
        _match[i] = (float)(s / c);
    }
    double mean = 0; for (int i = 40; i < 230; i++) mean += _match[i]; mean /= 190;   // level is not tone: centre it
    for (int i = 0; i < 256; i++) _match[i] -= (float)mean;
    self.eq.match = _mN > 30 ? _match : NULL;
    self.eq.matchInfo = [NSString stringWithFormat:SS(@"EQ Match: слушаю %.0f с", @"EQ Match: listening %.0f s"), _mN / 62.0];
}
// Greedy fit: the largest remaining difference gets a bell (its width from where it halves), up to n bands.
- (void)matchApply:(NSMenuItem *)it {
    int n = (int)it.tag; __block float *rest = calloc(256, sizeof(float)); for (int i = 0; i < 256; i++) rest[i] = _match[i];
    NSMutableArray *made = [NSMutableArray array];
    [self grouped:^{
        for (int k = 0; k < n; k++) {
            int bi = -1; float bv = 0;
            for (int i = 8; i < 248; i++) if (fabsf(rest[i]) > fabsf(bv)) { bv = rest[i]; bi = i; }
            if (bi < 0 || fabsf(bv) < 0.75f) break;
            int lo = bi, hi = bi; while (lo > 0 && fabsf(rest[lo]) > fabsf(bv) / 2 && rest[lo] * bv > 0) lo--; while (hi < 255 && fabsf(rest[hi]) > fabsf(bv) / 2 && rest[hi] * bv > 0) hi++;
            double f = SpecF((bi + 0.5) / 256), fl = SpecF((lo + 0.5) / 256), fh = SpecF((hi + 0.5) / 256);
            float q = (float)fmin(fmax(f / fmax(fh - fl, 1), 0.3), 8), g = fmaxf(fminf(bv, 12), -12);
            chain_params *p = [self P]; int b = FreeBand(p); if (b < 0) break;
            NSString *pre = [NSString stringWithFormat:@"eq%d.", b + 1];
            for (size_t ki = 0; ki < CHAIN_NKEYS; ki++) if (!strncmp(kChainKeys[ki].key, pre.UTF8String, pre.length)) [self set:@(kChainKeys[ki].key) value:chain_key_def(&kChainKeys[ki], [self isApp])];
            [self set:[pre stringByAppendingString:@"type"] value:EQ_BELL]; [self set:[pre stringByAppendingString:@"hz"] value:(float)f];
            [self set:[pre stringByAppendingString:@"q"] value:q]; [self set:[pre stringByAppendingString:@"db"] value:roundf(g * 10) / 10];
            [self set:[pre stringByAppendingString:@"on"] value:1];
            [made addObject:@(b)];
            chain_bandf bf; chain_band_design(&bf, 48000, EQ_BELL, f, q, g, 12, false, false);   // take what it does off the rest
            for (int i = 0; i < 256; i++) { double w = 2 * M_PI * fmin(SpecF((i + 0.5) / 256), 23900) / 48000; rest[i] -= (float)(20 * log10(chain_bandf_mag(&bf, w))); }
        }
    }];
    free(rest);
    self.matching = NO; self.eq.match = NULL; self.eq.matchInfo = nil;
    NSMutableIndexSet *s = [NSMutableIndexSet indexSet]; for (NSNumber *b in made) [s addIndex:b.unsignedIntegerValue];
    if (s.count) [self.eq selectSet:s];
    [self flush];
}
// Several keys as one undo step.
- (void)grouped:(void (^)(void))b {
    if (_grouping) { b(); return; }
    [self record]; _grouping = YES; b(); _grouping = NO;
    [self flush]; [self sync];
}
- (void)soloBand:(int)band on:(BOOL)on { [self set:@"eq.solo" value:on && band < CHAIN_BANDS ? band + 1 : 0]; [self flush]; [self.eq setNeedsDisplay:YES]; }
// The card follows the selected band (0..23), high-pass (EQ_HP) or low-pass (EQ_LP); -1 puts it away.
- (void)selectBand:(int)i {
    if (self.eq.sel != i) self.eq.sel = i;
    self.bandHint.hidden = i >= 0;
    if (i < 0) { self.bandPop.hidden = YES; [self.eq setNeedsDisplay:YES]; return; }
    BOOL cut = i >= CHAIN_BANDS;
    self.bandPop.band = i;
    self.bandPower.key = ActKey(i);
    NSUInteger n = self.eq.picked.count;
    NSString *title = cut ? (i == EQ_HP ? @"HPF" : @"LPF") : [NSString stringWithFormat:@"Band %d", i + 1];
    if (n > 1) title = [NSString stringWithFormat:@"%@ +%lu", title, (unsigned long)(n - 1)];
    [self.bandPower setTitleText:title];
    self.bandPower.color = Hex([BandColor(i) blendedColorWithFraction:0.35 ofColor:NSColor.whiteColor]);
    self.bandType.key = BandKey(i, @"type"); self.slopeSeg.key = BandKey(i, @"slope"); self.bandPlace.key = BandKey(i, @"place"); self.bandAuto.key = BandKey(i, @"auto"); self.bandDynOff.key = BandKey(i, @"dynoff"); self.bandGq.key = BandKey(i, @"gq");
    NSArray *f = @[@"hz", @"db", @"q", @"range", @"thr"];
    for (NSUInteger k = 0; k < self.bandKnobs.count; k++) {
        self.bandKnobs[k].key = BandKey(i, f[k]);
        self.bandKnobs[k].toolTip = KnobHelp(BandKey(i, f[k]));
        self.bandKnobs[k].value = NAN;
    }
    self.bandPop.hidden = NO;
    [self placePop];
    if (self.target) [self sync];
}
// Lay the band card out under the display, the whole width of it: what each shape uses (Gain only where it has one,
// Range for bells and shelves, Threshold / Attack / Release on a dynamic band without auto threshold), its pointer on the dot.
- (void)placePop {
    int i = self.eq.sel;
    if (i < 0 || !self.target || !self.bandPop || self.bandPop.hidden) return;
    chain_params *p = [self P]; if (!p) return;
    BOOL cut = i >= CHAIN_BANDS;
    int ty = BandShape(p, i);
    BOOL gain = !cut && chain_has_gain(ty), canDyn = !cut && chain_can_dyn(ty), dynb = canDyn && p->eq_range[i] != 0, man = dynb && p->eq_auto[i] < 0.5f;
    BOOL qMatters = !(BandSlope(p, i) <= 6.01f && ty != EQ_BELL && ty != EQ_NOTCH && ty != EQ_BANDPASS);   // first-order shelves, cuts, tilts: no Q
    BOOL vis[5] = {YES, gain, !cut && qMatters, canDyn, man};
    for (NSUInteger k = 0; k < self.bandKnobs.count; k++) self.bandKnobs[k].hidden = !vis[k];
    self.bandType.hidden = cut; self.bandPlace.hidden = cut || !self.eq.stereo; self.bandAuto.hidden = self.bandDynOff.hidden = self.bandStatic.hidden = !dynb;
    self.bandGq.hidden = cut || ty != EQ_BELL;
    CGFloat kh = self.bandKnobs[0].frame.size.height;
    NSRect ef = self.eq.frame; CGFloat pw = ef.size.width;              // the card runs the whole width of the display
    CGFloat x = 124, xr = pw - (self.bandPlace.hidden ? 40 : 98);       // left: switches; right: stereo placement, band stepping, delete
    // a column of band switches before them, as on the rings of Pro-Q 3: Gain-Q (bells), then Auto / Dyn off / Static (dynamic bands)
    // at most two rows a column (the card holds three, the third is for the knob labels): Gain-Q over Static, Auto over Dyn off
    NSMutableArray<NSArray<NSView *> *> *cols = [NSMutableArray array];
    NSArray *ca = [@[self.bandGq, self.bandStatic] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"hidden == NO"]];
    NSArray *cb = [@[self.bandAuto, self.bandDynOff] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"hidden == NO"]];
    for (NSView *v in @[self.bandAuto, self.bandDynOff, self.bandGq]) if (!v.hidden) [(MKLed *)v fit];
    if (ca.count) [cols addObject:ca];
    if (cb.count) [cols addObject:cb];
    CGFloat colW[2] = {0, 0};
    for (NSUInteger c = 0; c < cols.count; c++) for (NSView *v in cols[c]) colW[c] = MAX(colW[c], v.frame.size.width);
    for (NSUInteger c = 0; c < cols.count; c++) xr -= colW[c] + 10;
    NSMutableArray<MKKnob *> *kv = [NSMutableArray array]; for (MKKnob *k in self.bandKnobs) if (!k.hidden) [kv addObject:k];
    CGFloat slot = kv.count ? (xr - x) / kv.count : 0;                   // knobs spread evenly over the rest
    for (NSUInteger n = 0; n < kv.count; n++) [kv[n] setFrameOrigin:NSMakePoint(round(x + slot * n + (slot - kv[n].frame.size.width) / 2), 14)];
    [self.bandPower setFrameOrigin:NSMakePoint(12, 14)];
    if (cut) [self.slopeSeg setFrameOrigin:NSMakePoint(10, 39)];
    else { [self.bandType setFrameOrigin:NSMakePoint(10, 39)]; [self.slopeSeg setFrameOrigin:NSMakePoint(10, 65)]; }
    [self.solo setFrameOrigin:NSMakePoint(72, cut ? 39 : 65)];
    if (!self.bandPlace.hidden) [self.bandPlace setFrameOrigin:NSMakePoint(pw - 92, 39)];
    self.bandSplit.hidden = self.bandPlace.hidden;
    if (!self.bandSplit.hidden) [self.bandSplit setFrameOrigin:NSMakePoint(pw - 92, 66)];
    [self.bandPrev setFrameOrigin:NSMakePoint(pw - 34, 12)]; [self.bandNext setFrameOrigin:NSMakePoint(pw - 34, 36)]; [self.bandDel setFrameOrigin:NSMakePoint(pw - 34, 66)];
    {
        CGFloat cx = xr + 4;
        for (NSUInteger c = 0; c < cols.count; c++) {
            CGFloat oy = 14; for (NSView *v in cols[c]) { [v setFrameOrigin:NSMakePoint(cx, oy)]; oy += 25; }
            cx += colW[c] + 10;
        }
    }
    CGFloat ph = MAX(kh + 12, 88) + 6;
    NSPoint q = [self.eq node:i p:p];
    self.bandPop.frame = NSMakeRect(ef.origin.x, NSMaxY(ef) + 4, pw, ph);
    self.bandPop.pointerX = q.x;                                        // the pointer still marks the dot
    [self.bandPop setNeedsDisplay:YES];
}
- (void)soloOn:(BOOL)on {
    int i = self.eq.sel;
    [self set:@"eq.solo" value:on && i >= 0 && i < CHAIN_BANDS ? i + 1 : 0];
    [self flush];
}

// DEFAULT on a module: every key of that module back to its factory value, as one undoable step.
// ---- A / B: the equalizer's keys (bands, high- and low-pass, EQ options) of the slot not in use, kept per page while the app runs
static BOOL ABKey(const chain_key *k) { return (!strncmp(k->key, "eq", 2) || !strncmp(k->key, "hpf.", 4) || !strncmp(k->key, "lpf.", 4)) && strcmp(k->key, "eq.solo"); }
- (NSData *)abNow {
    chain_params *p = [self P]; NSMutableData *d = [NSMutableData dataWithLength:CHAIN_NKEYS * sizeof(float)]; float *v = d.mutableBytes;
    for (size_t i = 0; i < CHAIN_NKEYS; i++) v[i] = p ? *chain_field(p, &kChainKeys[i]) : 0;
    return d;
}
- (int)abCur { return self.target ? self.abSlot[self.target].intValue : 0; }
- (void)abShow { int c = [self abCur]; self.abA.lit = c == 0; self.abB.lit = c == 1; }
- (void)abSwitch:(int)slot {
    if (!self.target || ![self P] || slot == [self abCur]) return;
    if (!self.abOther) { self.abOther = [NSMutableDictionary dictionary]; self.abSlot = [NSMutableDictionary dictionary]; }
    NSData *now = [self abNow], *other = self.abOther[self.target] ?: now;   // B starts as a copy of A
    [self record];
    chain_params *p = [self P]; const float *v = other.bytes;
    for (size_t i = 0; i < CHAIN_NKEYS; i++) if (ABKey(&kChainKeys[i])) *chain_field(p, &kChainKeys[i]) = v[i];
    self.abOther[self.target] = now; self.abSlot[self.target] = @(slot);
    _dirty = YES; [self flush]; [self sync]; [self abShow];
    [self selectBand:-1];
}
- (void)abCopyOver {
    if (!self.target || ![self P]) return;
    if (!self.abOther) { self.abOther = [NSMutableDictionary dictionary]; self.abSlot = [NSMutableDictionary dictionary]; }
    self.abOther[self.target] = [self abNow];
}
- (void)defaults:(NSArray<NSString *> *)prefixes {
    [self record];
    chain_params *p = [self P];
    for (size_t i = 0; i < CHAIN_NKEYS; i++)
        for (NSString *px in prefixes)
            if (!strncmp(kChainKeys[i].key, px.UTF8String, px.length)) { *chain_field(p, &kChainKeys[i]) = chain_key_def(&kChainKeys[i], [self isApp]); break; }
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
    if (mona_update_repo()) {                                           // updates from GitHub releases (update.m), same state as the menu's line
        self.updBtn = [[MKPush alloc] initWithLabel:@"CHECK FOR UPDATES"]; [self.toolsPanel addSubview:self.updBtn];
        self.updBtn.pressed = ^{ w.updQuiet = NO; if (mona_update_state() == MonaUpdateAvailable) mona_update_install(); else mona_update_check(); };
        self.updNote = [self note:@"" in:self.toolsPanel];
        // The window asks GitHub itself when it opens, then every 12 hours (the menu bar app does the same on its own):
        // a new version shows here and in the sidebar without pressing anything. Not in tests and pictures.
        if (getenv("MONA_UPDATE_API") || (!getenv("MONA_SNAPSHOT") && !getenv("MONA_SELFTEST") && !getenv("MONA_LAYOUTCHECK") && !getenv("MONA_NO_UPDATE_CHECK"))) {   // tests: a local release file
            self.updQuiet = YES; mona_update_check();
            [NSTimer scheduledTimerWithTimeInterval:12 * 3600 repeats:YES block:^(NSTimer *t) { (void)t; if (mona_update_state() != MonaUpdateAvailable) { w.updQuiet = YES; mona_update_check(); } }];
        }
        [[NSNotificationCenter defaultCenter] addObserverForName:MonaUpdateChanged object:nil queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(NSNotification *n) { (void)n; [w syncUpdate]; }];
        [self syncUpdate];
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
    if (self.updNote.stringValue.length) {                             // an update's "what's new": the row grows to show it (there is room below)
        CGFloat nw = W - 2 * (thirdW + gap) - 48;
        CGFloat nh = ceil([self.updNote.cell cellSizeForBounds:NSMakeRect(0, 0, nw, 1e4)].height);
        r2 = MIN(MAX(r2, 104 + nh + 16), H - gap - r1);
    }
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
    if (self.updBtn) [self.updBtn setFrameOrigin:NSMakePoint(22, 76)];
    if (self.updNote) self.updNote.frame = NSMakeRect(24, 104, thirdW - 48, MAX(16, r2 - 104 - 14));
}
// The update button says where it is: check / update to X / downloading / installing / up to date / failed (tooltip: why).
- (void)syncUpdate {
    if (!self.updBtn) return;
    NSString *v = mona_update_latest() ?: @"", *t;
    switch (mona_update_state()) {
    case MonaUpdateAvailable: t = [NSString stringWithFormat:@"UPDATE TO %@", v]; break;
    case MonaUpdateChecking: t = @"CHECKING…"; break;
    case MonaUpdateDownloading: t = [NSString stringWithFormat:@"DOWNLOADING %d %%", (int)lround(mona_update_progress() * 100)]; break;
    case MonaUpdateInstalling: t = @"INSTALLING…"; break;
    case MonaUpdateCurrent: t = [NSString stringWithFormat:@"UP TO DATE · %@", mona_update_current()]; break;
    case MonaUpdateFailed: t = @"UPDATE FAILED · RETRY"; break;
    default: t = @"CHECK FOR UPDATES"; break;
    }
    if (mona_update_state() == MonaUpdateFailed && self.updQuiet) t = @"CHECK FOR UPDATES";   // its own check failed (offline): nothing to retry yet
    NSString *note = @"";
    if (mona_update_state() == MonaUpdateAvailable || mona_update_state() == MonaUpdateDownloading || mona_update_state() == MonaUpdateInstalling) {
        note = [NSString stringWithFormat:SS(@"Вышла Mona %@ (у тебя %@). Кнопка выше скачает её с GitHub, проверит и установит — macOS спросит пароль.",
                                             @"Mona %@ is out (you have %@). The button above downloads it from GitHub, verifies and installs it; macOS asks for the password."), v, mona_update_current()];
        NSString *n = mona_update_notes();
        if (n.length) {
            NSArray *pts = [n componentsSeparatedByString:@"\n"]; NSMutableString *m = [NSMutableString stringWithFormat:@"%@\n\n%@", note, SS(@"Что нового:", @"What's new:")];
            for (NSUInteger i = 0; i < pts.count; i++) [m appendFormat:@"\n• %@", pts[i]];
            note = m;
        }
    } else if (mona_update_state() == MonaUpdateFailed && !self.updQuiet) note = mona_update_error() ?: @"";
    if (self.updNote && ![self.updNote.stringValue isEqual:note]) {
        self.updNote.stringValue = note; self.updNote.toolTip = note.length ? note : nil;
        if (self.setupView && !self.setupView.hidden) [self layout];   // the row's height follows the note
    }
    [self updateSideBadges];
    self.updBtn.label = t; self.updBtn.lit = mona_update_state() == MonaUpdateAvailable;
    NSFont *f = F(8.5, NSFontWeightBold);
    [self.updBtn setFrameSize:NSMakeSize(ceil([t sizeWithAttributes:@{NSFontAttributeName: f, NSKernAttributeName: @0.8}].width) + 14, 18)];
    self.updBtn.toolTip = mona_update_state() == MonaUpdateFailed ? mona_update_error()
                        : [NSString stringWithFormat:SS(@"Обновления с GitHub (%@): скачать, проверить и установить; macOS спросит пароль", @"Updates from GitHub (%@): download, verify and install; macOS asks for the password"), mona_update_repo()];
    [self.updBtn setNeedsDisplay:YES];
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
        self.fxPower.key = fk[t];                                         // no name of its own: the lit tab says which effect (it was "REVERB" twice)
        self.fxPower.on = chain_get([self P], [fk[t] UTF8String]) > 0.5f;
        self.fxPower.toolTip = [NSString stringWithFormat:SS(@"Включить или выключить: %@", @"Turn on or off: %@"), self.fxTabs[t].title];
    }
    for (NSUInteger i = 0; i < self.fxPages.count; i++) self.fxPages[i].hidden = (int)i != t;
    for (NSUInteger i = 0; i < self.fxTabs.count; i++) self.fxTabs[i].alphaValue = (int)i == t ? 1 : 0.75;
    [self.fxPanel setNeedsDisplay:YES];
    [self layout];
}
// The meter belongs to the tube compressor: lit, and its needle alive, only while the module is on (and Processing
// is on). Off, it is dark and rests, in GR and in OUTPUT alike: choosing GR / OUTPUT changes the scale, not the power
// (it used to light the lamp on every click, and OUTPUT stayed lit with the module off).
- (BOOL)vuPowered { chain_params *p = [self P]; return p && p->on > 0.5f && p->tube_model >= 1; }
- (void)vuMode:(int)m {
    self.vu.mode = m; self.vuGR.on = m == 0; self.vuOut.on = m == 1; self.vu.lamp = [self vuPowered];
    self.vu.caption = m == 0 ? @"GAIN REDUCTION" : @"OUTPUT";
}

// The level readouts over the header meters; a narrow meter says IN / OUT instead, so the number is never cut.
- (void)showReadouts {
    NSString *iv = _inVal ?: @"−∞ dB", *ov = _outVal ?: @"−∞ dB";
    NSString *it = [@"INPUT  " stringByAppendingString:iv], *ot = [@"OUTPUT  " stringByAppendingString:ov];
    NSDictionary *fa = @{NSFontAttributeName: self.inLabel.font};
    CGFloat iw = self.inLabel.frame.size.width - 6, ow = self.outLabel.frame.size.width - 6;   // the field's own padding
    if ([it sizeWithAttributes:fa].width > iw) it = [@"IN  " stringByAppendingString:iv];
    if ([it sizeWithAttributes:fa].width > iw) it = iv;                  // a narrow meter: the number alone (the scale says IN)
    if ([ot sizeWithAttributes:fa].width > ow) ot = [@"OUT  " stringByAppendingString:ov];
    if ([ot sizeWithAttributes:fa].width > ow) ot = ov;
    if (![self.inLabel.stringValue isEqual:it]) self.inLabel.stringValue = it;
    if (![self.outLabel.stringValue isEqual:ot]) self.outLabel.stringValue = ot;
}
- (void)layout {
    NSSize S = self.root.bounds.size;
    if (S.width < 100) return;
    CGFloat sw = 236, x0 = sw + 20, W = S.width - x0 - 20;
    self.side.frame = NSMakeRect(0, 0, sw, S.height);
    // header
    // The heading and its subtitle take what they need on the left; the controls on the right give way
    // in turn (the preset menu to 150, the meters to 126 where every number still reads, the menu to 120, the
    // meters further), and only then the subtitle is cut with "…".
    for (MKKnob *k in [NSArray arrayWithObjects:self.outKnob, self.panKnob, self.volKnob, self.micKnob, nil]) [k setFrameSize:NSMakeSize(56, k.frame.size.height)];   // header knobs: as wide as "MIC LEVEL" / "-12.0 dB"
    CGFloat needL = ceil(MAX(self.heading.attributedStringValue.size.width, self.sub.attributedStringValue.size.width + 2)) + 24;
    CGFloat fixedR = self.outKnob.frame.size.width + 8 + 14 + 16 + self.bypass.frame.size.width + 20 + 96 + 36 + 40
                   + ((self.target && ![self.target isEqual:@"voice"] && ![self.target isEqual:@"setup"]) ? self.volKnob.frame.size.width + self.micKnob.frame.size.width + self.panKnob.frame.size.width + 24 : 0)
                   - ([self.target isEqual:@"setup"] ? 96 + 36 + 40 + self.bypass.frame.size.width + 20 + self.outKnob.frame.size.width + 8 : 0);
    CGFloat room = S.width - 20 - x0 - fixedR;                                   // for both meters, the menu and the text
    CGFloat mw = 150, pw = 210;
    if (room - 2 * mw - pw < needL) pw = MAX(150, room - 2 * mw - needL);
    if (room - 2 * mw - pw < needL) mw = MAX(126, floor((room - pw - needL) / 2));
    if (room - 2 * mw - pw < needL) pw = MAX(120, room - 2 * mw - needL);
    if (room - 2 * mw - pw < needL) mw = MAX(60, floor((room - pw - needL) / 2));
    CGFloat leftW = room - 2 * mw - pw - 16;
    {                                                                    // a long app name: the heading steps down from 22 to 16 pt before it is cut
        CGFloat avail = MAX(120, leftW + 12) - 6, fs = 22;
        while (fs > 16 && [self.heading.stringValue sizeWithAttributes:@{NSFontAttributeName: F(fs, NSFontWeightBold)}].width > avail) fs -= 0.5;
        if (fabs(self.heading.font.pointSize - fs) > 0.01) self.heading.font = F(fs, NSFontWeightBold);
    }
    self.heading.frame = NSMakeRect(x0, 34, MAX(120, leftW + 12), 30);
    self.sub.frame = NSMakeRect(x0 + 2, 66, MAX(120, leftW), 18);
    self.heading.lineBreakMode = self.sub.lineBreakMode = NSLineBreakByTruncatingTail;
    self.sub.toolTip = self.sub.attributedStringValue.size.width > self.sub.frame.size.width ? self.sub.stringValue : nil;
    CGFloat rx = S.width - 20;
    [self.outKnob setFrameOrigin:NSMakePoint(rx - self.outKnob.frame.size.width, 12)]; rx -= self.outKnob.frame.size.width + 8;
    BOOL appH = self.target && ![self.target isEqual:@"voice"] && ![self.target isEqual:@"setup"];
    self.micKnob.hidden = self.panKnob.hidden = !appH;
    if (appH) {
        [self syncPan];
        [self.panKnob setFrameOrigin:NSMakePoint(rx - self.panKnob.frame.size.width, 12)]; rx -= self.panKnob.frame.size.width + 8;
        [self.volKnob setFrameOrigin:NSMakePoint(rx - self.volKnob.frame.size.width, 12)]; rx -= self.volKnob.frame.size.width + 8;
        [self.micKnob setFrameOrigin:NSMakePoint(rx - self.micKnob.frame.size.width, 12)]; rx -= self.micKnob.frame.size.width + 8;
    }
    self.outMeter.frame = NSMakeRect(rx - mw, 58, mw, 25); self.outLabel.frame = NSMakeRect(rx - mw, 40, mw, 14); rx -= mw + 14;   // 11 pt of LEDs + the scale
    self.inMeter.frame = NSMakeRect(rx - mw, 58, mw, 25); self.inLabel.frame = NSMakeRect(rx - mw, 40, mw, 14); rx -= mw + 16;
    [self showReadouts];
    [self.bypass setFrameOrigin:NSMakePoint(rx - self.bypass.frame.size.width, 50)]; rx -= self.bypass.frame.size.width + 20;
    BOOL appPage = self.target && ![self.target isEqual:@"voice"] && ![self.target isEqual:@"setup"];
    self.toMic.hidden = !appPage;
    self.muteLed.hidden = self.volKnob.hidden = !appPage;

    self.reset.frame = NSMakeRect(rx - 88, 44, 88, 30); rx -= 96;
    self.redoBtn.frame = NSMakeRect(rx - 32, 44, 32, 30); rx -= 36;
    self.undoBtn.frame = NSMakeRect(rx - 32, 44, 32, 30); rx -= 40;
    self.preset.frame = NSMakeRect(rx - pw, 45, pw, 28);
    BOOL setup = [self.target isEqual:@"setup"];
    if (self.setupView) {
        for (NSView *v in @[self.preset, self.undoBtn, self.redoBtn, self.reset, self.bypass, self.outKnob]) v.hidden = setup;
        for (NSView *v in @[self.chain, self.eqPanel, self.compPanel, self.dynPanel, self.tubePanel, self.fxPanel]) v.hidden = setup;
        self.setupView.hidden = !setup;
        if (setup) [self layoutSetup:NSMakeRect(x0, 96, W, S.height - 96 - 20)];
    }
    // chain
    // chain: stages and plugins in one order, over two lines (three when many plugins would leave their names unreadable);
    // on an app page its last line ends at the app's own switches
    BOOL appPg = self.target && ![self.target isEqual:@"voice"] && ![self.target isEqual:@"setup"];
    if (self.destSeg) for (NSView *v in @[self.destSeg, self.routeLabel, self.routePop]) v.hidden = !appPg;
    CGFloat end2 = 0;
    if (appPg) end2 = W - self.destSeg.frame.size.width - 10 - self.toMic.frame.size.width - 18 - self.muteLed.frame.size.width - 18 - 196 - self.routeLabel.frame.size.width - 16;
    int lines = self.target ? [self.chain linesFor:W end2:end2] : 2;   // no page yet (the first layout): no chain to measure
    CGFloat dy = (lines - 2) * 38;                                     // the last line (and the app switches) this much lower
    self.chain.frame = NSMakeRect(x0, 96, W, 38 * lines);
    self.plugs.frame = NSMakeRect(x0, 136 + dy, W, 36);
    if (appPg) {
        CGFloat ax = x0 + W;
        [self.destSeg setFrameOrigin:NSMakePoint(ax - self.destSeg.frame.size.width, 143 + dy)]; ax -= self.destSeg.frame.size.width + 10;
        [self.toMic setFrameOrigin:NSMakePoint(ax - self.toMic.frame.size.width, 145 + dy)]; ax -= self.toMic.frame.size.width + 18;
        [self.muteLed setFrameOrigin:NSMakePoint(ax - self.muteLed.frame.size.width, 145 + dy)]; ax -= self.muteLed.frame.size.width + 18;
        self.routePop.frame = NSMakeRect(ax - 190, 141 + dy, 190, 26); ax -= 196;
        [self.routeLabel setFrameOrigin:NSMakePoint(ax - self.routeLabel.frame.size.width, 148 + dy)]; ax -= self.routeLabel.frame.size.width;
        self.plugs.hintEnd = ax - x0 - 16; self.chain.line2End = ax - x0 - 16;
    } else self.plugs.hintEnd = self.chain.line2End = 0;
    [self.plugs setNeedsDisplay:YES]; [self.chain setNeedsDisplay:YES];
    // two rows of modules
    CGFloat top = 182 + dy, gap = 14, avail = S.height - top - 20 - gap, r2 = (avail + dy) - floor((avail + dy) * 0.53), r1 = avail - r2;
    // a third chain line comes out of the top row only: the compressor's row keeps its height
    // Top: EQ and the tube compressor (a meter you glance at). Bottom, in the middle: the compressor, wide, so its
    // display and six knobs sit side by side where they are easy to set (the owner's layout, 01.01.2027).
    CGFloat tubeW = MIN(420, MAX(360, floor(W * 0.31))), eqW = W - tubeW - gap;   // the EQ gets the room: its log scale needs width up to 30k
    self.eqPanel.frame = NSMakeRect(x0, top, eqW, r1);
    self.tubePanel.frame = NSMakeRect(x0 + eqW + gap, top, tubeW, r1);
    CGFloat y2 = top + r1 + gap, dynW = 246, fxW = 410, compW = W - dynW - fxW - 2 * gap;
    self.dynPanel.frame = NSMakeRect(x0, y2, dynW, r2);
    self.compPanel.frame = NSMakeRect(x0 + dynW + gap, y2, compW, r2);
    self.fxPanel.frame = NSMakeRect(x0 + dynW + compW + 2 * gap, y2, fxW, r2);

    // EQ: analyser options right of the title, display, band tabs, the strip of the selected band
    CGFloat lx = eqW - 16 - self.freezeBtn.frame.size.width;
    [self.freezeBtn setFrameOrigin:NSMakePoint(lx, 11)]; lx -= 8 + self.anaBtn.frame.size.width;
    [self.anaBtn setFrameOrigin:NSMakePoint(lx, 11)];
    lx -= 14 + self.abCopy.frame.size.width; [self.abCopy setFrameOrigin:NSMakePoint(lx, 11)];
    lx -= 4 + self.abB.frame.size.width; [self.abB setFrameOrigin:NSMakePoint(lx, 11)];
    lx -= 2 + self.abA.frame.size.width; [self.abA setFrameOrigin:NSMakePoint(lx, 11)];
    [self abShow];
    CGFloat cardH = MAX(self.bandKnobs[0].frame.size.height + 12, 88) + 6;  // the strip under the display holds the band card
    self.eq.frame = NSMakeRect(14, 38, eqW - 28, r1 - 52 - cardH - 6);
    self.bandHint.frame = NSMakeRect(14, NSMaxY(self.eq.frame) + 4 + cardH / 2 - 8, eqW - 28, 16);
    [self placePop];
    // compressor: curve and GR meter on the left, knobs in a 3 x 2 grid on the right
    CGFloat kw = self.compKnobs[0].frame.size.width, kh = self.compKnobs[0].frame.size.height;
    CGFloat curveH = r2 - 54;
    int cols = 2, rows = 3;
    CGFloat gridW = cols * kw + (cols - 1) * 4, curveW = compW - gridW - 18 - 40;   // the display takes all the width left of the knobs
    self.transfer.frame = NSMakeRect(16, 40, curveW, curveH);
    self.compGR.frame = NSMakeRect(16 + curveW + 8, 40, 14, curveH);
    CGFloat rowGap = MAX(0, MIN(14, (curveH - rows * kh) / (rows - 1))), gx = compW - gridW - 8, gy = 40 + MAX(0, (curveH - rows * kh - (rows - 1) * rowGap) / 2);
    for (NSUInteger i = 0; i < self.compKnobs.count; i++)
        [self.compKnobs[i] setFrameOrigin:NSMakePoint(gx + (i % cols) * (kw + 4), gy + (i / cols) * (kh + rowGap))];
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
    [self.eqDef setFrameOrigin:NSMakePoint(self.eqPanel.titleEnd + 14, 11)];
    [self.compDef setFrameOrigin:NSMakePoint(self.compPanel.titleEnd + 14, 11)];
    [self.gateDef setFrameOrigin:NSMakePoint(self.dynPanel.titleEnd + 8, 11)];
    [self.tubeDef setFrameOrigin:NSMakePoint(self.tubePanel.titleEnd + 14, 11)];
    [self.fxDef setFrameOrigin:NSMakePoint(self.fxPanel.titleEnd + 14, 11)];
    Row(self.dsKnobs, 30, dynW - 30, dsTop + 24);
    // tube: a big VU on top with GR / OUTPUT under it, the model switch, Drive and Mix in one row at the bottom
    CGFloat mh = self.model.frame.size.height, th = self.tubeKnobs[0].frame.size.height;
    CGFloat rowTop = r1 - MAX(mh, th) - 12;                            // knobs sit on the bottom edge
    CGFloat vuW = MIN(380, MIN(tubeW - 36, (rowTop - 40 - 34) * 1.6)), vuH = vuW / 1.6;   // a meter has a real size
    CGFloat ox = floor((tubeW - vuW) / 2);
    self.vu.frame = NSMakeRect(ox, 40, vuW, vuH);
    [self.vuGR setFrameOrigin:NSMakePoint(ox + 6, NSMaxY(self.vu.frame) + 10)];
    [self.vuOut setFrameOrigin:NSMakePoint(ox + 6 + self.vuGR.frame.size.width + 18, NSMaxY(self.vu.frame) + 10)];
    CGFloat tw = self.model.frame.size.width + 2 * self.tubeKnobs[0].frame.size.width, gapK = MIN(24, MAX(0, (tubeW - 24 - tw) / 2));
    CGFloat kx = floor((tubeW - tw - 2 * gapK) / 2);
    [self.model setFrameOrigin:NSMakePoint(kx, rowTop + MAX(0, th - mh))];   // bottoms line up
    kx += self.model.frame.size.width + gapK;
    for (MKKnob *k in self.tubeKnobs) { [k setFrameOrigin:NSMakePoint(kx, rowTop + MAX(0, mh - th))]; kx += k.frame.size.width + gapK; }
    // effects
    CGFloat tx = 18;
    CGFloat slot = (fxW - 2 * tx) / MAX(1, (CGFloat)self.fxTabs.count);   // equal slots: nothing runs past the edge
    for (NSUInteger i = 0; i < self.fxTabs.count; i++) {
        MKLed *t = self.fxTabs[i]; [t fit];
        NSRect r = t.frame; r.size.width = MIN(r.size.width, slot - 2);
        r.origin = NSMakePoint(tx + i * slot + (slot - r.size.width) / 2, 40); t.frame = r;
    }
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
        else if ([sec hasPrefix:@"eq"] && sec.length >= 3 && isdigit([sec characterAtIndex:2]))
            secOn = chain_get(p, [[sec stringByAppendingString:@".on"] UTF8String]) * chain_get(p, [[sec stringByAppendingString:@".act"] UTF8String]);
        else if (![sec hasPrefix:@"eq"] && ![sec isEqual:@"out"]) { const chain_key *ki = KeyInfo([sec stringByAppendingString:@".on"]); if (ki) secOn = chain_get(p, ki->key); }
        k.dim = !on || secOn < 0.5f;
    }
    for (MKLed *l in self.leds) {
        if ([l.key isEqual:@"eq"]) { BOOL any = NO; for (int b = 0; b < CHAIN_BANDS; b++) if (p->eq_on[b] > 0.5f) any = YES; l.on = any; continue; }
        l.on = (IsUIKey(l.key) ? [self getKey:l.key] : chain_get(p, l.key.UTF8String)) > 0.5f;
    }
    for (MKSeg *sg in self.segs) sg.value = IsUIKey(sg.key) ? [self getKey:sg.key] : chain_get(p, sg.key.UTF8String);
    for (MKPick *pk in self.picks) { pk.value = chain_get(p, pk.key.UTF8String); [pk setNeedsDisplay:YES]; }
    [self placePop];
    int pr = chain_which_preset(p);
    [self showPreset:pr];
    for (NSView *v in @[self.eq, self.transfer, self.chain, self.plugs]) [v setNeedsDisplay:YES];
    for (MKFxViz *v in self.fxViz) if (!v.hidden && !v.superview.hidden) [v setNeedsDisplay:YES];
    self.vu.lamp = [self vuPowered];
    [self updateSideBadges];
}
- (void)updateSideBadges {
    NSMutableArray *rows = [NSMutableArray array];
    for (NSDictionary *r in self.side.rows) {
        NSMutableDictionary *m = [r mutableCopy];
        chain_entry *ce = chain_entry_find(&_f, [r[@"key"] UTF8String], false);
        m[@"fx"] = @(ce ? CountFx(&ce->p) + ce->nplug : 0);
        if (r[@"playing"]) {                                           // a running app: does its sound go through effects?
            BOOL fx = ce && ce->p.on > 0.5f && [m[@"fx"] intValue] > 0;
            m[@"sub"] = AppSub(r[@"key"], [r[@"playing"] boolValue], [r[@"live"] boolValue] ? @{r[@"key"]: @1} : @{}, fx, ce && ce->p.mute > 0.5f);
        }
        if ([r[@"key"] isEqual:@"setup"]) {                             // a new version: a lit badge on "Input & output", where the button is
            if (mona_update_state() == MonaUpdateAvailable && mona_update_latest()) m[@"badge"] = mona_update_latest(); else [m removeObjectForKey:@"badge"];
        }
        [rows addObject:m];
    }
    if (![rows isEqualToArray:self.side.rows]) { self.side.rows = rows; [self.side setNeedsDisplay:YES]; }
}

// ---- actions

- (void)plugsChanged {
    if (self.chain.bounds.size.width > 0) {                           // more or fewer lines: the window lays out again
        CGFloat W = self.chain.bounds.size.width, e2 = self.chain.line2End;
        if ([self.chain linesFor:W end2:e2] != [self.chain lines]) [self layout];
    }
    _dirty = YES; [self flush]; [self.plugs setNeedsDisplay:YES]; [self.chain setNeedsDisplay:YES]; [self updateSideBadges]; }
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
        [self.plugs setNeedsDisplay:YES]; [self.chain setNeedsDisplay:YES];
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
- (void)resetAll:(id)s { (void)s; [self record]; chain_defaults_for([self P], [self isApp]); _dirty = YES; [self flush]; [self sync]; }
- (void)pick:(NSString *)k {
    if (self.target && [self P]->eq_solo != 0) { [self P]->eq_solo = 0; _dirty = YES; }
    [self flush];
    BOOL newPage = ![self.target isEqual:k];
    if (newPage) [self.transfer clearHistory];   // the history belongs to the page it was recorded on
    self.target = k; self.side.selected = k;
    BOOL voice = [k isEqual:@"voice"], setup = [k isEqual:@"setup"];
    self.heading.stringValue = setup ? SS(@"Вход и выход", @"Input & output") : voice ? SS(@"Микрофон", @"Microphone") : NameOfApp(k);
    self.sub.stringValue = setup ? SS(@"микрофон, мониторинг, запись", @"microphone, monitoring, recording")
                         : voice ? SS(@"голос → Mona Mono и Mona Stereo", @"voice → Mona Mono and Mona Stereo")
                                 : SS(@"звук программы", @"app sound");
    [self fillSetup];
    [self layout];                                   // the header fits its new texts
    [self applyRTA];
    if (!setup && ![self.bandPage isEqual:k]) {      // a new page opens on its first band that is on
        self.bandPage = k;
        chain_params *p0 = [self P]; int first = -1;
        for (int b = 0; b < CHAIN_BANDS && first < 0; b++) if (p0->eq_on[b] > 0.5f) first = b;
        [self selectBand:first];
    }
    [self sync];
}
// Who hears the app: you, the mic (TO MIC), both, or no one. The fx badge next to it says how many effects it has.
static NSString *AppSub(NSString *b, BOOL playing, NSDictionary *spec, BOOL fx, BOOL muted) {
    BOOL mic = spec[b] != nil;
    if (mic) return muted ? SS(@"только в микрофон", @"mic only") : SS(@"тебе и в микрофон", @"you and the mic");
    if (muted) return SS(@"заглушена", @"muted");
    if (fx) return SS(@"только тебе", @"you only");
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
    const char *fixed = getenv("MONA_SNAPSHOT_APPS");           // tests: a fixed app list for pictures, so no one's running apps end up in them
    if (fixed && !self.lastApps) {
        NSMutableArray *fa = [NSMutableArray array];
        for (NSString *b in [[NSString stringWithUTF8String:fixed] componentsSeparatedByString:@","]) if (b.length) [fa addObject:@{@"bundle": b, @"playing": @NO}];
        self.lastApps = fa;
    }
    if (@available(macOS 14.2, *)) if (!self.lastApps) self.lastApps = AudioApps();
    for (NSDictionary *e in self.lastApps) {
        NSString *b = e[@"bundle"];
        if (!b.length || [seen containsObject:b]) continue;
        [seen addObject:b];
        [rows addObject:@{@"key": b, @"name": e[@"name"] ?: NameOfApp(b), @"sub": AppSub(b, [e[@"playing"] boolValue], spec, NO, NO), @"live": @(spec[b] != nil),
                          @"playing": @([e[@"playing"] boolValue]), @"icon": IconOfApp(b)}];   // updateSideBadges adds "with effects"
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
                dispatch_async(dispatch_get_main_queue(), ^{ if (getenv("MONA_SNAPSHOT_APPS")) return; wl.lastApps = apps; [wl fillTargets]; });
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
    float dyn[MM_BANDS] = {0}, lvl[MM_BANDS]; for (int b = 0; b < MM_BANDS; b++) lvl[b] = -120;
    if (mm) {
        BOOL alive = ns - mm->t < 400000000ull;
        if (voice && alive) {
            inDb = DB(mm->in_pk); outDb = DB(mm->out_pk); cgr = mm->comp_gr; tgr = mm->tube_gr; dgr = mm->ds_gr; gate = mm->gate; cin = mm->comp_in;
            for (int b = 0; b < MM_BANDS; b++) { dyn[b] = mm->eq_dyn[b]; lvl[b] = mm->eq_lvl[b]; }
        }
        NSMutableArray<NSString *> *listen = [NSMutableArray array];    // playing apps with no tap of their own: the bridge listens
        if ([self.target isEqual:@"setup"]) outDb = ns - mm->mix_t < 400000000ull ? DB(mm->mix_pk) : -120;   // setup: what the microphone sends (voice + apps), also while the voice is silent
        for (NSDictionary *r in self.side.rows) {
            NSString *k = r[@"key"]; float lv = -120; BOOL tapped = NO;
            if ([k isEqual:@"voice"]) lv = alive ? DB(mm->out_pk) : -120;
            else if ([k isEqual:@"setup"]) lv = ns - mm->mix_t < 400000000ull ? DB(mm->mix_pk) : -120;   // the voice and the apps sent to it
            else for (int i = 0; i < MM_ENTRIES; i++) {
                const mm_entry *e = &mm->e[i];
                if (ns - e->t > 400000000ull || strcmp(e->bundle, k.UTF8String)) continue;
                lv = fmaxf(lv, DB(e->pk)); tapped = YES;
                if (!voice && [k isEqual:self.target]) {
                    outDb = fmaxf(outDb, DB(e->pk)); cgr = fmaxf(cgr, e->comp_gr); tgr = fmaxf(tgr, e->tube_gr);
                    for (int b = 0; b < MM_BANDS; b++) { if (fabsf(e->eq_dyn[b]) > fabsf(dyn[b])) dyn[b] = e->eq_dyn[b]; lvl[b] = fmaxf(lvl[b], e->eq_lvl[b]); }
                }
            }
            if (![k isEqual:@"voice"] && ![k isEqual:@"setup"] && !tapped) {
                if ([r[@"playing"] boolValue] && listen.count < MM_PEEKS) [listen addObject:k];
                for (int i = 0; i < MM_PEEKS; i++) {
                    const mm_peek *pe = &mm->peek[i];
                    if (ns - pe->t < 400000000ull && !strcmp(pe->bundle, k.UTF8String)) {
                        lv = fmaxf(lv, DB(pe->pk));
                        if (!voice && [k isEqual:self.target]) outDb = fmaxf(outDb, DB(pe->pk));   // its page's OUTPUT meter too
                    }
                }
            }
            float old = self.side.levels[k] ? self.side.levels[k].floatValue : -120;
            if (fabsf(fmaxf(old, -60) - fmaxf(lv, -60)) > 1.5f) { self.side.levels[k] = @(lv); sideDirty = YES; }
        }
        mona_meters *mw = mm_open_ui();
        if (mw) for (int i = 0; i < MM_PEEKS; i++) {
            const char *b = i < (int)listen.count ? listen[i].UTF8String : "";
            if (strcmp(mw->peek_want[i], b)) snprintf(mw->peek_want[i], sizeof mw->peek_want[i], "%s", b);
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
    if (gDemoSignal && !voice) [self demoSpectrum];                // tests: an app page's analyser shows the same made-up moment
    BOOL dynMoved = NO;                                            // dynamic EQ bands moving right now
    for (int b = 0; b < MM_BANDS; b++) if (fabsf(dyn[b] - _eqDyn[b]) > 0.05f) { _eqDyn[b] = dyn[b]; dynMoved = YES; }
    if (dynMoved) [self.eq setNeedsDisplay:YES];
    if (gDemoSignal) for (int b = 0; b < MM_BANDS; b++) if ([self P]->eq_range[b] != 0) lvl[b] = [self P]->eq_thr[b] + 4;   // tests: a band just over its threshold
    memcpy(_eqLvl, lvl, sizeof lvl);
    {
        int sb = self.eq.sel; MKKnob *th = self.bandKnobs.count > 4 ? self.bandKnobs[4] : nil;
        th.live = sb >= 0 && sb < MM_BANDS && !th.hidden && lvl[sb] > -119 ? lvl[sb] : NAN;
    }
    self.inMeter.value = voice ? inDb : -120; self.outMeter.value = outDb;
    if (!self.setupView.hidden) self.bigIn.value = inDb;
    {
        double tnow = CACurrentMediaTime();
        _inVal = Readout(&_inHold, inDb, voice, tnow); _outVal = Readout(&_outHold, outDb, YES, tnow);
        [self showReadouts];
    }
    self.compGR.value = cgr; self.dsGR.value = dgr;
    self.gateOpen.on = [self P]->gate_on > 0.5f && gate > 0.5f && inDb > -90;
    {   // the gate's threshold knob shows the input level live (what the gate hears, after gain): blue below the threshold, warm past it = open
        MKKnob *gt = self.gateKnobs.firstObject;
        float gl = gDemoSignal ? [self P]->gate_thr + 6 : inDb;           // tests: the voice just over the threshold
        gt.live = voice && [self P]->gate_on > 0.5f && gl > -119 ? fmaxf(gl, KeyInfo(@"gate.thr")->min) : NAN;
    }
    {   // compressor display: voice has the detector level; an app only its output, so its input is worked back
        chain_params *cp = [self P];
        float mk = cp->comp_on > 0.5f ? cp->comp_makeup : 0, cIn, cOut; BOOL cLive;
        if (voice) { cIn = cin; cOut = cin - cgr + mk; cLive = mm && ns - mm->t < 400000000ull && cin > -119; }
        else { cOut = outDb; cIn = outDb + cgr - mk; cLive = outDb > -119; }
        [self.transfer feedIn:cIn out:cOut gr:cgr live:cLive];
    }
    self.vu.target = ![self vuPowered] ? (self.vu.mode == 0 ? 0 : -40)                    // off: the needle rests
                   : self.vu.mode == 0 ? tgr : (outDb > -90 ? outDb + 15 : -40);       // 0 VU ≈ -15 dBFS peak
    static double lastStep;
    double dt = lastStep > 0 ? fmin(fmax(now - lastStep, 1 / 240.0), 0.05) : 1 / 60.0; lastStep = now;
    [self.vu step:dt];
    static double lastSpec;                                        // the spectrum keeps its 60 Hz smoothing
    if (!gDemoSignal && mm && now - lastSpec >= 1 / 62.0) { lastSpec = now; [self spectrum:mm voice:voice]; }
}
- (void)demoSpectrum {
    if (gSynthSpec) return;                                             // tests: a voice spectrum before and after the high-pass, as the analyser shows it
    for (int pass = 0; pass < 2; pass++) for (int i = 0; i < 256; i++) {
        double f = SpecF((i + 0.5) / 256.0);
        double db = -40 - 2.2 * fabs(log2(f / 900));                                   // broad body of the voice
        double hp = pass ? 55 : 110;                                                   // pre: only the mic's own roll-off
        if (f < hp) db -= 22 * log2(hp / f);                                           // high-pass below ~100 Hz
        if (f < 2500) db += 5 * cos(2 * M_PI * f / 140) * (1 - f / 2500);              // harmonics of a ~140 Hz voice
        db += 4 * exp(-pow(log2(f / 3200), 2) * 6);                                    // presence
        if (f > 7000) db -= 14 * log2(f / 7000);                                       // top end falls away
        db += 1.5 * sin(i * 1.7) * sin(i * 0.31);                                      // a little roughness
        if (pass) _pre[i] = (float)(db + 1.5); else { _spec[i] = (float)db; _hold[i] = (float)(db + 4 + 2 * sin(i * 0.9)); }
        if (!pass) _ext[i] = (float)(-46 - 3 * fabs(log2(f / 2200)) + 3 * sin(i * 0.37));   // e.g. music under the voice
    }
    [self.eq setNeedsDisplay:YES];
}
// One analyser spectrum (256 log bins, 20 Hz – 20 kHz) of the last n samples of a ring, into out (dB), smoothed.
- (void)fft:(const float *)ring w:(uint32_t)w rate:(float)rate into:(float *)out hold:(BOOL)hold {
    static float buf[8192], re[4096], im[4096], mag[4096];
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    NSInteger speed = [d integerForKey:@"eqSpeed"];
    int n = (int)[d integerForKey:@"eqRes"]; if (n != 1024 && n != 2048 && n != 8192) n = 4096;
    int lg = (int)log2(n);
    if (_winLen != n) { vDSP_hann_window(_winN, (vDSP_Length)n, vDSP_HANN_NORM); _winLen = n; }
    float tilt = [d objectForKey:@"eqTilt"] ? [d floatForKey:@"eqTilt"] : 4.5f;
    for (int i = 0; i < n; i++) buf[i] = ring[(w - (uint32_t)n + (uint32_t)i) % MM_RING] * _winN[i];
    DSPSplitComplex sc = {re, im};
    vDSP_ctoz((const DSPComplex *)buf, 2, &sc, 1, (vDSP_Length)(n / 2));
    vDSP_fft_zrip(_fft, &sc, 1, (vDSP_Length)lg, FFT_FORWARD);
    vDSP_zvmags(&sc, 1, mag, 1, (vDSP_Length)(n / 2));
    float norm = 20 * log10f(n / 2.0f);
    float up = speed == 1 ? 0.25f : speed == 2 ? 0.4f : 0.6f, down = speed == 1 ? 0.3f : speed == 2 ? 0.55f : 0.9f;
    double tnow = CACurrentMediaTime();
    for (int i = 0; i < 256; i++) {
        double f0 = SpecF(i / 256.0), f1 = SpecF((i + 1) / 256.0);
        double p0 = f0 / rate * n, p1 = f1 / rate * n, ny = n / 2.0 - 1;
        float m = 0;
        if (p0 >= ny) m = 0;                                             // above Nyquist: nothing there
        else if (floor(p1) > ceil(p0)) {                                 // the point covers whole bins: the loudest of them
            for (int b = MAX(1, (int)ceil(p0)); b <= (int)floor(p1) && b < n / 2; b++) m = fmaxf(m, mag[b]);
        } else {                                                         // narrower than a bin (the lows): in between two bins, on a dB scale
            double pc = fmin(fmax(sqrt(p0 * p1), 1), ny);
            int b = (int)floor(pc); double u = pc - b;
            float la = log10f(mag[b] + 1e-12f), lb = log10f(mag[MIN(b + 1, n / 2 - 1)] + 1e-12f);
            m = powf(10, (float)(la + (lb - la) * u));
        }
        float db = 10 * log10f(m + 1e-12f) - norm + tilt * log2f((float)(sqrt(f0 * f1) / 1000));   // tilt around 1 kHz
        out[i] = db > out[i] ? out[i] + up * (db - out[i]) : self.freezeMax ? out[i] : fmaxf(db, out[i] - down);
        if (hold) {                                                      // peak hold: 2 s, then falls slowly
            if (out[i] >= _hold[i]) { _hold[i] = out[i]; _holdT[i] = (float)fmod(tnow, 100000); }
            else if (fmod(tnow, 100000) - _holdT[i] > 2) _hold[i] -= 0.15f;
        }
    }
}
// tests: a made-up voice (140 Hz harmonics, a 30 Hz rumble, soft noise) through the real analyser path, into out
- (void)fftSynth:(float *)out {
    static float ring[MM_RING]; uint32_t w = 0; unsigned seed = 7;
    for (int i = 0; i < 256; i++) out[i] = -120;
    for (int frame = 0; frame < 30; frame++) {
        for (int k = 0; k < 1600; k++, w++) {
            double t = w / 48000.0, v = 0.02 * sin(2 * M_PI * 30 * t);
            for (int h = 1; h <= 40; h++) v += 0.08 / h * sin(2 * M_PI * 140 * h * t + h);
            seed = seed * 1103515245u + 12345u; v += 0.004 * ((seed >> 8 & 0xffff) / 32768.0 - 1);
            ring[w % MM_RING] = (float)v;
        }
        [self fft:ring w:w rate:48000 into:out hold:NO];
    }
}
- (void)decay:(float *)a { if (self.freezeMax) return; for (int i = 0; i < 256; i++) a[i] = fmaxf(a[i] - 1.2f, -120); }
- (void)spectrum:(const mona_meters *)mm voice:(BOOL)voice {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    NSInteger src = [d integerForKey:@"eqRTA"];
    if (self.eq.freeze || self.eq.grabbing) return;                      // Freeze held, or grabbing a peak: hold still
    uint64_t ns = mm_now();
    BOOL post = src == 0 || src == 3, pre = src == 1 || src == 3;
    const float *ring = NULL, *rpre = NULL; uint32_t w = 0; float rate = 48000;
    if (voice) {
        if (ns - mm->t < 400000000ull) { ring = mm->ring; rpre = mm->ring_pre; w = atomic_load_explicit(&((mona_meters *)mm)->ring_w, memory_order_acquire); rate = mm->rate > 0 ? mm->rate : 48000; }
    } else {
        const mm_tap *t = &mm->tap[0];
        if (!strcmp(t->bundle, self.target.UTF8String) && ns - t->t < 400000000ull) { ring = t->ring; rpre = t->pre; w = atomic_load_explicit(&((mm_tap *)t)->w, memory_order_acquire); rate = t->rate > 0 ? t->rate : 48000; }
    }
    if (ring && post) [self fft:ring w:w rate:rate into:_spec hold:YES]; else [self decay:_spec];
    if (rpre && pre) [self fft:rpre w:w rate:rate into:_pre hold:!post]; else [self decay:_pre];
    if (self.eq.showExt) {                                               // the external spectrum: voice, or the app in tap 1
        NSString *ext = [d stringForKey:@"eqExt"];
        if ([ext isEqual:@"voice"]) {
            if (ns - mm->t < 400000000ull) [self fft:mm->ring w:atomic_load_explicit(&((mona_meters *)mm)->ring_w, memory_order_acquire) rate:mm->rate > 0 ? mm->rate : 48000 into:_ext hold:NO]; else [self decay:_ext];
        } else {
            const mm_tap *t = &mm->tap[1];
            if (ext.length && !strcmp(t->bundle, ext.UTF8String) && ns - t->t < 400000000ull) [self fft:t->ring w:atomic_load_explicit(&((mm_tap *)t)->w, memory_order_acquire) rate:t->rate > 0 ? t->rate : 48000 into:_ext hold:NO];
            else [self decay:_ext];
        }
    }
    [self matchFeed];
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
        const char *eqv = getenv("MONA_SNAPSHOT_EQ");          // tests: EQ display options for a picture, e.g. "piano,pre,ext,hover=4,pick=2+4"
        if (eqv) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            MKEQ *q = gSettings.eq; NSString *o = [NSString stringWithUTF8String:eqv];
            for (NSString *f in [o componentsSeparatedByString:@","]) {
                if ([f hasPrefix:@"chaindrag="]) {                  // chaindrag=IDX@X:Y: a chain chip held and carried there
                    int ix = 0; double x = 0, y = 0;
                    if (sscanf(f.UTF8String, "chaindrag=%d@%lf:%lf", &ix, &x, &y) == 3) [gSettings.chain testDrag:ix to:NSMakePoint(x, y)];
                }
                else if ([f isEqual:@"piano"]) q.piano = YES;
                else if ([f isEqual:@"pre"]) q.showPre = YES;
                else if ([f isEqual:@"fft"]) { gSynthSpec = YES; [gSettings fftSynth:q.spec]; if (q.pre) memcpy(q.pre, q.spec, 256 * sizeof(float)); }   // the real analyser path, not the drawn demo
                else if ([f isEqual:@"ext"]) { q.showExt = YES; q.extName = @"Spotify"; q.collide = YES; }
                else if ([f hasPrefix:@"pick="]) {
                    NSMutableIndexSet *s2 = [NSMutableIndexSet indexSet];
                    for (NSString *n in [[f substringFromIndex:5] componentsSeparatedByString:@"+"]) [s2 addIndex:(NSUInteger)(n.intValue - 1)];
                    [q selectSet:s2];
                } else if ([f hasPrefix:@"create="]) {                   // create=0.4 → a double-click on the curve at that width, then the mouse stays
                    NSRect pl = q.plot; double x = pl.origin.x + pl.size.width * [f substringFromIndex:7].doubleValue;
                    NSPoint v = NSMakePoint(x, [q yOf:[q curveAt:[q hzOf:x]]]);
                    NSEvent *(^me)(NSEventType, NSInteger) = ^NSEvent *(NSEventType t, NSInteger n) {
                        return [NSEvent mouseEventWithType:t location:[q convertPoint:v toView:nil] modifierFlags:0 timestamp:0 windowNumber:q.window.windowNumber context:nil eventNumber:0 clickCount:n pressure:1];
                    };
                    [q mouseDown:me(NSEventTypeLeftMouseDown, 1)]; [q mouseUp:me(NSEventTypeLeftMouseUp, 1)];
                    [q mouseDown:me(NSEventTypeLeftMouseDown, 2)]; [q mouseUp:me(NSEventTypeLeftMouseUp, 2)];
                    [q mouseMoved:me(NSEventTypeMouseMoved, 0)];
                } else if ([f isEqual:@"strip"]) {                        // strip → click the shape button of the box on show
                    [q display]; NSRect r = [q boxButton:1]; NSPoint v = NSMakePoint(NSMidX(r), NSMidY(r));
                    NSEvent *(^me)(NSEventType) = ^NSEvent *(NSEventType t) {
                        return [NSEvent mouseEventWithType:t location:[q convertPoint:v toView:nil] modifierFlags:0 timestamp:0 windowNumber:q.window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1];
                    };
                    [q mouseDown:me(NSEventTypeLeftMouseDown)]; [q mouseUp:me(NSEventTypeLeftMouseUp)]; [q mouseMoved:me(NSEventTypeMouseMoved)];
                } else if ([f isEqual:@"solo"]) {                         // solo → hold the S of the box on show
                    [q display]; NSRect r = [q boxButton:2]; NSPoint v = NSMakePoint(NSMidX(r), NSMidY(r));
                    [q mouseDown:[NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:[q convertPoint:v toView:nil] modifierFlags:0 timestamp:0 windowNumber:q.window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1]];
                } else if ([f hasPrefix:@"mouse="]) {                     // mouse=0.3:0.7 → a mouse over that spot of the display (fractions)
                    NSArray *xy = [[f substringFromIndex:6] componentsSeparatedByString:@":"]; NSRect pl = q.plot;
                    NSPoint v = NSMakePoint(pl.origin.x + pl.size.width * [xy.firstObject doubleValue], pl.origin.y + pl.size.height * [xy.lastObject doubleValue]);
                    [q mouseMoved:[NSEvent mouseEventWithType:NSEventTypeMouseMoved location:[q convertPoint:v toView:nil] modifierFlags:0 timestamp:0
                                                 windowNumber:q.window.windowNumber context:nil eventNumber:0 clickCount:0 pressure:0]];
                } else if ([f hasPrefix:@"hover="]) {
                    int b = [f substringFromIndex:6].intValue - 1;
                    NSPoint v = [q node:b p:[gSettings P]];
                    [q mouseMoved:[NSEvent mouseEventWithType:NSEventTypeMouseMoved location:[q convertPoint:v toView:nil] modifierFlags:0 timestamp:0
                                                 windowNumber:q.window.windowNumber context:nil eventNumber:0 clickCount:0 pressure:0]];
                }
            }
            [gSettings placePop]; [q setNeedsDisplay:YES];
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
