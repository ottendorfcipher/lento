// Shared between the player (lento_core.cpp) and the metronome (lento_clicks.cpp).
#pragma once

#include "lento_core.h"
#include "rubberband/RubberBandStretcher.h"

#include <array>
#include <atomic>
#include <memory>
#include <mutex>
#include <vector>

namespace lento {

constexpr int kMaxProcess = 8192;     // largest block handed to process() or retrieve()
constexpr int kMaxCountIn = 16;
constexpr int kMaxTriggers = 128;     // click starts within one render block
constexpr int kMaxVoices = 8;         // clicks ringing at once

using Planar = std::vector<std::vector<float>>;

struct Trigger {
    int offset;
    int level;
};

struct Voice {
    int level;
    int pos;
};

}  // namespace lento

struct LentoCore {
    LentoCore(double rate, int chans);

    const double sampleRate;
    const int channels;

    std::mutex lock;  // held by load and set_clicks; the renderer only try-locks it
    lento::Planar source;
    std::atomic<int64_t> frames{0};
    std::unique_ptr<RubberBand::RubberBandStretcher> stretcher;

    // Render-thread state (touched only with `lock` held).
    int64_t feedPos = 0;
    double playedPos = 0;
    int64_t padRemaining = 0;
    int64_t dropRemaining = 0;
    double appliedSpeed = 1.0;
    double appliedSemitones = 0.0;
    lento::Planar inScratch, dropScratch;
    std::vector<const float *> inPtrs;
    std::vector<float *> outPtrs, dropPtrs;

    // Control values (any thread).
    std::atomic<double> speed{1.0}, semitones{0.0};
    std::atomic<int64_t> loopStart{0}, loopEnd{0};
    std::atomic<bool> loopOn{false}, playing{false}, finished{false};
    std::atomic<int64_t> seekTo{-1};
    std::atomic<int64_t> position{0}, passes{0};

    // Metronome: schedule (guarded by `lock`), sounds, and render-thread state.
    std::vector<double> clickFrames;
    std::vector<uint8_t> clickLevels;
    std::vector<double> beatFrames;  // clicks at beat level or above, for the count-in
    std::array<std::vector<float>, 3> clickSounds;
    std::array<lento::Trigger, lento::kMaxTriggers> triggers{};
    int triggerCount = 0;
    std::array<lento::Voice, lento::kMaxVoices> voices{};
    int voiceCount = 0;
    int64_t countInRemaining = 0;
    int64_t countInElapsed = 0;
    int countInClicks = 0;
    std::array<double, lento::kMaxCountIn> countInTimes{};

    std::atomic<float> clickVolume{0.0f};
    std::atomic<bool> clickOnly{false};
    std::atomic<int> countInBeats{0};
    std::atomic<bool> countInPending{false};
    std::atomic<bool> inCountIn{false};
    std::atomic<int64_t> clickCounter{0};
    std::atomic<int> lastClickLevel{0};
};

namespace lento {

// lento_clicks.cpp
void synthesizeClicks(LentoCore &c);
void addTrigger(LentoCore &c, int offset, int level);
void scheduleClicks(LentoCore &c, double from, double to, int baseOffset, int limit, double speed);
bool beginCountIn(LentoCore &c, int64_t at);
int renderCountIn(LentoCore &c, int frames);
void mixClicks(LentoCore &c, float *const *out, int frames);

// lento_beats.cpp
struct BeatResult {
    std::vector<double> beats;
    std::vector<float> strengths;
    double bpm = 0;
};
BeatResult detectBeats(const Planar &source, int64_t frames, double sampleRate, double hintBpm);

}  // namespace lento
