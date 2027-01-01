// plughost.h - Audio Unit effects after the built-in chain (bridge side).
// A holder owns the plugin instances of one stream (the voice, an app mix, a route).
// The engine thread builds and retires instances; the IOProc only renders through them.
#pragma once
#include <stdatomic.h>
#include <stdint.h>
#include "chain.h"

typedef struct ph_chain ph_chain;
typedef struct { _Atomic(ph_chain *) cur; uint64_t sig; } ph_holder;

void ph_update(ph_holder *h, const chain_entry *e, double rate, int nch);   // engine thread
void ph_release(ph_holder *h);                                             // engine thread
void ph_process(ph_holder *h, float *const *io, int nch, uint32_t n);      // IOProc, in place: all plugins
// IOProc: the built-in chain and the plugins in their one order (a plugin's pos = built-in stages before it).
void ph_chain_mono(ph_holder *h, const chain_coefs *c, chain_state *s, float *x, uint32_t n);
void ph_chain_stereo(ph_holder *h, const chain_coefs *c, chain_state *sl, chain_state *sr, float *l, float *r, uint32_t n);
void ph_tick(void);                  // engine thread, every 25 ms: parameter commands, state files, disposal
void ph_state_path(uint32_t id, char *out, size_t n);
