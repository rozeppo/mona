// scope.m - XY oscilloscope window: left channel drives X, right channel drives Y.
// Runs in the menu bar process and only reads an input pair of the source device,
// so it never touches the audio path that feeds the Mona microphone.
#import <AppKit/AppKit.h>
#import <CoreAudio/CoreAudio.h>
#import <CoreAudio/CATapDescription.h>
#import <CoreAudio/AudioHardwareTapping.h>
#include <stdatomic.h>
#include "mona.h"

#define RING (1u << 16)                 // stereo frames, power of two

static float gRing[RING][2];
static _Atomic uint32_t gW;             // write position; the IOProc overwrites the ring, the view keeps its own read position
static _Atomic int gChL = 0, gChR = 1;  // 0-based channel indexes across the device's input buffers

static OSStatus ScopeIO(AudioObjectID dev, const AudioTimeStamp *now, const AudioBufferList *in, const AudioTimeStamp *inT,
                        AudioBufferList *out, const AudioTimeStamp *outT, void *ctx) {
    (void)dev; (void)now; (void)inT; (void)out; (void)outT; (void)ctx;
    if (!in || !in->mNumberBuffers) return 0;
    int want[2] = { atomic_load(&gChL), atomic_load(&gChR) };
    const float *src[2] = { NULL, NULL }; UInt32 stride[2] = { 1, 1 }, frames = 0;
    UInt32 base = 0;
    for (UInt32 b = 0; b < in->mNumberBuffers; b++) {
        UInt32 nch = in->mBuffers[b].mNumberChannels; if (!nch) continue;
        UInt32 fr = in->mBuffers[b].mDataByteSize / (4 * nch);
        for (int k = 0; k < 2; k++)
            if (want[k] >= (int)base && want[k] < (int)(base + nch)) {
                src[k] = (const float *)in->mBuffers[b].mData + (want[k] - base); stride[k] = nch; frames = fr;
            }
        base += nch;
    }
    if (!src[0] || !src[1]) return 0;
    uint32_t w = atomic_load_explicit(&gW, memory_order_relaxed);
    for (UInt32 i = 0; i < frames; i++, w++) {
        gRing[w & (RING - 1)][0] = src[0][i * stride[0]];
        gRing[w & (RING - 1)][1] = src[1][i * stride[1]];
    }
    atomic_store_explicit(&gW, w, memory_order_release);
    return 0;
}

static NSString *SL(NSString *ru, NSString *en) {
    NSString *lang = [NSLocale preferredLanguages].firstObject ?: @"en";
    for (NSString *p in @[@"ru", @"uk", @"be", @"kk"]) if ([lang hasPrefix:p]) return ru;
    return en;
}

// ------------------------------------------------------------------ view

@interface MonaScopeView : NSView
@property (assign) float zoom;
@property (assign) BOOL autoGain;
@property (assign) int phosphor;    // 0 = green (P31), 1 = blue (P11-like: thinner glow, dim blue-grey tube face)
@end

// CRT model with the default look of osci-render's visualiser (v2.7, the open-source
// renderer behind sosci), itself grown from Neil Thapen's dood.al/oscilloscope:
//  * audio is upsampled x6 with a Lanczos kernel, then drawn as a thin Gaussian beam
//    (sigma 0.0016 of the screen) that deposits the same energy per unit of time:
//    slow beam = bright, fast sweep = faint; a hot core clips to white;
//  * "afterglow" fade: bright light decays ~71 % per frame, faint light only ~6 %;
//  * tight glow (sigma 2/512 of the screen) and wide scatter (sigma 5.7/128), gain 1.49;
//  * tone curve 1 - exp(-0.18 light), white mix 0.3 + s^3 * 0.5, beam hue 125 degrees;
//  * black screen (no ambient light); the graticule dims the beam to 10 %.
// Runs on the CPU in a square buffer of S x S pixels.

#define SMAX 720
#define UP 6                 // upsampling ratio
#define LA 4                 // Lanczos half-width (input samples)

@implementation MonaScopeView {
    int _S, _T, _B;                   // line buffer side, tight glow side (S/2), scatter side (128)
    float *_line, *_scrG, *_scrR;     // S*S
    float *_tight, *_tmpT, *_big, *_tmpB;
    uint8_t *_rgba;
    float _sig, _tab[8][16]; int _rad;// Gaussian stamp: sigma (px), 8 sub-pixel phases, radius
    float _lz[UP][2 * LA];            // Lanczos weights per output phase
    uint32_t _pos;                    // next input sample to upsample (ring index)
    float _qx, _qy; BOOL _haveQ;      // last upsampled point
    float _env, _gain;
}
- (BOOL)isOpaque { return YES; }
- (void)dealloc { free(_line); free(_scrG); free(_scrR); free(_tight); free(_tmpT); free(_big); free(_tmpB); free(_rgba); }

static uint32_t hash2(int x, int y, int o) { uint32_t h = (uint32_t)(x * 374761393 + y * 668265263 + o * 2147483647u); h = (h ^ (h >> 13)) * 1274126177u; return h ^ (h >> 16); }
static float vnoise(float x, float y, int o, int per) {
    int ix = (int)floorf(x), iy = (int)floorf(y); float fx = x - ix, fy = y - iy;
    fx = fx * fx * (3 - 2 * fx); fy = fy * fy * (3 - 2 * fy);
    #define V(a, b) ((hash2(((a) % per + per) % per, ((b) % per + per) % per, o) & 0xffff) / 65535.0f)
    float v = V(ix, iy) * (1 - fx) * (1 - fy) + V(ix + 1, iy) * fx * (1 - fy) + V(ix, iy + 1) * (1 - fx) * fy + V(ix + 1, iy + 1) * fx * fy;
    #undef V
    return v;
}

// Cloudy phosphor texture (mean 0.52, sd ~0.06, a few dust specks) and the graticule mask.
- (void)buildScreen {
    int S = _S; size_t N = (size_t)S * S;
    double sum = 0, sq = 0;
    for (int y = 0; y < S; y++) for (int x = 0; x < S; x++) {
        float u = (float)x / S, v = (float)y / S, n = 0, amp = 1, tot = 0;
        for (int o = 0; o < 6; o++) { int f = 3 << o; n += amp * vnoise(u * f, v * f, o, f); tot += amp; amp *= 0.55f; }
        n /= tot; _scrG[(size_t)y * S + x] = n; sum += n; sq += n * n;
    }
    float mean = sum / N, sd = sqrtf(fmaxf(sq / N - mean * mean, 1e-6f));
    for (size_t i = 0; i < N; i++) _scrG[i] = 0.52f + (_scrG[i] - mean) / sd * 0.058f;
    for (int k = 0; k < 14; k++) {                                       // dust specks
        uint32_t h = hash2(k, 7, 99); float cx = (h & 1023) / 1023.0f * S, cy = ((h >> 10) & 1023) / 1023.0f * S;
        float r = S / 512.0f * (1.0f + (h >> 20 & 3) * 0.5f), ang = (h >> 24) / 255.0f * 3.14159f;
        for (int y = (int)(cy - 4 * r); y <= (int)(cy + 4 * r); y++) for (int x = (int)(cx - 4 * r); x <= (int)(cx + 4 * r); x++) {
            if (x < 0 || y < 0 || x >= S || y >= S) continue;
            float dx = x - cx, dy = y - cy, a = dx * cosf(ang) + dy * sinf(ang), b = -dx * sinf(ang) + dy * cosf(ang);
            float d = (a * a) / (4 * r * r) + (b * b) / (r * r * 0.6f);
            if (d < 1) _scrG[(size_t)y * S + x] = fmaxf(_scrG[(size_t)y * S + x], 0.78f - 0.2f * d);
        }
    }
    memcpy(_scrR, _scrG, N * sizeof(float));
    // graticule, drawn on a 512 grid like the reference: 10x10 divisions of 45, origin 31
    float k = S / 512.0f, lw = fmaxf(1.0f, 1.5f * k);
    #define HLINE(x0, x1, yy) for (int y = (int)((yy) * k); y < (int)((yy) * k + lw); y++) for (int x = (int)((x0) * k); x <= (int)((x1) * k); x++) \
        if (x >= 0 && y >= 0 && x < S && y < S) _scrR[(size_t)y * S + x] = 0.01f;
    #define VLINE(xx, y0, y1) for (int x = (int)((xx) * k); x < (int)((xx) * k + lw); x++) for (int y = (int)((y0) * k); y <= (int)((y1) * k); y++) \
        if (x >= 0 && y >= 0 && x < S && y < S) _scrR[(size_t)y * S + x] = 0.01f;
    const float st = 45, o = 31;
    for (int i = 0; i <= 10; i++) {
        float s0 = o + i * st;
        HLINE(o, o + 10 * st, s0); VLINE(s0, o, o + 10 * st);
        if (i && i != 10) for (int j = 0; j <= 50; j++) {
            float t = o + j * st / 5, lo = i == 5 ? 5 : 2, hi = i == 5 ? 4 : 1;
            VLINE(t, s0 - lo, s0 + hi); HLINE(s0 - lo, s0 + hi, t);
        }
    }
    for (int j = 0; j <= 50; j++) { if (j % 5 == 0) continue; float t = o + j * st / 5; HLINE(t - 2, t + 2, o + 2.5f * st); HLINE(t - 2, t + 2, o + 7.5f * st); }
    #undef HLINE
    #undef VLINE
}

- (void)ensureBuffers {
    CGFloat sc = self.window.backingScaleFactor ?: 2;
    int S = (int)(fmin(self.bounds.size.width, self.bounds.size.height) * sc);
    S = MIN(S, SMAX) & ~31;
    if (S < 64) return;
    if (_line && S == _S) return;
    free(_line); free(_scrG); free(_scrR); free(_tight); free(_tmpT); free(_big); free(_tmpB); free(_rgba);
    _S = S; _T = S / 2; _B = 128;
    size_t N = (size_t)S * S;
    _line = calloc(N, 4); _scrG = calloc(N, 4); _scrR = calloc(N, 4); _rgba = calloc(N, 4);
    _tight = calloc((size_t)_T * _T, 4); _tmpT = calloc((size_t)_T * _T, 4);
    _big = calloc((size_t)_B * _B, 4); _tmpB = calloc((size_t)_B * _B, 4);
    _sig = 0.0016f * S / 2.0f * 2.0f / 2.0f;          // focus 0.008 NDC / 5 = 0.0016 NDC -> px
    _sig = fmaxf(_sig, 0.45f);
    _rad = MIN(7, (int)ceilf(3 * _sig) + 1);
    for (int ph = 0; ph < 8; ph++) {
        float f = ph / 8.0f, tot = 0;
        for (int i = -_rad; i <= _rad; i++) { float d = i - f; tot += _tab[ph][i + _rad] = expf(-d * d / (2 * _sig * _sig)); }
        for (int i = 0; i <= 2 * _rad; i++) _tab[ph][i] /= tot;
    }
    for (int ph = 0; ph < UP; ph++) {                 // output at t = ph/UP between input k and k+1
        float t = (float)ph / UP, tot = 0;
        for (int j = 0; j < 2 * LA; j++) {
            float x = t - (j - LA + 1);               // taps k-LA+1 .. k+LA
            float w = fabsf(x) < 1e-6f ? 1.0f : (fabsf(x) >= LA ? 0.0f : LA * sinf(M_PI * x) * sinf(M_PI * x / LA) / (M_PI * M_PI * x * x));
            tot += _lz[ph][j] = w;
        }
        for (int j = 0; j < 2 * LA; j++) _lz[ph][j] /= tot;
    }
    memset(_line, 0, N * 4);
    [self buildScreen];
}

static inline void stamp(MonaScopeView *v, float *L, int S, float x, float y, float e) {
    int ix = (int)floorf(x), iy = (int)floorf(y), rad = v->_rad;
    if (ix < rad || iy < rad || ix >= S - rad - 1 || iy >= S - rad - 1) return;
    const float *tx = v->_tab[(int)((x - ix) * 8)], *ty = v->_tab[(int)((y - iy) * 8)];
    for (int j = -rad; j <= rad; j++) {
        float wy = ty[j + rad] * e; float *row = L + (size_t)(iy + j) * S + ix;
        for (int i = -rad; i <= rad; i++) row[i] += wy * tx[i + rad];
    }
}

// Gaussian blur of sigma (texels) by three box passes per axis, clamp to edge.
static void boxPass(float *src, float *dst, int n, int r, int stride, int step) {
    float inv = 1.0f / (2 * r + 1);
    for (int line = 0; line < n; line++) {
        float *s = src + (size_t)line * stride, *d = dst + (size_t)line * stride, acc = 0;
        #define AT(i) s[(size_t)MIN(MAX((i), 0), n - 1) * step]
        for (int i = -r; i <= r; i++) acc += AT(i);
        for (int i = 0; i < n; i++) { d[(size_t)i * step] = acc * inv; acc += AT(i + r + 1) - AT(i - r); }
        #undef AT
    }
}
static void gaussBlur(float *a, float *t, int n, float sigma) {
    int r = (int)lrintf((sqrtf(4 * sigma * sigma + 1) - 1) / 2);     // three boxes of width 2r+1 ~ sigma
    if (r < 1) r = 1;
    for (int k = 0; k < 3; k++) { boxPass(a, t, n, r, n, 1); memcpy(a, t, (size_t)n * n * 4); }
    for (int k = 0; k < 3; k++) { boxPass(a, t, n, r, 1, n); memcpy(a, t, (size_t)n * n * 4); }
}

static inline float bilin(const float *a, int n, float u, float v) {   // u,v in texels
    u = fminf(fmaxf(u - 0.5f, 0), n - 1.001f); v = fminf(fmaxf(v - 0.5f, 0), n - 1.001f);
    int x = (int)u, y = (int)v; float fx = u - x, fy = v - y;
    const float *p = a + y * n + x;
    return (p[0] * (1 - fx) + p[1] * fx) * (1 - fy) + (p[n] * (1 - fx) + p[n + 1] * fx) * fy;
}

- (void)step {
    [self ensureBuffers];
    if (!_line) return;
    int S = _S, T = _T, B = _B; size_t N = (size_t)S * S;
    uint32_t w = atomic_load_explicit(&gW, memory_order_acquire);
    if (w - _pos > 4096 + LA || w - _pos > RING / 2) { _pos = w - 4096; _haveQ = NO; }
    uint32_t end = w - LA;                                   // need LA future samples
    uint32_t n = (int32_t)(end - _pos) > 0 ? end - _pos : 0;

    // afterglow fade (per frame, scaled to the amount of audio in this frame)
    const float fadeAmount = fminf(1.0f, 0.4f * powf(0.5f, 0.5f - 1.33f) * fmaxf(n, 1) / 800.0f);
    const float minFade = 0.085f;
    for (size_t i = 0; i < N; i++) {
        float lum = _line[i];
        if (lum < 1e-4f) { _line[i] = 0; continue; }
        float f = fadeAmount * ((1 - minFade) * tanhf(fminf(lum / 1.5f, 10.0f)) + minFade);
        _line[i] = lum * (1 - f);
    }

    if (n) {
        float pk = 0;
        for (uint32_t i = 0; i < n; i++) { float *f = gRing[(_pos + i) & (RING - 1)]; pk = fmaxf(pk, fmaxf(fabsf(f[0]), fabsf(f[1]))); }
        _env = fmaxf(pk, _env * 0.996f);
        float target = fminf(0.9f / fmaxf(_env, 0.002f), 300.0f);
        if (_gain <= 0) _gain = target;
        _gain += (target - _gain) * (target < _gain ? 0.25f : 0.04f);
        float g = self.autoGain ? _gain : 1.0f;
        float c = S / 2.0f, k = c * (450.0f / 512.0f) * self.zoom * g, lim = S * 0.49f;
        // energy per upsampled segment: 0.015 * intensity (0.05 * 41000/48000) / focus (0.008)
        // = 0.080, times the Gaussian's area sigma*sqrt(2 pi) (sigma 0.0016 NDC), in px^2
        const float eSeg = 0.015f * (0.05f * 41000.0f / 48000.0f) / 0.008f * 0.0016f * 2.5066f * c * c;
        const float maxSpace = 0.8f * _sig;
        uint32_t total = n * UP, idx = 0;
        for (uint32_t i = 0; i < n; i++) {
            uint32_t base = _pos + i;
            for (int ph = 0; ph < UP; ph++, idx++) {
                float sx = 0, sy = 0;
                for (int j = 0; j < 2 * LA; j++) { float *f = gRing[(base - LA + 1 + j) & (RING - 1)]; sx += _lz[ph][j] * f[0]; sy += _lz[ph][j] * f[1]; }
                float x = c + fmaxf(-lim, fminf(lim, sx * k)), y = c + fmaxf(-lim, fminf(lim, sy * k));
                if (_haveQ) {
                    float fadeRamp = (1 - fadeAmount) + fadeAmount * (float)idx / total;   // older light already faded a little
                    float dx = x - _qx, dy = y - _qy, len = sqrtf(dx * dx + dy * dy);
                    int m = (int)fminf(ceilf(len / maxSpace), 24); if (m < 1) m = 1;
                    float e = eSeg * fadeRamp / m;
                    for (int q = 0; q < m; q++) { float t = (q + 0.5f) / m; stamp(self, _line, S, _qx + dx * t, _qy + dy * t, e); }
                }
                _qx = x; _qy = y; _haveQ = YES;
            }
        }
        _pos = end;
    }

    // tight glow: line at half size, Gaussian sigma 2.02/512 of the screen
    for (int y = 0; y < T; y++) for (int x = 0; x < T; x++) {
        const float *p = _line + (size_t)(y * 2) * S + x * 2;
        _tight[y * T + x] = 0.25f * (p[0] + p[1] + p[S] + p[S + 1]);
    }
    gaussBlur(_tight, _tmpT, T, 2.02f / 512.0f * T);
    // wide scatter: the tight glow at 128 x 128, sigma 5.66/128
    for (int y = 0; y < B; y++) for (int x = 0; x < B; x++) _big[y * B + x] = bilin(_tight, T, (x + 0.5f) * T / B, (y + 0.5f) * T / B);
    gaussBlur(_big, _tmpB, B, 5.66f);

    // composite + tone map (osci-render output shader, ambient 0, line saturation 1)
    const BOOL blue = self.phosphor == 1;
    // Both phosphors share the thin-line look (faint glow, no graticule, dim face); only the hue differs.
    const float glow = 1.75f * powf(0.9f, 1.5f) * 0.3f, ex = 0.18f;
    // beam colour = HSV(hue, 1, 1): green 125 deg -> (0, 1, 0.083); blue 212 deg -> (0, 0.467, 1)
    const float bc0 = 0, bc1 = blue ? 0.467f : 1.0f, bc2 = blue ? 1.0f : 5.0f / 60.0f;
    const float amb = 1.0f;                                        // dim tube face light
    float ts = (float)T / S, bs = (float)B / S;
    for (int y = 0; y < S; y++) {
        const float *L = _line + (size_t)y * S, *G = _scrG + (size_t)y * S, *Rr = _scrR + (size_t)y * S;
        uint8_t *o = _rgba + (size_t)y * S * 4;
        float tv = (y + 0.5f) * ts, bv = (y + 0.5f) * bs;
        for (int x = 0; x < S; x++) {
            float gg = G[x], rr = Rr[x];
            float tg = bilin(_tight, T, (x + 0.5f) * ts, tv), sc = bilin(_big, B, (x + 0.5f) * bs, bv);
            float bloom = glow * ((0.25f * rr + 0.75f * gg) * tg + sc * 0.3f * (2.0f + gg + 0.5f * rr));
            rr = gg;                                                 // no graticule
            float screenLuma = fminf(fmaxf(gg, 0.1f), 1.0f), screenFactor = fminf(fmaxf(rr * 4, 0.1f), 1.0f);
            float light = screenFactor * screenLuma * L[x] + bloom;
            float t0 = 1.0f - expf(-ex * light * bc0), t1 = 1.0f - expf(-ex * light * bc1), t2 = 1.0f - expf(-ex * light * bc2);
            float sMax = fmaxf(t0, fmaxf(t1, t2)), wm = fminf(0.15f + sMax * sMax * sMax * 0.5f, 1.0f);
            float inv = sMax > 1e-6f ? 1.0f / sMax : 0;
            float r = ((1 - wm) * t0 * inv + wm) * sMax, gC = ((1 - wm) * t1 * inv + wm) * sMax, bC = ((1 - wm) * t2 * inv + wm) * sMax;
            if (amb > 0) {                                           // dim blue-grey face, darker towards the rim
                float dx = (x + 0.5f) / S - 0.5f, dy = (y + 0.5f) / S - 0.5f, v = fmaxf(0, 1 - 2.2f * (dx * dx + dy * dy));
                float a = amb * v * (0.75f + 0.5f * gg);
                if (blue) { r += 0.020f * a; gC += 0.028f * a; bC += 0.040f * a; }
                else      { r += 0.020f * a; gC += 0.040f * a; bC += 0.028f * a; }
            }
            o[x * 4 + 0] = (uint8_t)(255 * fminf(1, r));
            o[x * 4 + 1] = (uint8_t)(255 * fminf(1, gC));
            o[x * 4 + 2] = (uint8_t)(255 * fminf(1, bC));
            o[x * 4 + 3] = 255;
        }
    }
    [self setNeedsDisplay:YES];
}

- (BOOL)mouseDownCanMoveWindow { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { (void)e; return YES; }
- (void)mouseDown:(NSEvent *)e {
    if (e.clickCount == 2 && (e.modifierFlags & NSEventModifierFlagOption))   // ⌥ double click: panels on/off
        [NSApp sendAction:@selector(toggleBare:) to:nil from:self];
    else if (e.clickCount == 2) [self.window toggleFullScreen:nil];   // double click: full screen and back
    else [self.window performWindowDragWithEvent:e];
}

- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    CGContextRef c = NSGraphicsContext.currentContext.CGContext;
    NSRect b = self.bounds;
    CGContextSetRGBFillColor(c, 0, 0, 0, 1);
    CGContextFillRect(c, b);
    if (!_rgba) return;
    CGFloat side = fmin(b.size.width, b.size.height);
    CGRect sq = CGRectMake(NSMidX(b) - side / 2, NSMidY(b) - side / 2, side, side);
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGDataProviderRef dp = CGDataProviderCreateWithData(NULL, _rgba, (size_t)_S * _S * 4, NULL);
    CGImageRef img = CGImageCreate(_S, _S, 8, 32, (size_t)_S * 4, cs, (CGBitmapInfo)kCGImageAlphaNoneSkipLast, dp, NULL, false, kCGRenderingIntentDefault);
    CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
    CGContextSaveGState(c);
    CGContextTranslateCTM(c, 0, NSMaxY(sq) + NSMinY(sq)); CGContextScaleCTM(c, 1, -1);   // buffer row 0 = bottom
    CGContextDrawImage(c, sq, img);
    CGContextRestoreGState(c);
    CGImageRelease(img); CGDataProviderRelease(dp); CGColorSpaceRelease(cs);
}
@end

// ------------------------------------------------------------------ window controller

@interface MonaScope : NSObject <NSWindowDelegate>
@property (strong) NSWindow *window;
@property (strong) MonaScopeView *view;
@property (strong) NSPopUpButton *pairs;
@property (strong) NSView *bar;
@property (strong) NSMenuItem *bareItem;
@property (strong) NSButton *bareButton;
@property (assign) BOOL wasAccessory;
@property (strong) NSMenuItem *onTopItem;
@property (strong) NSTimer *timer;
@property (assign) AudioObjectID dev;
@property (assign) AudioDeviceIOProcID proc;
@property (copy) NSString *uid;
@property (assign) AudioObjectID tap, agg;
@property (strong) NSMutableArray<NSArray<NSNumber *> *> *apps;
@property (strong) NSArray<NSNumber *> *curObjs;   // process objects per app, index = -100 - tag
@end

static UInt32 propU32(AudioObjectID o, AudioObjectPropertySelector sel) {
    AudioObjectPropertyAddress a = {sel, kAudioObjectPropertyScopeGlobal, 0}; UInt32 v = 0, z = 4;
    return AudioObjectGetPropertyData(o, &a, 0, NULL, &z, &v) ? 0 : v;
}

// Running apps that have a Core Audio process object, helpers folded into their main app.
// Each entry: @{ @"name", @"playing", @"objs" }. Playing apps first.
NSArray<NSDictionary *> *AudioApps(void) API_AVAILABLE(macos(14.2)) {
    AudioObjectPropertyAddress a = {kAudioHardwarePropertyProcessObjectList, kAudioObjectPropertyScopeGlobal, 0};
    UInt32 z = 0; if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &a, 0, NULL, &z) || !z) return @[];
    AudioObjectID *ids = malloc(z);
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, &z, ids)) { free(ids); return @[]; }
    NSMutableDictionary<NSString *, NSMutableDictionary *> *by = [NSMutableDictionary dictionary];
    pid_t me = getpid();
    for (UInt32 i = 0; i < z / sizeof *ids; i++) {
        AudioObjectID o = ids[i];
        pid_t pid = (pid_t)propU32(o, kAudioProcessPropertyPID);
        if (pid <= 0 || pid == me) continue;
        NSRunningApplication *ra = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
        AudioObjectPropertyAddress ba = {kAudioProcessPropertyBundleID, kAudioObjectPropertyScopeGlobal, 0};
        CFStringRef cb = NULL; UInt32 bz = sizeof cb;
        NSString *bid = AudioObjectGetPropertyData(o, &ba, 0, NULL, &bz, &cb) == noErr && cb ? (__bridge_transfer NSString *)cb : nil;
        if (!bid.length) bid = ra.bundleIdentifier;     // Chrome's audio helper has no NSRunningApplication
        if (!bid) continue;                                           // daemons, CLI tools
        if ([bid hasPrefix:@"com.github.mona"] || [bid hasPrefix:@"com.apple.audio"]) continue;
        NSRange h = [bid rangeOfString:@".helper" options:NSCaseInsensitiveSearch];
        NSString *key = h.location != NSNotFound ? [bid substringToIndex:h.location] : bid;
        NSRunningApplication *main = [NSRunningApplication runningApplicationsWithBundleIdentifier:key].firstObject ?: ra;
        if (main.activationPolicy != NSApplicationActivationPolicyRegular)          // e.g. com.google.Chrome.framework.AlertNotificationService
            for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications)
                if (app.activationPolicy == NSApplicationActivationPolicyRegular && app.bundleIdentifier.length > 8 &&
                    [bid hasPrefix:[app.bundleIdentifier stringByAppendingString:@"."]]) { main = app; key = app.bundleIdentifier; break; }
        if (main.activationPolicy != NSApplicationActivationPolicyRegular || !main.localizedName.length) continue;   // agents, extensions, system UI
        NSMutableDictionary *e = by[key];
        if (!e) by[key] = e = [@{ @"name": main.localizedName ?: key, @"bundle": key, @"playing": @NO, @"objs": [NSMutableArray array] } mutableCopy];
        [e[@"objs"] addObject:@(o)];
        if (propU32(o, kAudioProcessPropertyIsRunningOutput)) e[@"playing"] = @YES;
    }
    free(ids);
    return [by.allValues sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *x, NSDictionary *y) {
        if ([x[@"playing"] boolValue] != [y[@"playing"] boolValue]) return [x[@"playing"] boolValue] ? NSOrderedAscending : NSOrderedDescending;
        return [x[@"name"] localizedCaseInsensitiveCompare:y[@"name"]];
    }];
}

@implementation MonaScope

// While the window is open Mona is a regular app (Dock icon, ⌘Tab, menu bar), so the window
// can be found again after it goes behind others; on close it returns to the menu bar only.
- (void)setRegular:(BOOL)on {
    if (!self.wasAccessory) return;                     // "mona scope" is a regular app anyway
    extern bool mona_settings_visible(void);
    if (!on && mona_settings_visible()) return;         // the settings window still needs the Dock icon
    [NSApp setActivationPolicy:on ? NSApplicationActivationPolicyRegular : NSApplicationActivationPolicyAccessory];
    if (!on) return;
    NSMenu *bar = [NSMenu new];
    NSMenuItem *appItem = [bar addItemWithTitle:@"Mona" action:nil keyEquivalent:@""];
    NSMenu *am = [[NSMenu alloc] initWithTitle:@"Mona"];
    NSMenuItem *top = [am addItemWithTitle:SL(@"Поверх всех окон", @"Stay on top") action:@selector(toggleOnTop:) keyEquivalent:@"t"];
    top.target = self; top.state = self.onTop ? NSControlStateValueOn : NSControlStateValueOff;
    self.onTopItem = top;
    NSMenuItem *bare = [am addItemWithTitle:SL(@"Скрыть панели", @"Hide panels") action:@selector(toggleBare:) keyEquivalent:@"b"];
    bare.target = self; bare.state = self.bare ? NSControlStateValueOn : NSControlStateValueOff;
    self.bareItem = bare;
    NSMenuItem *fs = [am addItemWithTitle:SL(@"На весь экран", @"Full screen") action:@selector(toggleFullScreen:) keyEquivalent:@"f"];
    fs.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagControl;
    [am addItem:[NSMenuItem separatorItem]];
    NSMenuItem *mini = [am addItemWithTitle:SL(@"Свернуть", @"Minimize") action:@selector(performMiniaturize:) keyEquivalent:@"m"];
    (void)mini;
    [am addItemWithTitle:SL(@"Закрыть осциллограф", @"Close oscilloscope") action:@selector(performClose:) keyEquivalent:@"w"];
    appItem.submenu = am;
    NSApp.mainMenu = bar;
}

- (BOOL)onTop {                                         // on by default: the window must not get lost
    id v = [[NSUserDefaults standardUserDefaults] objectForKey:@"MonaScopeOnTop"];
    return v ? [v boolValue] : YES;
}
- (void)applyOnTop {
    BOOL fs = (self.window.styleMask & NSWindowStyleMaskFullScreen) != 0;
    self.window.level = (self.onTop && !fs) ? NSFloatingWindowLevel : NSNormalWindowLevel;   // a floating window cannot go full screen
    self.window.collectionBehavior = NSWindowCollectionBehaviorFullScreenPrimary |
                                     (self.onTop ? NSWindowCollectionBehaviorMoveToActiveSpace : 0);
    self.onTopItem.state = self.onTop ? NSControlStateValueOn : NSControlStateValueOff;
}
// Bare window: no bottom bar and no window buttons, just the tube (drag it anywhere to move).
- (BOOL)bare { return [[NSUserDefaults standardUserDefaults] boolForKey:@"MonaScopeBare"]; }
- (void)applyBare:(BOOL)resize {
    BOOL b = self.bare, fs = (self.window.styleMask & NSWindowStyleMaskFullScreen) != 0;
    self.bar.hidden = b;
    for (NSWindowButton k = NSWindowCloseButton; k <= NSWindowZoomButton; k++) [self.window standardWindowButton:k].hidden = b;
    NSRect cb = self.window.contentView.bounds;
    self.view.frame = NSMakeRect(0, b ? 0 : 40, cb.size.width, cb.size.height - (b ? 0 : 40));
    self.bareItem.state = b ? NSControlStateValueOn : NSControlStateValueOff;
    self.bareButton.alphaValue = b ? 0.45 : 1.0;
    self.bareButton.contentTintColor = b ? [NSColor colorWithWhite:0.6 alpha:1] : NSColor.secondaryLabelColor;
    self.bareItem.title = b ? SL(@"Показать панели", @"Show panels") : SL(@"Скрыть панели", @"Hide panels");
    self.window.contentMinSize = NSMakeSize(b ? 240 : 560, b ? 240 : 600);
    if (resize && !fs) {                                         // keep the tube square, top-left in place
        NSRect f = self.window.frame;
        float dh = b ? -40 : 40;
        f.origin.y -= dh; f.size.height += dh;
        [self.window setFrame:f display:YES animate:NO];
    }
}
- (void)toggleBare:(id)s {
    (void)s;
    [[NSUserDefaults standardUserDefaults] setBool:!self.bare forKey:@"MonaScopeBare"];
    [self applyBare:YES];
}
- (void)windowWillEnterFullScreen:(NSNotification *)n { (void)n; self.window.level = NSNormalWindowLevel; }
- (void)windowDidExitFullScreen:(NSNotification *)n { (void)n; [self applyOnTop]; [self applyBare:NO]; }
- (void)windowDidEnterFullScreen:(NSNotification *)n { (void)n; [self applyBare:NO]; }

- (void)toggleOnTop:(id)s {
    (void)s;
    [[NSUserDefaults standardUserDefaults] setBool:!self.onTop forKey:@"MonaScopeOnTop"];
    [self applyOnTop];
}

- (void)show {
    BOOL fresh = !self.window;
    if (fresh) {
        self.wasAccessory = NSApp.activationPolicy == NSApplicationActivationPolicyAccessory;
        [self build];
    }
    if (fresh) [self fillPairs]; else [self refreshPairs];
    [self setRegular:YES];
    [self applyOnTop];
    if (fresh && self.bare) [self applyBare:YES]; else [self applyBare:NO];
    [self startAudio];
    [NSApp activateIgnoringOtherApps:YES];
    if (self.window.miniaturized) [self.window deminiaturize:nil];
    [self.window makeKeyAndOrderFront:nil];
    if (!self.timer) {
        self.timer = [NSTimer timerWithTimeInterval:1.0 / 60 repeats:YES block:^(NSTimer *t) { (void)t; [self.view step]; }];
        [[NSRunLoop mainRunLoop] addTimer:self.timer forMode:NSRunLoopCommonModes];
    }
}

- (void)build {
    NSRect fr = NSMakeRect(0, 0, 640, 680);   // 640 x 640 screen + 40 pt bar
    self.window = [[NSWindow alloc] initWithContentRect:fr
                                              styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                                                        NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable |
                                                        NSWindowStyleMaskFullSizeContentView
                                                backing:NSBackingStoreBuffered defer:NO];
    self.window.title = SL(@"Mona — осциллограф", @"Mona — Oscilloscope");
    // Black like the tube: no title bar strip, the screen goes under the window buttons.
    self.window.titlebarAppearsTransparent = YES;
    self.window.titleVisibility = NSWindowTitleHidden;
    self.window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    self.window.movableByWindowBackground = YES;
    self.window.releasedWhenClosed = NO;
    self.window.delegate = self;
    self.window.backgroundColor = NSColor.blackColor;
    self.window.contentMinSize = NSMakeSize(560, 600);
    [self.window center];

    NSView *root = self.window.contentView;
    self.view = [[MonaScopeView alloc] initWithFrame:NSMakeRect(0, 40, fr.size.width, fr.size.height - 40)];
    self.view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    self.view.zoom = 1.0;
    self.view.autoGain = YES;
    [root addSubview:self.view];

    NSView *bar = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, fr.size.width, 40)];
    bar.autoresizingMask = NSViewWidthSizable | NSViewMaxYMargin;
    [root addSubview:bar];
    self.bar = bar;
    root = bar;                                   // the controls below live in the bar

    NSTextField *lbl = [NSTextField labelWithString:SL(@"Каналы:", @"Channels:")];
    lbl.frame = NSMakeRect(12, 11, 70, 18); lbl.textColor = NSColor.secondaryLabelColor;
    [root addSubview:lbl];
    self.pairs = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(78, 6, fr.size.width - 78 - 400, 26) pullsDown:NO];
    self.pairs.autoresizingMask = NSViewWidthSizable;
    self.pairs.target = self; self.pairs.action = @selector(pairChanged:);
    [[NSNotificationCenter defaultCenter] addObserverForName:NSPopUpButtonWillPopUpNotification object:self.pairs queue:nil
                                                  usingBlock:^(NSNotification *n) { (void)n; [self refreshPairs]; }];
    [root addSubview:self.pairs];

    NSPopUpButton *ph = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(fr.size.width - 392, 6, 100, 26) pullsDown:NO];
    [ph addItemsWithTitles:@[SL(@"Зелёный", @"Green"), SL(@"Голубой", @"Blue")]];
    ph.autoresizingMask = NSViewMinXMargin; ph.target = self; ph.action = @selector(phosphorChanged:);
    [ph selectItemAtIndex:MIN(MAX((int)[[NSUserDefaults standardUserDefaults] integerForKey:@"MonaScopePhosphor"], 0), 1)];
    self.view.phosphor = (int)ph.indexOfSelectedItem;
    [root addSubview:ph];
    NSButton *ag = [NSButton checkboxWithTitle:SL(@"Авто", @"Auto") target:self action:@selector(autoChanged:)];
    ag.state = NSControlStateValueOn; ag.frame = NSMakeRect(fr.size.width - 288, 9, 66, 20);
    ag.autoresizingMask = NSViewMinXMargin;
    ag.toolTip = SL(@"Автоуровень: картинка сама подстраивается под громкость. Без галочки размер задаёт только «Масштаб».",
                    @"Auto level: the picture follows the loudness. Off: only Zoom sets the size.");
    [root addSubview:ag];
    NSTextField *zl = [NSTextField labelWithString:SL(@"Масштаб", @"Zoom")];
    zl.frame = NSMakeRect(fr.size.width - 214, 11, 66, 18); zl.textColor = NSColor.secondaryLabelColor;
    zl.autoresizingMask = NSViewMinXMargin;
    [root addSubview:zl];
    NSSlider *z = [NSSlider sliderWithValue:1.0 minValue:0.25 maxValue:4.0 target:self action:@selector(zoomChanged:)];
    z.frame = NSMakeRect(fr.size.width - 145, 8, 100, 22); z.autoresizingMask = NSViewMinXMargin;
    z.toolTip = SL(@"Размер картинки", @"Picture size");
    [root addSubview:z];
    // Panels on/off: a Mona icon in the bottom-right corner, always visible (dim when the panels are hidden).
    NSImage *icon = [NSImage imageNamed:@"MonaTemplate"];
    icon.template = YES;
    NSButton *tb = [NSButton buttonWithImage:icon ?: [NSImage new] target:self action:@selector(toggleBare:)];
    tb.bordered = NO; tb.imageScaling = NSImageScaleProportionallyUpOrDown;
    tb.frame = NSMakeRect(fr.size.width - 34, 9, 22, 22);
    tb.autoresizingMask = NSViewMinXMargin | NSViewMaxYMargin;
    tb.contentTintColor = NSColor.secondaryLabelColor;
    tb.toolTip = SL(@"Скрыть или показать панели (⌘B)", @"Hide or show the panels (⌘B)");
    [self.window.contentView addSubview:tb positioned:NSWindowAbove relativeTo:nil];
    self.bareButton = tb;
}

static AudioObjectID MonaStereoDevice(void) {
    CFStringRef u = CFSTR("Mona_Stereo_UID");
    AudioObjectPropertyAddress a = {kAudioHardwarePropertyTranslateUIDToDevice, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    AudioObjectID d = 0; UInt32 z = sizeof d;
    return AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, sizeof u, &u, &z, &d) ? 0 : d;
}

// Stereo pairs of the current Mona source; the loopback pair (the Mac's own sound) comes first.
- (void)fillPairs {
    self.uid = [NSString stringWithUTF8String:mona_source_uid()];
    [self.pairs removeAllItems];
    mona_input ins[32]; int n = mona_list_inputs(ins, 32), chs = 0;
    for (int i = 0; i < n; i++) if ([self.uid isEqual:[NSString stringWithUTF8String:ins[i].uid]]) chs = ins[i].channels;
    int loop = 0;
    NSMutableArray *names = [NSMutableArray array];
    for (int c = 1; c <= chs && c <= 64; c++) {
        char cn[128]; mona_input_channel_name(self.uid.UTF8String, c, cn, sizeof cn);
        NSString *s = cn[0] ? [NSString stringWithUTF8String:cn] : [NSString stringWithFormat:@"%d", c];
        [names addObject:s];
        if (!loop && strcasestr(cn, "loop")) loop = c;
    }
    self.apps = [NSMutableArray array];
    if (MonaStereoDevice()) {
        [self.pairs addItemWithTitle:SL(@"Mona Stereo — что уходит в эфир", @"Mona Stereo — what goes on air")];
        self.pairs.lastItem.tag = -2;
    }
    if (@available(macOS 14.2, *)) {
        [self.pairs addItemWithTitle:SL(@"Звук Мака (весь)", @"Mac sound (all apps)")];
        self.pairs.lastItem.tag = -1;
        NSArray *apps = AudioApps();
        if (apps.count) {
            [self.pairs.menu addItem:[NSMenuItem separatorItem]];
            NSMenuItem *hd = [[NSMenuItem alloc] initWithTitle:SL(@"Программы", @"Apps") action:NULL keyEquivalent:@""];
            hd.enabled = NO; [self.pairs.menu addItem:hd];
        }
        for (NSDictionary *e in apps) {
            NSString *t = e[@"name"];
            if ([e[@"playing"] boolValue]) t = [t stringByAppendingString:SL(@" — играет", @" — playing")];
            [self.pairs addItemWithTitle:t];
            if ([self.pairs.lastItem.title isEqual:t] == NO) continue;   // duplicate title
            self.pairs.lastItem.tag = -100 - (NSInteger)self.apps.count;
            self.pairs.lastItem.indentationLevel = 1;
            self.pairs.lastItem.representedObject = e[@"name"];
            [self.apps addObject:e[@"objs"]];
        }
        [self.pairs.menu addItem:[NSMenuItem separatorItem]];
        NSMenuItem *hd = [[NSMenuItem alloc] initWithTitle:SL(@"Каналы аудиокарты", @"Interface channels") action:NULL keyEquivalent:@""];
        hd.enabled = NO; [self.pairs.menu addItem:hd];
    }
    for (int c = 1; c + 1 <= chs; c += 2) {
        NSString *t = [NSString stringWithFormat:@"%d+%d — %@ / %@", c, c + 1, names[c - 1], names[c]];
        if (c == loop || c + 1 == loop) t = [t stringByAppendingString:SL(@"  (звук Мака)", @"  (Mac sound)")];
        [self.pairs addItemWithTitle:t];
        self.pairs.lastItem.tag = c;
    }
    if (chs == 1) { [self.pairs addItemWithTitle:@"1 (mono)"]; self.pairs.lastItem.tag = 1; }
    int first = loop ? (loop % 2 ? loop : loop - 1) : 1;
    if ([self.pairs indexOfItemWithTag:-1] >= 0) first = -1;
    [self.pairs selectItemWithTag:first];
}

// Re-list apps each time the popup opens, keeping the current choice.
- (void)refreshPairs {
    NSMenuItem *cur = self.pairs.selectedItem;
    NSString *keepApp = cur.representedObject; NSInteger keepTag = cur.tag;
    [self fillPairs];
    NSInteger idx = -1;
    if (keepApp) { for (NSMenuItem *it in self.pairs.itemArray) if ([it.representedObject isEqual:keepApp]) { idx = [self.pairs indexOfItem:it]; break; } }
    else idx = [self.pairs indexOfItemWithTag:keepTag];
    if (idx >= 0) [self.pairs selectItemAtIndex:idx];
    NSMenuItem *now = self.pairs.selectedItem;
    BOOL same = keepApp ? [now.representedObject isEqual:keepApp] && [self.apps[-100 - now.tag] isEqual:self.curObjs]
                        : now.tag == keepTag;
    if (!same) [self startAudio];   // the app quit, or gained a new audio process
}

- (void)applyPair:(int)c mono:(BOOL)mono {
    atomic_store(&gChL, c - 1);
    atomic_store(&gChR, mono ? c - 1 : c);
}
- (void)pairChanged:(NSPopUpButton *)p { (void)p; [self startAudio]; }
- (void)zoomChanged:(NSSlider *)s { self.view.zoom = s.floatValue; }
- (void)phosphorChanged:(NSPopUpButton *)p {
    self.view.phosphor = (int)p.indexOfSelectedItem;
    [[NSUserDefaults standardUserDefaults] setInteger:self.view.phosphor forKey:@"MonaScopePhosphor"];
}
- (void)autoChanged:(NSButton *)b { self.view.autoGain = b.state == NSControlStateValueOn; }

// Tag -1: a private global process tap (everything the Mac plays) in a tap-only aggregate.
// Other tags: a channel pair of the Mona source device.
- (void)startAudio {
    [self stopAudio];
    int tag = (int)self.pairs.selectedItem.tag;
    AudioObjectID d = 0;
    if (tag == -1 || tag <= -100) {
        if (@available(macOS 14.2, *)) {
            self.curObjs = tag <= -100 ? self.apps[-100 - tag] : nil;
            CATapDescription *td = tag == -1 ? [[CATapDescription alloc] initStereoGlobalTapButExcludeProcesses:@[]]
                                             : [[CATapDescription alloc] initStereoMixdownOfProcesses:self.curObjs];
            td.name = @"Mona scope"; td.privateTap = YES; td.muteBehavior = CATapUnmuted;
            AudioObjectID tap = 0;
            if (AudioHardwareCreateProcessTap(td, &tap) != noErr) return;
            NSDictionary *desc = @{ @kAudioAggregateDeviceNameKey: @"Mona scope",
                                    @kAudioAggregateDeviceUIDKey: [NSUUID UUID].UUIDString,
                                    @kAudioAggregateDeviceIsPrivateKey: @YES,
                                    @kAudioAggregateDeviceTapAutoStartKey: @NO,   // YES waits for the app to start playing
                                    @kAudioAggregateDeviceTapListKey: @[ @{ @kAudioSubTapUIDKey: td.UUID.UUIDString } ] };
            AudioObjectID agg = 0;
            if (AudioHardwareCreateAggregateDevice((__bridge CFDictionaryRef)desc, &agg) != noErr) { AudioHardwareDestroyProcessTap(tap); return; }
            self.tap = tap; self.agg = agg; d = agg;
            [self applyPair:1 mono:NO];
        }
    } else if (tag == -2) {
        d = MonaStereoDevice();
        [self applyPair:1 mono:NO];
    } else {
        d = mona_device_for_uid(self.uid.UTF8String);
        [self applyPair:tag mono:[self.pairs.selectedItem.title hasSuffix:@"(mono)"]];
    }
    if (!d) return;
    if (AudioDeviceCreateIOProcID(d, ScopeIO, NULL, &_proc) != noErr) { _proc = NULL; [self stopAudio]; return; }
    self.dev = d;
    if (AudioDeviceStart(d, _proc) != noErr) [self stopAudio];
}
- (void)stopAudio {
    if (self.dev && _proc) { AudioDeviceStop(self.dev, _proc); AudioDeviceDestroyIOProcID(self.dev, _proc); }
    self.dev = 0; _proc = NULL;
    if (self.agg) { AudioHardwareDestroyAggregateDevice(self.agg); self.agg = 0; }
    if (self.tap) { if (@available(macOS 14.2, *)) AudioHardwareDestroyProcessTap(self.tap); self.tap = 0; }
}

- (NSSize)windowWillResize:(NSWindow *)win toSize:(NSSize)sz {
    if (win.styleMask & NSWindowStyleMaskFullScreen) return sz;
    NSRect c = [win contentRectForFrameRect:NSMakeRect(0, 0, sz.width, sz.height)];
    c.size.height = c.size.width + (self.bare ? 0 : 40);
    return [win frameRectForContentRect:c].size;
}

- (void)windowWillClose:(NSNotification *)n {
    (void)n;
    [self.timer invalidate]; self.timer = nil;
    [self stopAudio];
    dispatch_async(dispatch_get_main_queue(), ^{ [self setRegular:NO]; });
}
@end

static MonaScope *gScope;
bool mona_scope_visible(void) { return gScope && gScope.window.visible; }
void mona_close_scope(void) { if (gScope.window.visible) [gScope.window performClose:nil]; }
void mona_show_scope(void) {
    if (!gScope) gScope = [MonaScope new];
    [gScope show];
}

// "mona scope": the oscilloscope window on its own (no menu bar item).
int mona_scope_main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:getenv("MONA_SCOPE_ACCESSORY") ? NSApplicationActivationPolicyAccessory   // test: behave like the menu bar
                                                                 : NSApplicationActivationPolicyRegular];
        mona_ui_poll();
        if (getenv("MONA_SCOPE_LIST")) {
            if (@available(macOS 14.2, *)) for (NSDictionary *e in AudioApps())
                printf("%s%s  objs %lu\n", [e[@"name"] UTF8String], [e[@"playing"] boolValue] ? " (playing)" : "", (unsigned long)[e[@"objs"] count]);
            return 0;
        }
        mona_show_scope();
        [[NSNotificationCenter defaultCenter] addObserverForName:NSWindowWillCloseNotification object:nil queue:nil
                                                      usingBlock:^(NSNotification *n) {
            if (n.object != gScope.window) return;      // full screen transitions close helper windows too
            dispatch_async(dispatch_get_main_queue(), ^{ [NSApp terminate:nil]; });
        }];
        [NSApp run];
    }
    return 0;
}
