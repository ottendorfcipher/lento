// Metronome clicks: scheduled in source frames, rendered at the matching output sample.
#include "core_internal.hpp"

#include <algorithm>
#include <cmath>

namespace lento {

namespace {

struct ClickSpec {
    double freq;
    double decayMs;
    double gain;
    double lengthMs;
};

// Woody tick: a fundamental plus an inharmonic partial, fast attack, short exponential decay.
const ClickSpec kSpecs[3] = {
    {1320.0, 5.0, 0.32, 30.0},   // subdivision
    {1320.0, 9.0, 0.60, 45.0},   // beat
    {1980.0, 11.0, 0.85, 55.0},  // beat 1
};

bool mixVoice(LentoCore &c, float *const *out, int frames, int offset, Voice &v, float volume) {
    const std::vector<float> &sound = c.clickSounds[v.level];
    const int remaining = static_cast<int>(sound.size()) - v.pos;
    const int m = std::min(remaining, frames - offset);
    if (m <= 0) return remaining > 0;
    if (volume > 0.0f) {
        for (int ch = 0; ch < c.channels; ++ch) {
            float *dst = out[ch] + offset;
            for (int i = 0; i < m; ++i) dst[i] += volume * sound[v.pos + i];
        }
    }
    v.pos += m;
    return v.pos < static_cast<int>(sound.size());
}

}  // namespace

void synthesizeClicks(LentoCore &c) {
    const double sr = c.sampleRate;
    for (int k = 0; k < 3; ++k) {
        const ClickSpec &s = kSpecs[k];
        const int n = static_cast<int>(s.lengthMs * sr / 1000.0);
        std::vector<float> buf(n);
        for (int i = 0; i < n; ++i) {
            const double t = i / sr;
            const double env = (1.0 - std::exp(-t / 0.0004)) * std::exp(-t / (s.decayMs / 1000.0));
            const double tone = 0.7 * std::sin(2 * M_PI * s.freq * t) + 0.3 * std::sin(2 * M_PI * s.freq * 2.76 * t);
            buf[i] = static_cast<float>(s.gain * env * tone);
        }
        c.clickSounds[k] = std::move(buf);
    }
}

void addTrigger(LentoCore &c, int offset, int level) {
    if (c.triggerCount < kMaxTriggers) c.triggers[c.triggerCount++] = Trigger{offset, std::clamp(level, 0, 2)};
}

// Clicks whose source frame lies in [from, to), placed at the output sample where that frame plays.
void scheduleClicks(LentoCore &c, double from, double to, int baseOffset, int limit, double speed) {
    if (to <= from || c.clickFrames.empty() || speed <= 0) return;
    auto it = std::lower_bound(c.clickFrames.begin(), c.clickFrames.end(), from);
    for (; it != c.clickFrames.end() && *it < to; ++it) {
        const size_t i = static_cast<size_t>(it - c.clickFrames.begin());
        const int offset = std::min(limit - 1, baseOffset + static_cast<int>((*it - from) / speed));
        addTrigger(c, offset, c.clickLevels[i]);
    }
}

// One bar of clicks that continues the beat grid into the music starting at `at`.
bool beginCountIn(LentoCore &c, int64_t at) {
    c.countInRemaining = 0;
    c.inCountIn.store(false);
    const int n = std::min(c.countInBeats.load(), kMaxCountIn);
    if (n <= 0 || c.beatFrames.size() < 2) return false;
    const double p = static_cast<double>(at);
    auto it = std::lower_bound(c.beatFrames.begin(), c.beatFrames.end(), p);
    if (it == c.beatFrames.end()) return false;
    const size_t idx = static_cast<size_t>(it - c.beatFrames.begin());
    const double interval = idx > 0 ? *it - c.beatFrames[idx - 1] : c.beatFrames[idx + 1] - *it;
    if (interval <= 0) return false;
    double next = *it;
    if (next - p > interval) next -= std::floor((next - p) / interval) * interval;  // before the first beat
    const double s = c.appliedSpeed;
    const double beatOut = interval / s;
    for (int k = 0; k < n; ++k) c.countInTimes[k] = k * beatOut;
    c.countInClicks = n;
    c.countInElapsed = 0;
    c.countInRemaining = std::llround(n * beatOut - (next - p) / s);
    c.inCountIn.store(c.countInRemaining > 0);
    return c.countInRemaining > 0;
}

int renderCountIn(LentoCore &c, int frames) {
    const int n = static_cast<int>(std::min<int64_t>(frames, c.countInRemaining));
    for (int k = 0; k < c.countInClicks; ++k) {
        const double t = c.countInTimes[k] - static_cast<double>(c.countInElapsed);
        if (t >= 0 && t < n) addTrigger(c, static_cast<int>(t), k == 0 ? LENTO_CLICK_ACCENT : LENTO_CLICK_BEAT);
    }
    c.countInElapsed += n;
    c.countInRemaining -= n;
    c.inCountIn.store(c.countInRemaining > 0);
    return n;
}

void mixClicks(LentoCore &c, float *const *out, int frames) {
    const float volume = c.clickVolume.load();
    int kept = 0;
    for (int i = 0; i < c.voiceCount; ++i) {
        Voice v = c.voices[i];
        if (mixVoice(c, out, frames, 0, v, volume)) c.voices[kept++] = v;
    }
    c.voiceCount = kept;
    for (int i = 0; i < c.triggerCount; ++i) {
        const Trigger &t = c.triggers[i];
        if (t.level >= LENTO_CLICK_BEAT) {
            c.clickCounter.fetch_add(1);
            c.lastClickLevel.store(t.level);
        }
        Voice v{t.level, 0};
        if (mixVoice(c, out, frames, t.offset, v, volume) && c.voiceCount < kMaxVoices) c.voices[c.voiceCount++] = v;
    }
    c.triggerCount = 0;
}

}  // namespace lento

extern "C" {

int lento_set_clicks(LentoCore *core, const double *frames, const uint8_t *levels, int64_t count) {
    if (!core || count < 0 || (count > 0 && (!frames || !levels))) return -1;
    for (int64_t i = 0; i < count; ++i) {
        if (!std::isfinite(frames[i]) || levels[i] > LENTO_CLICK_ACCENT) return -1;
        if (i > 0 && frames[i] < frames[i - 1]) return -1;
    }
    std::lock_guard<std::mutex> guard(core->lock);
    try {
        core->clickFrames.assign(frames, frames + count);
        core->clickLevels.assign(levels, levels + count);
        core->beatFrames.clear();
        for (int64_t i = 0; i < count; ++i)
            if (levels[i] >= LENTO_CLICK_BEAT) core->beatFrames.push_back(frames[i]);
    } catch (...) {
        core->clickFrames.clear();
        core->clickLevels.clear();
        core->beatFrames.clear();
        return -1;
    }
    return 0;
}

void lento_set_click_mix(LentoCore *core, float volume, int click_only) {
    if (!core) return;
    core->clickVolume.store(std::isfinite(volume) ? std::clamp(volume, 0.0f, 1.0f) : 0.0f);
    core->clickOnly.store(click_only != 0);
}

void lento_set_count_in(LentoCore *core, int beats) {
    if (core) core->countInBeats.store(std::clamp(beats, 0, lento::kMaxCountIn));
}

int64_t lento_click_count(const LentoCore *core) { return core ? core->clickCounter.load() : 0; }
int lento_last_click_level(const LentoCore *core) { return core ? core->lastClickLevel.load() : 0; }
int lento_in_count_in(const LentoCore *core) { return core && core->inCountIn.load() ? 1 : 0; }

}  // extern "C"
