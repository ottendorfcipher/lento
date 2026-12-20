// Beat finding that follows tempo changes.
//
// 1. Onset strength: spectral flux over 48 log-spaced bands (bands rather than bins, so string
//    vibrato does not read as new notes), plus a separate low-band flux used to find bar lines.
// 2. Tempo: autocorrelation of the onset envelope, weighted by a log-normal tempo prior
//    (around 120 BPM, or tightly around a hint for halve/double/typed tempo).
// 3. Local tempo: the same estimate in 8 s windows every second, held near the overall tempo so it
//    follows rubato without jumping an octave.
// 4. Beats: dynamic programming (Ellis 2007) that rewards strong onsets and penalises gaps that
//    stray from the local beat period, then trims weak beats at the ends.
#include "core_internal.hpp"

#include <Accelerate/Accelerate.h>

#include <algorithm>
#include <cmath>
#include <limits>
#include <numeric>

namespace lento {

namespace {

constexpr double kHopSeconds = 512.0 / 44100.0;  // about 11.6 ms
constexpr double kWindowSeconds = 0.046;
constexpr int kBands = 48;
constexpr double kMinHz = 40.0, kMaxHz = 10000.0, kLowBandHz = 220.0;
constexpr double kDbRange = 80.0;
constexpr double kTightness = 80.0;
constexpr double kAutoCenterBpm = 120.0, kAutoOctaveStd = 1.0, kHintOctaveStd = 0.08;
constexpr double kLocalWindowSeconds = 8.0, kLocalStepSeconds = 1.0, kLocalOctaveStd = 0.2;
constexpr double kMinBpm = 30.0, kMaxBpm = 300.0;

struct Onsets {
    std::vector<float> env;   // onset strength, normalised
    std::vector<float> low;   // bass level (amplitude below kLowBandHz), for finding bar lines
    int hop = 0;
    double fps = 0;
};

struct FFT {
    explicit FFT(int log2n) : setup(vDSP_create_fftsetup(log2n, kFFTRadix2)) {}
    ~FFT() { if (setup) vDSP_destroy_fftsetup(setup); }
    FFT(const FFT &) = delete;
    FFT &operator=(const FFT &) = delete;
    FFTSetup setup;
};

double sq(double v) { return v * v; }

Onsets onsetStrength(const Planar &src, int64_t frames, double sr) {
    Onsets o;
    o.hop = std::max(64, static_cast<int>(std::lround(sr * kHopSeconds)));
    o.fps = sr / o.hop;
    int log2n = 0;
    while ((1 << log2n) < static_cast<int>(sr * kWindowSeconds)) ++log2n;
    const int nfft = 1 << log2n, half = nfft / 2;
    const int64_t count = frames / o.hop + 1;
    if (count < 4) return o;

    FFT fft(log2n);
    if (!fft.setup) return o;
    std::vector<float> window(nfft), frame(nfft), re(half), im(half), mag(half);
    vDSP_hann_window(window.data(), nfft, vDSP_HANN_NORM);

    std::vector<int> lo(kBands), hi(kBands);
    std::vector<char> isLow(kBands);
    const double maxHz = std::min(kMaxHz, sr * 0.45);
    for (int b = 0; b < kBands; ++b) {
        const double f0 = kMinHz * std::pow(maxHz / kMinHz, static_cast<double>(b) / kBands);
        const double f1 = kMinHz * std::pow(maxHz / kMinHz, static_cast<double>(b + 1) / kBands);
        lo[b] = std::min(half - 1, static_cast<int>(std::floor(f0 * nfft / sr)));
        hi[b] = std::min(half, std::max(lo[b] + 1, static_cast<int>(std::ceil(f1 * nfft / sr))));
        isLow[b] = f1 <= kLowBandHz;
    }

    std::vector<float> db(static_cast<size_t>(count) * kBands);
    o.low.assign(count, 0.0f);
    float maxDb = -std::numeric_limits<float>::infinity();
    const int chans = static_cast<int>(src.size());
    const float mixGain = 1.0f / static_cast<float>(chans);
    for (int64_t t = 0; t < count; ++t) {
        const int64_t start = t * o.hop - half;
        for (int i = 0; i < nfft; ++i) {
            const int64_t idx = start + i;
            float v = 0.0f;
            if (idx >= 0 && idx < frames)
                for (int ch = 0; ch < chans; ++ch) v += src[ch][idx];
            frame[i] = v * mixGain * window[i];
        }
        DSPSplitComplex z{re.data(), im.data()};
        vDSP_ctoz(reinterpret_cast<const DSPComplex *>(frame.data()), 2, &z, 1, half);
        vDSP_fft_zrip(fft.setup, &z, 1, log2n, FFT_FORWARD);
        z.imagp[0] = 0.0f;  // packed Nyquist term
        vDSP_zvmags(&z, 1, mag.data(), 1, half);
        float bass = 0.0f;
        for (int b = 0; b < kBands; ++b) {
            float e = 0.0f;
            for (int k = lo[b]; k < hi[b]; ++k) e += mag[k];
            if (isLow[b]) bass += e;
            const float d = 10.0f * std::log10(e + 1e-10f);
            db[t * kBands + b] = d;
            maxDb = std::max(maxDb, d);
        }
        o.low[t] = std::sqrt(bass);
    }

    const float floorDb = maxDb - static_cast<float>(kDbRange);
    o.env.assign(count, 0.0f);
    for (int64_t t = 1; t < count; ++t) {
        float sum = 0.0f;
        for (int b = 0; b < kBands; ++b) {
            const float rise = std::max(db[t * kBands + b], floorDb) - std::max(db[(t - 1) * kBands + b], floorDb);
            if (rise > 0) sum += rise;
        }
        o.env[t] = sum / kBands;
    }
    const double mean = std::accumulate(o.env.begin(), o.env.end(), 0.0) / count;
    double var = 0;
    for (float v : o.env) var += sq(v - mean);
    const double sd = std::sqrt(var / std::max<int64_t>(1, count - 1));
    if (!(sd > 1e-6)) {  // silence or a constant tone: nothing to find beats in
        o.env.clear();
        return o;
    }
    for (float &v : o.env) v = static_cast<float>(v / sd);
    return o;
}

// Beat period in envelope frames for env[from, to), or 0 if the span is too short.
double estimatePeriod(const std::vector<float> &env, int64_t from, int64_t to, double fps, double centerBpm,
                      double octaveStd, double minBpm, double maxBpm) {
    const int minLag = std::max(1, static_cast<int>(std::floor(fps * 60.0 / maxBpm)));
    const int maxLag = std::min(static_cast<int>(std::ceil(fps * 60.0 / minBpm)), static_cast<int>((to - from) / 2));
    if (maxLag <= minLag + 2) return 0;
    double mean = 0;
    for (int64_t t = from; t < to; ++t) mean += env[t];
    mean /= static_cast<double>(to - from);

    std::vector<double> score(maxLag + 2, -std::numeric_limits<double>::infinity());
    for (int lag = minLag; lag <= maxLag; ++lag) {
        double ac = 0;
        for (int64_t t = from; t + lag < to; ++t) ac += (env[t] - mean) * (env[t + lag] - mean);
        ac /= static_cast<double>(to - from - lag);
        const double bpm = 60.0 * fps / lag;
        score[lag] = ac * std::exp(-0.5 * sq(std::log2(bpm / centerBpm) / octaveStd));
    }
    int best = minLag;
    for (int lag = minLag; lag <= maxLag; ++lag)
        if (score[lag] > score[best]) best = lag;
    if (!(score[best] > 0)) return 0;
    double delta = 0;
    if (best > minLag && best < maxLag) {
        const double a = score[best - 1], b = score[best], c = score[best + 1];
        const double denom = a - 2 * b + c;
        if (denom < 0) delta = std::clamp(0.5 * (a - c) / denom, -0.5, 0.5);
    }
    return best + delta;
}

// Beat period at every envelope frame, re-estimated every second so the grid follows rubato.
std::vector<double> localPeriods(const std::vector<float> &env, double fps, double globalPeriod, bool hinted) {
    const int64_t count = static_cast<int64_t>(env.size());
    std::vector<double> period(count, globalPeriod);
    const int64_t w = static_cast<int64_t>(kLocalWindowSeconds * fps);
    const int64_t step = std::max<int64_t>(1, static_cast<int64_t>(kLocalStepSeconds * fps));
    if (count < w * 2) return period;
    const double globalBpm = 60.0 * fps / globalPeriod;
    std::vector<int64_t> centers;
    std::vector<double> values;
    for (int64_t c = w / 2; c + w / 2 <= count; c += step) {
        // Rubato range around the overall tempo; narrower when the user chose the tempo, so a
        // requested double or half tempo is not pulled back to the strongest pulse.
        double p = estimatePeriod(env, c - w / 2, c + w / 2, fps, globalBpm, kLocalOctaveStd,
                                  globalBpm * (hinted ? 0.8 : 0.6), globalBpm * (hinted ? 1.25 : 1.6));
        centers.push_back(c);
        values.push_back(p > 0 ? p : globalPeriod);
    }
    std::vector<double> smooth(values);
    for (size_t i = 1; i + 1 < values.size(); ++i) {
        double m[3] = {values[i - 1], values[i], values[i + 1]};
        std::sort(m, m + 3);
        smooth[i] = m[1];
    }
    for (int64_t t = 0; t < count; ++t) {
        auto it = std::lower_bound(centers.begin(), centers.end(), t);
        if (it == centers.begin()) { period[t] = smooth.front(); continue; }
        if (it == centers.end()) { period[t] = smooth.back(); continue; }
        const size_t i = static_cast<size_t>(it - centers.begin());
        const double u = static_cast<double>(t - centers[i - 1]) / static_cast<double>(centers[i] - centers[i - 1]);
        period[t] = smooth[i - 1] + u * (smooth[i] - smooth[i - 1]);
    }
    return period;
}

std::vector<double> gaussianSmooth(const std::vector<float> &env, double period) {
    const double sigma = std::max(0.5, period / 32.0);
    const int radius = static_cast<int>(std::ceil(sigma * 4));
    std::vector<double> kernel(2 * radius + 1);
    for (int i = -radius; i <= radius; ++i) kernel[i + radius] = std::exp(-0.5 * sq(i / sigma));
    const int64_t n = static_cast<int64_t>(env.size());
    std::vector<double> out(n, 0.0);
    for (int64_t t = 0; t < n; ++t) {
        double s = 0;
        for (int i = -radius; i <= radius; ++i) {
            const int64_t j = t + i;
            if (j >= 0 && j < n) s += env[j] * kernel[i + radius];
        }
        out[t] = s;
    }
    return out;
}

std::vector<int64_t> trackBeats(const std::vector<double> &local, const std::vector<double> &period) {
    const int64_t n = static_cast<int64_t>(local.size());
    std::vector<double> cs(n, 0.0);
    std::vector<int64_t> back(n, -1);
    const double thresh = 0.01 * *std::max_element(local.begin(), local.end());
    bool firstBeat = true;
    for (int64_t t = 0; t < n; ++t) {
        const double p = period[t];
        const int64_t lo = std::max<int64_t>(0, t - static_cast<int64_t>(std::lround(2 * p)));
        const int64_t hi = t - static_cast<int64_t>(std::lround(p / 2));
        double best = -std::numeric_limits<double>::infinity();
        int64_t arg = -1;
        for (int64_t prev = lo; prev <= hi; ++prev) {
            const double v = cs[prev] - kTightness * sq(std::log((t - prev) / p));
            if (v > best) { best = v; arg = prev; }
        }
        if (arg < 0) {
            cs[t] = local[t];
        } else {
            cs[t] = local[t] + best;
            back[t] = (firstBeat && local[t] < thresh) ? -1 : arg;
        }
        if (local[t] >= thresh) firstBeat = false;
    }
    std::vector<int64_t> peaks;
    for (int64_t t = 1; t + 1 < n; ++t)
        if (cs[t] > cs[t - 1] && cs[t] >= cs[t + 1]) peaks.push_back(t);
    if (peaks.empty()) return {};
    std::vector<double> vals;
    for (int64_t t : peaks) vals.push_back(cs[t]);
    std::nth_element(vals.begin(), vals.begin() + vals.size() / 2, vals.end());
    const double median = vals[vals.size() / 2];
    int64_t last = peaks.back();
    for (auto it = peaks.rbegin(); it != peaks.rend(); ++it)
        if (cs[*it] >= 0.5 * median) { last = *it; break; }

    std::vector<int64_t> beats;
    for (int64_t t = last; t >= 0; t = back[t]) beats.push_back(t);
    std::reverse(beats.begin(), beats.end());
    return beats;
}

// Drops weak beats at the start and end (silence, fade-outs).
std::vector<int64_t> trimBeats(const std::vector<int64_t> &beats, const std::vector<double> &local) {
    const size_t n = beats.size();
    if (n < 3) return beats;
    const double w[5] = {0.0, 0.5, 1.0, 0.5, 0.0};
    std::vector<double> smooth(n, 0.0);
    double energy = 0;
    for (size_t i = 0; i < n; ++i) {
        for (int k = -2; k <= 2; ++k) {
            const long j = static_cast<long>(i) + k;
            if (j >= 0 && j < static_cast<long>(n)) smooth[i] += w[k + 2] * local[beats[j]];
        }
        energy += sq(smooth[i]);
    }
    const double threshold = 0.5 * std::sqrt(energy / n);
    size_t first = 0, end = n;
    while (first < n && smooth[first] < threshold) ++first;
    while (end > first && smooth[end - 1] < threshold) --end;
    return std::vector<int64_t>(beats.begin() + first, beats.begin() + end);
}

}  // namespace

BeatResult detectBeats(const Planar &source, int64_t frames, double sampleRate, double hintBpm) {
    BeatResult r;
    if (source.empty() || frames <= 0 || sampleRate <= 0) return r;
    const Onsets o = onsetStrength(source, frames, sampleRate);
    const int64_t count = static_cast<int64_t>(o.env.size());
    if (count < static_cast<int64_t>(2 * o.fps)) return r;

    const bool hinted = hintBpm > 0;
    const double center = hinted ? std::clamp(hintBpm, kMinBpm, kMaxBpm) : kAutoCenterBpm;
    double period = estimatePeriod(o.env, 0, count, o.fps, center, hinted ? kHintOctaveStd : kAutoOctaveStd,
                                   hinted ? center * 0.8 : kMinBpm, hinted ? center * 1.25 : kMaxBpm);
    if (period <= 0) period = 60.0 * o.fps / center;

    const std::vector<double> periods = localPeriods(o.env, o.fps, period, hinted);
    const std::vector<double> local = gaussianSmooth(o.env, period);
    const std::vector<int64_t> beats = trimBeats(trackBeats(local, periods), local);

    for (int64_t t : beats) {
        float strength = 0.0f;
        for (int64_t j = std::max<int64_t>(0, t - 2); j <= std::min(count - 1, t + 2); ++j)
            strength = std::max(strength, o.low[j]);
        r.beats.push_back(static_cast<double>(t) * o.hop);
        r.strengths.push_back(strength);
    }
    if (r.beats.size() >= 2) {
        std::vector<double> gaps;
        for (size_t i = 1; i < r.beats.size(); ++i) gaps.push_back(r.beats[i] - r.beats[i - 1]);
        std::nth_element(gaps.begin(), gaps.begin() + gaps.size() / 2, gaps.end());
        r.bpm = 60.0 * sampleRate / gaps[gaps.size() / 2];
    }
    return r;
}

}  // namespace lento
