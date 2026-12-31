// Recording and monitoring (extras.c). *_push run in the Feed IOProc; the rest on the engine thread.
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// Record what goes into Mona Stereo as a 32-bit float WAV in ~/Music/Mona.
void mona_rec_push(const float *lr, uint32_t n);      // interleaved L/R, n frames
void mona_rec_tick(bool want, double rate);           // opens, writes and closes the file
void mona_rec_stop(void);
const char *mona_rec_file(void);                       // "" when not recording
double mona_rec_seconds(void);
void mona_rec_dir(char *out, size_t n);

// Play the processed voice on an output device ("hear yourself").
void mona_mon_push(const float *v, uint32_t n);
void mona_mon_update(const char *uid, double srcRate, bool want);
void mona_mon_stop(void);
