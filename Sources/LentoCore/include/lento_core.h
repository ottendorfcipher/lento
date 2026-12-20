#ifndef LENTO_CORE_H
#define LENTO_CORE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Real-time player: source audio in memory, Rubber Band stretcher between it and the output.
 * Threading: lento_render runs on the audio thread. Every other call may come from any thread.
 * lento_load blocks the renderer briefly (the renderer outputs silence while it holds the lock). */
typedef struct LentoCore LentoCore;

enum { LENTO_MAX_CHANNELS = 2 };

LentoCore *lento_create(double sample_rate, int channels);
void lento_destroy(LentoCore *core);

/* Copies `frames` frames from each of `channels` planar buffers. Returns 0 on success. */
int lento_load(LentoCore *core, const float *const *channels, int64_t frames);

void lento_set_speed(LentoCore *core, double speed);        /* 0.1 ... 4.0, 1.0 = original */
void lento_set_pitch(LentoCore *core, double semitones);    /* -24 ... +24, fractional = cents */
void lento_set_loop(LentoCore *core, int64_t start, int64_t end, int enabled);
void lento_seek(LentoCore *core, int64_t frame);
void lento_set_playing(LentoCore *core, int playing);

/* Fills `frames` frames into each output channel. Always writes every sample (silence when idle). */
void lento_render(LentoCore *core, float *const *out, int frames);

int64_t lento_position(const LentoCore *core);   /* source frame now audible */
int64_t lento_frames(const LentoCore *core);
int64_t lento_loop_passes(const LentoCore *core);
int lento_is_playing(const LentoCore *core);
int lento_finished(const LentoCore *core);       /* reached the end with loop off */

/* Offline, highest-quality render of [start, end) of the loaded audio.
 * `write` receives planar chunks; return non-zero from it to cancel.
 * Returns 0 on success, 1 if cancelled, -1 on bad arguments. Do not call lento_load meanwhile. */
typedef int (*lento_write_fn)(void *ctx, const float *const *chunk, int frames);
int lento_export(const LentoCore *core, int64_t start, int64_t end, double speed, double semitones,
                 lento_write_fn write, void *ctx);

#ifdef __cplusplus
}
#endif

#endif
