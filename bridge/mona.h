// Interface for the menu bar UI (menubar.m). The UI runs in its own process and
// talks to the audio bridge only through config.json and status.json.
#pragma once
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

void mona_set_enabled(bool on);
void mona_set_source(const char *uid);   // also resets channel to 1 and mix off
void mona_set_channel(int ch);
void mona_set_mix(int ch);               // 0 = off
void mona_set_gain(double db);
void mona_set_limiter(bool on);

int  mona_menubar_main(void);
