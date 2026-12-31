// Tiny flat JSON config: ~/.config/mona/config.json
// {
//   "device": "E2x2",        name or UID of the source; "" = system default input
//   "channel": 1,            1-based input channel
//   "mix_channel": 0,        0 = off, else a second channel averaged with the first
//   "gain_db": 0.0,
//   "limiter": true,
//   "buffer_frames": 256,    IO buffer of the virtual feed (256 or 512)
//   "enabled": true,         false = bridge off, Mona stays silent and the source is untouched
//   "apps": "",              "bundle,dest,gainDb;..." app sound into the mics; dest m = Mona Mono,
//                            s = Mona Stereo, ms = both
//   "routes": "",            "bundle=outputUID;..." play an app on another output (muted elsewhere)
//   "stereo_voice": true,    the voice is also in Mona Stereo (centre)
//   "muted": false,          voice muted (apps keep playing)
//   "record": false,         record Mona Stereo to ~/Music/Mona/*.wav
//   "monitor": ""            output UID to hear the processed voice on ("" = off)
// The processing of the voice and the apps is in chains.conf (chain.h).
// }
#pragma once
#include <ctype.h>
#include <errno.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

typedef struct {
    char   device[256];
    int    channel;
    int    mix_channel;
    double gain_db;
    bool   limiter;
    int    buffer_frames;
    bool   enabled;
    char   apps[2048];
    char   routes[2048];
    bool   stereo_voice;
    bool   muted;
    bool   record;
    char   monitor[256];
} cm_config;

static inline void cfg_defaults(cm_config *c) {
    memset(c, 0, sizeof(*c));
    c->channel = 1; c->mix_channel = 0; c->gain_db = 0.0; c->limiter = true; c->buffer_frames = 256; c->enabled = true; c->stereo_voice = true;
}

static inline void cfg_dir(char *out, size_t n) {
    const char *home = getenv("HOME");
    snprintf(out, n, "%s/.config/mona", home ? home : "/tmp");
}
static inline void cfg_path(char *out, size_t n, const char *file) {
    char d[1024]; cfg_dir(d, sizeof d);
    snprintf(out, n, "%s/%s", d, file);
}

// Finds "key" and returns a pointer just after the ':' (or NULL).
static inline const char *json_find(const char *js, const char *key) {
    char pat[128]; snprintf(pat, sizeof pat, "\"%s\"", key);
    const char *p = strstr(js, pat);
    if (!p) return NULL;
    p += strlen(pat);
    while (*p && isspace((unsigned char)*p)) p++;
    if (*p != ':') return NULL;
    p++;
    while (*p && isspace((unsigned char)*p)) p++;
    return p;
}

static inline void json_str(const char *js, const char *key, char *out, size_t n) {
    const char *p = json_find(js, key);
    if (!p || *p != '"') return;
    p++;
    size_t i = 0;
    while (*p && *p != '"' && i + 1 < n) {
        if (*p == '\\' && p[1]) p++;
        out[i++] = *p++;
    }
    out[i] = 0;
}

static inline void json_num(const char *js, const char *key, double *out) {
    const char *p = json_find(js, key);
    if (!p) return;
    char *end; double v = strtod(p, &end);
    if (end != p) *out = v;
}

static inline void json_bool(const char *js, const char *key, bool *out) {
    const char *p = json_find(js, key);
    if (!p) return;
    if (!strncmp(p, "true", 4)) *out = true;
    else if (!strncmp(p, "false", 5)) *out = false;
}

static inline void cfg_sanitize(cm_config *c) {
    if (c->channel < 1) c->channel = 1;
    if (c->mix_channel < 0) c->mix_channel = 0;
    if (c->gain_db < -60) c->gain_db = -60;
    if (c->gain_db > 40) c->gain_db = 40;
    if (c->buffer_frames != 256 && c->buffer_frames != 512) c->buffer_frames = 256;
}

// Returns false if the file is missing (defaults are kept).
static inline bool cfg_load(cm_config *c) {
    cfg_defaults(c);
    char path[1100]; cfg_path(path, sizeof path, "config.json");
    FILE *f = fopen(path, "r");
    if (!f) return false;
    char js[16384]; size_t n = fread(js, 1, sizeof js - 1, f); js[n] = 0; fclose(f);
    double v;
    json_str(js, "device", c->device, sizeof c->device);
    v = c->channel;       json_num(js, "channel", &v);       c->channel = (int)v;
    v = c->mix_channel;   json_num(js, "mix_channel", &v);   c->mix_channel = (int)v;
    json_num(js, "gain_db", &c->gain_db);
    json_bool(js, "limiter", &c->limiter);
    json_bool(js, "enabled", &c->enabled);
    json_str(js, "apps", c->apps, sizeof c->apps);
    json_bool(js, "stereo_voice", &c->stereo_voice);
    json_bool(js, "muted", &c->muted);
    json_bool(js, "record", &c->record);
    json_str(js, "monitor", c->monitor, sizeof c->monitor);
    json_str(js, "routes", c->routes, sizeof c->routes);
    v = c->buffer_frames; json_num(js, "buffer_frames", &v); c->buffer_frames = (int)v;
    cfg_sanitize(c);
    return true;
}

static inline void json_escape(const char *s, char *out, size_t n) {
    size_t i = 0;
    for (; *s && i + 2 < n; s++) {
        if (*s == '"' || *s == '\\') out[i++] = '\\';
        out[i++] = *s;
    }
    out[i] = 0;
}

static inline int mkdir_p(const char *path) {
    char tmp[1024]; snprintf(tmp, sizeof tmp, "%s", path);
    for (char *p = tmp + 1; *p; p++)
        if (*p == '/') { *p = 0; mkdir(tmp, 0755); *p = '/'; }
    return (mkdir(tmp, 0755) == 0 || errno == EEXIST) ? 0 : -1;
}

// Atomic write (tmp + rename) so the bridge never reads half a file.
static inline bool write_file_atomic(const char *path, const char *data) {
    char tmp[1200]; snprintf(tmp, sizeof tmp, "%s.tmp", path);
    FILE *f = fopen(tmp, "w");
    if (!f) return false;
    fputs(data, f);
    if (fclose(f) != 0) return false;
    return rename(tmp, path) == 0;
}

static inline bool cfg_save(const cm_config *c) {
    char dir[1024]; cfg_dir(dir, sizeof dir);
    if (mkdir_p(dir) != 0) return false;
    char path[1100]; cfg_path(path, sizeof path, "config.json");
    char dev[600]; json_escape(c->device, dev, sizeof dev);
    char apps[4200]; json_escape(c->apps, apps, sizeof apps);
    char routes[4200]; json_escape(c->routes, routes, sizeof routes);
    char mon[600]; json_escape(c->monitor, mon, sizeof mon);
    char js[12288];
    snprintf(js, sizeof js,
             "{\n  \"device\": \"%s\",\n  \"channel\": %d,\n  \"mix_channel\": %d,\n"
             "  \"gain_db\": %.1f,\n  \"limiter\": %s,\n  \"buffer_frames\": %d,\n  \"enabled\": %s,\n"
             "  \"apps\": \"%s\",\n  \"routes\": \"%s\",\n  \"stereo_voice\": %s,\n  \"muted\": %s,\n"
             "  \"record\": %s,\n  \"monitor\": \"%s\"\n}\n",
             dev, c->channel, c->mix_channel, c->gain_db, c->limiter ? "true" : "false", c->buffer_frames,
             c->enabled ? "true" : "false", apps, routes, c->stereo_voice ? "true" : "false",
             c->muted ? "true" : "false", c->record ? "true" : "false", mon);
    return write_file_atomic(path, js);
}
