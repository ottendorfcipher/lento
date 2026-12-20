#include "core_internal.hpp"

#include <algorithm>
#include <cmath>
#include <cstring>

using RubberBand::RubberBandStretcher;
using namespace lento;

namespace {

constexpr int kFeedBlock = 1024;     // used when the stretcher does not say how much it wants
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

Planar makePlanar(int channels, size_t frames) { return Planar(channels, std::vector<float>(frames, 0.0f)); }

}  // namespace

LentoCore::LentoCore(double rate, int chans)
    : sampleRate(rate), channels(chans), source(chans),
      inScratch(makePlanar(chans, kMaxProcess)), dropScratch(makePlanar(chans, kMaxProcess)),
      inPtrs(chans), outPtrs(chans), dropPtrs(chans) {
    stretcher = std::make_unique<RubberBandStretcher>(static_cast<size_t>(rate), chans, kRealTimeOptions);
    stretcher->setMaxProcessSize(kMaxProcess);
    for (int c = 0; c < chans; ++c) {
        inPtrs[c] = inScratch[c].data();
        dropPtrs[c] = dropScratch[c].data();
    }
    synthesizeClicks(*this);
}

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
    if (count <= 0) return;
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

// Pulls `n` stretched frames into out[offset...].
void retrieveMusic(LentoCore &c, float *const *out, int offset, int n) {
    int written = 0;
    while (written < n) {
        const int avail = c.stretcher->available();
        if (avail <= 0) {
            feed(c);
            continue;
        }
        if (c.dropRemaining > 0) {  // discard the stretcher's start-up latency after a seek
            const int m = static_cast<int>(std::min<int64_t>({(int64_t)avail, c.dropRemaining, (int64_t)kMaxProcess}));
            c.stretcher->retrieve(c.dropPtrs.data(), m);
            c.dropRemaining -= m;
            continue;
        }
        const int m = std::min(avail, n - written);
        for (int ch = 0; ch < c.channels; ++ch) c.outPtrs[ch] = out[ch] + offset + written;
        c.stretcher->retrieve(c.outPtrs.data(), m);
        written += m;
    }
}

void setPlayed(LentoCore &c, double p) {
    c.playedPos = p;
    c.position.store(static_cast<int64_t>(p));
}

// Music for out[offset, offset + n): stretched audio, clicks scheduled against the source time
// it represents, and the audible position moved on (wrapping at the loop end).
void renderMusic(LentoCore &c, float *const *out, int offset, int n) {
    retrieveMusic(c, out, offset, n);
    if (c.clickOnly.load()) zero(out, c.channels, offset, n);

    const double s = c.appliedSpeed;
    const double p0 = c.playedPos;
    const double p1 = p0 + n * s;
    const int limit = offset + n;
    const double total = static_cast<double>(c.frames.load());

    if (loopActive(c)) {
        const double ls = static_cast<double>(c.loopStart.load());
        const double le = static_cast<double>(c.loopEnd.load());
        if (p1 >= le) {
            if (p0 < le) scheduleClicks(c, p0, le, offset, limit, s);
            const int wrapAt = offset + static_cast<int>(std::clamp((le - p0) / s, 0.0, static_cast<double>(n)));
            c.passes.fetch_add(1);
            if (c.countInBeats.load() > 0 && !c.beatFrames.empty()) {
                // Stop at B, count in, then start again from A.
                zero(out, c.channels, wrapAt, limit - wrapAt);
                setPlayed(c, ls);
                c.seekTo.store(static_cast<int64_t>(ls));
                c.countInPending.store(true);
                return;
            }
            const double q1 = ls + std::fmod(std::max(0.0, p1 - le), le - ls);
            scheduleClicks(c, ls, q1, wrapAt, limit, s);
            setPlayed(c, q1);
            return;
        }
        scheduleClicks(c, p0, p1, offset, limit, s);
        setPlayed(c, p1);
        return;
    }
    scheduleClicks(c, p0, std::min(p1, total), offset, limit, s);
    if (p1 >= total) {
        setPlayed(c, total);
        c.finished.store(true);
        c.playing.store(false);
        return;
    }
    setPlayed(c, p1);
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
    core->clickFrames.clear();
    core->clickLevels.clear();
    core->beatFrames.clear();
    core->voiceCount = 0;
    core->countInRemaining = 0;
    core->countInPending.store(false);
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
    if (playing && !core->playing.load()) core->countInPending.store(true);
    if (!playing) core->countInPending.store(false);
    core->playing.store(playing != 0);
}

void lento_render(LentoCore *core, float *const *out, int frames) {
    if (!core || !out || frames <= 0) return;
    zero(out, core->channels, 0, frames);
    std::unique_lock<std::mutex> guard(core->lock, std::try_to_lock);
    if (!guard.owns_lock() || core->frames.load() == 0 || !core->playing.load()) {
        core->inCountIn.store(false);
        return;
    }
    core->triggerCount = 0;
    const int64_t seek = core->seekTo.exchange(-1);
    if (seek >= 0) {
        restartAt(*core, seek);
        core->countInRemaining = 0;
    }
    applyParams(*core);
    if (core->countInPending.exchange(false)) beginCountIn(*core, core->position.load());

    int offset = 0;
    if (core->countInRemaining > 0) offset = renderCountIn(*core, frames);
    if (offset < frames) renderMusic(*core, out, offset, frames - offset);
    mixClicks(*core, out, frames);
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

int64_t lento_detect_beats(const LentoCore *core, double hint_bpm, double *beats, float *strengths,
                           int64_t max_beats, double *bpm_out) {
    if (!core || !beats || !strengths || max_beats <= 0) return -1;
    if (!std::isfinite(hint_bpm) || hint_bpm < 0) return -1;
    try {
        const BeatResult r = detectBeats(core->source, core->frames.load(), core->sampleRate, hint_bpm);
        const int64_t n = std::min<int64_t>(static_cast<int64_t>(r.beats.size()), max_beats);
        std::copy_n(r.beats.begin(), n, beats);
        std::copy_n(r.strengths.begin(), n, strengths);
        if (bpm_out) *bpm_out = r.bpm;
        return n;
    } catch (...) {
        return -1;
    }
}

}  // extern "C"
