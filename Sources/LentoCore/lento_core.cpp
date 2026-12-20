#include "lento_core.h"

#include "rubberband/RubberBandStretcher.h"

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstring>
#include <memory>
#include <mutex>
#include <vector>

using RubberBand::RubberBandStretcher;

namespace {

constexpr int kFeedBlock = 1024;     // used when the stretcher does not say how much it wants
constexpr int kMaxProcess = 8192;    // largest block handed to process() or retrieve()
constexpr int kExportBlock = 4096;
constexpr double kMinSpeed = 0.1, kMaxSpeed = 4.0;
constexpr double kMinSemitones = -24.0, kMaxSemitones = 24.0;

const RubberBandStretcher::Options kRealTimeOptions =
    RubberBandStretcher::OptionProcessRealTime | RubberBandStretcher::OptionEngineFiner |
    RubberBandStretcher::OptionChannelsTogether | RubberBandStretcher::OptionPitchHighConsistency;

const RubberBandStretcher::Options kOfflineOptions =
    RubberBandStretcher::OptionProcessOffline | RubberBandStretcher::OptionEngineFiner |
    RubberBandStretcher::OptionChannelsTogether;

double clampSpeed(double s) { return std::isfinite(s) ? std::clamp(s, kMinSpeed, kMaxSpeed) : 1.0; }
double clampSemitones(double st) { return std::isfinite(st) ? std::clamp(st, kMinSemitones, kMaxSemitones) : 0.0; }
double pitchScale(double semitones) { return std::pow(2.0, semitones / 12.0); }

using Planar = std::vector<std::vector<float>>;

Planar makePlanar(int channels, size_t frames) { return Planar(channels, std::vector<float>(frames, 0.0f)); }

}  // namespace

struct LentoCore {
    LentoCore(double rate, int chans)
        : sampleRate(rate), channels(chans), source(chans),
          inScratch(makePlanar(chans, kMaxProcess)), dropScratch(makePlanar(chans, kMaxProcess)),
          inPtrs(chans), outPtrs(chans), dropPtrs(chans) {
        stretcher = std::make_unique<RubberBandStretcher>(static_cast<size_t>(rate), chans, kRealTimeOptions);
        stretcher->setMaxProcessSize(kMaxProcess);
        for (int c = 0; c < chans; ++c) {
            inPtrs[c] = inScratch[c].data();
            dropPtrs[c] = dropScratch[c].data();
        }
    }

    const double sampleRate;
    const int channels;

    std::mutex lock;  // held by load; the renderer only try-locks it
    Planar source;
    std::atomic<int64_t> frames{0};
    std::unique_ptr<RubberBandStretcher> stretcher;

    // Render-thread state (touched only with `lock` held).
    int64_t feedPos = 0;
    double playedPos = 0;
    int64_t padRemaining = 0;
    int64_t dropRemaining = 0;
    double appliedSpeed = 1.0;
    double appliedSemitones = 0.0;
    Planar inScratch, dropScratch;
    std::vector<const float *> inPtrs;
    std::vector<float *> outPtrs, dropPtrs;

    // Control values (any thread).
    std::atomic<double> speed{1.0}, semitones{0.0};
    std::atomic<int64_t> loopStart{0}, loopEnd{0};
    std::atomic<bool> loopOn{false}, playing{false}, finished{false};
    std::atomic<int64_t> seekTo{-1};
    std::atomic<int64_t> position{0}, passes{0};
};

namespace {

bool loopActive(const LentoCore &c) {
    return c.loopOn.load() && c.loopEnd.load() > c.loopStart.load();
}

void applyParams(LentoCore &c) {
    const double s = c.speed.load();
    if (s != c.appliedSpeed) {
        c.stretcher->setTimeRatio(1.0 / s);
        c.appliedSpeed = s;
    }
    const double st = c.semitones.load();
    if (st != c.appliedSemitones) {
        c.stretcher->setPitchScale(pitchScale(st));
        c.appliedSemitones = st;
    }
}

// Clears the stretcher and starts feeding from `frame`, padded so output lines up with the source.
void restartAt(LentoCore &c, int64_t frame) {
    c.stretcher->reset();
    applyParams(c);
    c.feedPos = frame;
    c.playedPos = static_cast<double>(frame);
    c.padRemaining = static_cast<int64_t>(c.stretcher->getPreferredStartPad());
    c.dropRemaining = static_cast<int64_t>(c.stretcher->getStartDelay());
    c.position.store(frame);
    c.finished.store(false);
}

void zero(float *const *out, int channels, int offset, int count) {
    for (int ch = 0; ch < channels; ++ch) std::memset(out[ch] + offset, 0, sizeof(float) * count);
}

// Copies `n` frames of input (padding, source with loop wrap, or silence past the end) into inScratch.
void fillInput(LentoCore &c, int n) {
    int filled = 0;
    const int64_t total = c.frames.load();
    while (filled < n) {
        if (c.padRemaining > 0) {
            const int m = static_cast<int>(std::min<int64_t>(c.padRemaining, n - filled));
            for (int ch = 0; ch < c.channels; ++ch) std::memset(c.inScratch[ch].data() + filled, 0, sizeof(float) * m);
            c.padRemaining -= m;
            filled += m;
            continue;
        }
        const bool loop = loopActive(c);
        if (loop && c.feedPos >= c.loopEnd.load()) c.feedPos = c.loopStart.load();
        const int64_t end = loop ? c.loopEnd.load() : total;
        if (c.feedPos >= end) {  // past the end of the track: silence
            for (int ch = 0; ch < c.channels; ++ch)
                std::memset(c.inScratch[ch].data() + filled, 0, sizeof(float) * (n - filled));
            return;
        }
        const int m = static_cast<int>(std::min<int64_t>(end - c.feedPos, n - filled));
        for (int ch = 0; ch < c.channels; ++ch)
            std::memcpy(c.inScratch[ch].data() + filled, c.source[ch].data() + c.feedPos, sizeof(float) * m);
        c.feedPos += m;
        filled += m;
    }
}

void feed(LentoCore &c) {
    size_t need = c.stretcher->getSamplesRequired();
    if (need == 0) need = kFeedBlock;
    const int n = static_cast<int>(std::min<size_t>(need, kMaxProcess));
    fillInput(c, n);
    c.stretcher->process(c.inPtrs.data(), n, false);
}

// Moves the audible position forward by the source time `outFrames` of output represents.
void advancePosition(LentoCore &c, int outFrames) {
    double p = c.playedPos + outFrames * c.appliedSpeed;
    const double total = static_cast<double>(c.frames.load());
    if (loopActive(c)) {
        const double ls = static_cast<double>(c.loopStart.load());
        const double le = static_cast<double>(c.loopEnd.load());
        if (p >= le) {
            p = ls + std::fmod(p - le, le - ls);
            c.passes.fetch_add(1);
        }
    } else if (p >= total) {
        p = total;
        c.finished.store(true);
        c.playing.store(false);
    }
    c.playedPos = p;
    c.position.store(static_cast<int64_t>(p));
}

}  // namespace

extern "C" {

LentoCore *lento_create(double sample_rate, int channels) {
    if (!(sample_rate >= 8000.0 && sample_rate <= 384000.0)) return nullptr;
    if (channels < 1 || channels > LENTO_MAX_CHANNELS) return nullptr;
    try {
        return new LentoCore(sample_rate, channels);
    } catch (...) {
        return nullptr;
    }
}

void lento_destroy(LentoCore *core) { delete core; }

int lento_load(LentoCore *core, const float *const *channels, int64_t frames) {
    if (!core || !channels || frames < 0) return -1;
    std::lock_guard<std::mutex> guard(core->lock);
    try {
        for (int ch = 0; ch < core->channels; ++ch) {
            if (!channels[ch]) return -1;
            core->source[ch].assign(channels[ch], channels[ch] + frames);
        }
    } catch (...) {
        return -1;
    }
    core->frames.store(frames);
    core->playing.store(false);
    core->loopOn.store(false);
    core->loopStart.store(0);
    core->loopEnd.store(frames);
    core->passes.store(0);
    core->seekTo.store(-1);
    restartAt(*core, 0);
    return 0;
}

void lento_set_speed(LentoCore *core, double speed) {
    if (core) core->speed.store(clampSpeed(speed));
}

void lento_set_pitch(LentoCore *core, double semitones) {
    if (core) core->semitones.store(clampSemitones(semitones));
}

void lento_set_loop(LentoCore *core, int64_t start, int64_t end, int enabled) {
    if (!core) return;
    const int64_t total = core->frames.load();
    const int64_t s = std::clamp<int64_t>(std::min(start, end), 0, total);
    const int64_t e = std::clamp<int64_t>(std::max(start, end), 0, total);
    core->loopStart.store(s);
    core->loopEnd.store(e);
    core->loopOn.store(enabled != 0 && e > s);
}

void lento_seek(LentoCore *core, int64_t frame) {
    if (!core) return;
    const int64_t f = std::clamp<int64_t>(frame, 0, core->frames.load());
    core->position.store(f);
    core->finished.store(false);
    core->seekTo.store(f);
}

void lento_set_playing(LentoCore *core, int playing) {
    if (!core) return;
    if (playing && core->finished.load()) lento_seek(core, 0);
    core->playing.store(playing != 0);
}

void lento_render(LentoCore *core, float *const *out, int frames) {
    if (!core || !out || frames <= 0) return;
    std::unique_lock<std::mutex> guard(core->lock, std::try_to_lock);
    if (!guard.owns_lock() || core->frames.load() == 0 || !core->playing.load()) {
        zero(out, core->channels, 0, frames);
        return;
    }
    const int64_t seek = core->seekTo.exchange(-1);
    if (seek >= 0) restartAt(*core, seek);
    applyParams(*core);

    int written = 0;
    while (written < frames) {
        const int avail = core->stretcher->available();
        if (avail <= 0) {
            feed(*core);
            continue;
        }
        if (core->dropRemaining > 0) {  // discard the stretcher's start-up latency after a seek
            const int m = static_cast<int>(std::min<int64_t>({(int64_t)avail, core->dropRemaining, (int64_t)kMaxProcess}));
            core->stretcher->retrieve(core->dropPtrs.data(), m);
            core->dropRemaining -= m;
            continue;
        }
        const int m = std::min(avail, frames - written);
        for (int ch = 0; ch < core->channels; ++ch) core->outPtrs[ch] = out[ch] + written;
        core->stretcher->retrieve(core->outPtrs.data(), m);
        written += m;
    }
    advancePosition(*core, frames);
}

int64_t lento_position(const LentoCore *core) { return core ? core->position.load() : 0; }
int64_t lento_frames(const LentoCore *core) { return core ? core->frames.load() : 0; }
int64_t lento_loop_passes(const LentoCore *core) { return core ? core->passes.load() : 0; }
int lento_is_playing(const LentoCore *core) { return core && core->playing.load() ? 1 : 0; }
int lento_finished(const LentoCore *core) { return core && core->finished.load() ? 1 : 0; }

int lento_export(const LentoCore *core, int64_t start, int64_t end, double speed, double semitones,
                 lento_write_fn write, void *ctx) {
    if (!core || !write || start < 0 || end > core->frames.load() || end <= start) return -1;
    if (!std::isfinite(speed) || speed <= 0.0) return -1;
    try {
        RubberBandStretcher s(static_cast<size_t>(core->sampleRate), core->channels, kOfflineOptions,
                              1.0 / clampSpeed(speed), pitchScale(clampSemitones(semitones)));
        s.setExpectedInputDuration(static_cast<size_t>(end - start));
        s.setMaxProcessSize(kExportBlock);

        const int chans = core->channels;
        std::vector<const float *> in(chans);
        Planar outBuf = makePlanar(chans, kExportBlock);
        std::vector<float *> outPtrs(chans);
        for (int ch = 0; ch < chans; ++ch) outPtrs[ch] = outBuf[ch].data();

        auto drain = [&]() -> bool {  // true = cancelled
            int a;
            while ((a = s.available()) > 0) {
                const int m = std::min(a, kExportBlock);
                s.retrieve(outPtrs.data(), m);
                if (write(ctx, outPtrs.data(), m) != 0) return true;
            }
            return false;
        };

        for (int pass = 0; pass < 2; ++pass) {  // pass 0 studies, pass 1 processes
            for (int64_t pos = start; pos < end; pos += kExportBlock) {
                const int n = static_cast<int>(std::min<int64_t>(kExportBlock, end - pos));
                for (int ch = 0; ch < chans; ++ch) in[ch] = core->source[ch].data() + pos;
                const bool final = pos + n >= end;
                if (pass == 0) {
                    s.study(in.data(), n, final);
                } else {
                    s.process(in.data(), n, final);
                    if (drain()) return 1;
                }
            }
        }
        return drain() ? 1 : 0;
    } catch (...) {
        return -1;
    }
}

}  // extern "C"
