// Interface for the menu bar UI (menubar.m). The UI runs in its own process and
// talks to the audio bridge only through config.json and status.json.
#pragma once
#include "chain.h"
#include <stdbool.h>

typedef struct {
    char name[128];
    char uid[256];
    int  channels;
    bool float32;
} mona_input;

void mona_ui_poll(void);             // re-read config.json and the bridge's status.json

const char *mona_state(void);        // running, running-silent, idle, disabled, source-missing, driver-missing, error, stopped
bool   mona_enabled(void);
int    mona_channel(void);
int    mona_mix_channel(void);
double mona_gain(void);
bool   mona_limiter(void);
const char *mona_device(void);       // display name of the source
const char *mona_source_uid(void);   // UID of the resolved source ("" if none)
float  mona_level_db(void);          // input peak over the last second, dBFS (-200 = silence/not running)

int  mona_list_inputs(mona_input *out, int cap);
void mona_input_channel_name(const char *uid, int ch, char *out, int n);
unsigned mona_device_for_uid(const char *uid);   // AudioObjectID, 0 if not connected
void mona_show_scope(void);
void mona_show_settings(const char *target);
void mona_close_settings(void);
bool mona_settings_visible(void);   // "voice" or an app bundle ID
bool mona_scope_visible(void);
void mona_close_scope(void);                        // open the XY oscilloscope window (scope.m)
int  mona_scope_main(void);                        // "mona scope": the window on its own

void mona_set_enabled(bool on);
void mona_set_source(const char *uid);   // also resets channel to 1 and mix off
void mona_set_channel(int ch);
void mona_set_mix(int ch);               // 0 = off
void mona_set_gain(double db);
void mona_set_limiter(bool on);

// Per-app sound. apps = "bundle,dest,gainDb;..." (dest m = Mona Mono, s = Mona Stereo, ms = both);
// routes = "bundle=outputUID;..."
const char *mona_apps(void);
const char *mona_routes(void);
bool mona_stereo_voice(void);
bool mona_muted(void);
void mona_set_apps(const char *spec);
void mona_set_routes(const char *routes);
void mona_set_stereo_voice(bool on);
// Processing chains (chain.h): [voice] and [app <bundle>] in ~/.config/mona/chains.conf.
void mona_chains_load(chain_file *f);
void mona_chains_save(const chain_file *f);
int64_t mona_chains_mtime(void);   // ns, 0 = no file
void mona_set_muted(bool on);
bool mona_recording(void);              // recording Mona Stereo to ~/Music/Mona
double mona_record_seconds(void);       // length of the file being recorded
const char *mona_monitor(void);         // output UID for "hear yourself", "" = off
void mona_set_recording(bool on);
void mona_set_monitor(const char *uid);
void mona_record_dir(char *out, int n);
int  mona_list_outputs(mona_input *out, int cap);   // output devices (not Mona's own)

int  mona_menubar_main(void);
