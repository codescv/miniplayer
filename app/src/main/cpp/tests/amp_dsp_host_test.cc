// Host-side C++20 unit tests for the MiniPlayer Android Amp DSP core.
//
// Build & run from the repository root:
//   /usr/bin/g++ -std=c++20 -O2 -Wall -Wextra -pthread
//       app/src/main/cpp/tests/amp_dsp_host_test.cc
//       app/src/main/cpp/NamModelEngine.cc app/src/main/cpp/AmpSignalChain.cc
//       -o /tmp/amp_dsp_host_test
//   /tmp/amp_dsp_host_test [path/to/assets/tone]
//
// Exercises the exact NamModelEngine.cc / AmpSignalChain.cc /
// StereoSpscRingBuffer.h sources compiled into libminiplayer_amp.so.

#include <algorithm>
#include <atomic>
#include <cmath>
#include <complex>
#include <cstdint>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <functional>
#include <map>
#include <memory>
#include <random>
#include <string>
#include <thread>
#include <vector>

#include "../AmpSignalChain.h"
#include "../FullDuplexPull.h"
#include "../NamModelEngine.h"
#include "../PcmInputConvert.h"
#include "../StereoSpscRingBuffer.h"
#include "../UsbAudioDescriptors.h"

namespace fs = std::filesystem;
using namespace miniplayer::amp;

// MARK: - Minimal test harness

namespace {

int gChecks = 0;
int gFailures = 0;
int gTests = 0;
int gTestFailures = 0;
std::string gCurrentTest;

#define CHECK(cond)                                                            \
  do {                                                                         \
    ++gChecks;                                                                 \
    if (!(cond)) {                                                             \
      ++gFailures;                                                             \
      std::printf("    FAIL [%s] %s:%d: %s\n", gCurrentTest.c_str(), __FILE__, \
                  __LINE__, #cond);                                            \
    }                                                                          \
  } while (0)

#define CHECK_MSG(cond, ...)                                          \
  do {                                                                \
    ++gChecks;                                                        \
    if (!(cond)) {                                                    \
      ++gFailures;                                                    \
      std::printf("    FAIL [%s] %s:%d: %s -- ", gCurrentTest.c_str(), \
                  __FILE__, __LINE__, #cond);                         \
      std::printf(__VA_ARGS__);                                       \
      std::printf("\n");                                              \
    }                                                                 \
  } while (0)

void runTest(const char* name, const std::function<void()>& fn) {
  gCurrentTest = name;
  const int before = gFailures;
  const auto t0 = std::chrono::steady_clock::now();
  fn();
  const double ms = std::chrono::duration<double, std::milli>(
                        std::chrono::steady_clock::now() - t0)
                        .count();
  ++gTests;
  const bool ok = gFailures == before;
  if (!ok) ++gTestFailures;
  std::printf("[%s] %s (%.0f ms)\n", ok ? "PASS" : "FAIL", name, ms);
}

fs::path gAssetRoot;

std::vector<uint8_t> readBytes(const fs::path& p) {
  std::ifstream ifs(p, std::ios::binary);
  return std::vector<uint8_t>((std::istreambuf_iterator<char>(ifs)),
                              std::istreambuf_iterator<char>());
}

std::vector<fs::path> listFiles(const fs::path& dir, const std::string& ext) {
  std::vector<fs::path> out;
  if (!fs::exists(dir)) return out;
  for (const auto& e : fs::directory_iterator(dir)) {
    if (e.is_regular_file() && e.path().extension() == ext) out.push_back(e.path());
  }
  std::sort(out.begin(), out.end());
  return out;
}

bool allFinite(const std::vector<float>& v) {
  return std::all_of(v.begin(), v.end(), [](float x) { return std::isfinite(x); });
}

float peakAbs(const std::vector<float>& v) {
  float p = 0.0f;
  for (float x : v) p = std::max(p, std::fabs(x));
  return p;
}

std::vector<float> sineMix(int n, double sr, std::initializer_list<std::pair<double, double>> parts) {
  std::vector<float> out(static_cast<size_t>(n), 0.0f);
  for (int i = 0; i < n; ++i) {
    double s = 0.0;
    for (const auto& [amp, hz] : parts) s += amp * std::sin(2.0 * M_PI * hz * i / sr);
    out[i] = static_cast<float>(s);
  }
  return out;
}

/// Renders mono input through `chain` in fixed blocks (stereo out).
void renderBlocks(AmpSignalChain& chain, const std::vector<float>* inL, int total,
                  int block, std::vector<float>& outL, std::vector<float>& outR) {
  outL.assign(static_cast<size_t>(total), 0.0f);
  outR.assign(static_cast<size_t>(total), 0.0f);
  for (int off = 0; off < total; off += block) {
    const int n = std::min(block, total - off);
    chain.processStereo(inL ? inL->data() + off : nullptr, nullptr, outL.data() + off,
                        outR.data() + off, n);
  }
}

AmpChainParams cleanBypassParams() {
  AmpChainParams p;
  p.monitorEnabled = true;
  p.gateEnabled = false;
  p.driveEnabled = false;
  p.ampEnabled = false;
  p.cabEnabled = false;
  p.eqEnabled = false;
  p.compEnabled = false;
  p.spaceEnabled = false;
  return p;
}

// The original iOS non-Apple portable complex radix-2 FFT, kept verbatim as an
// independent oracle for the new precomputed-twiddle real FFT.
void iosRadix2FftOracle(std::vector<float>& re, std::vector<float>& im, bool inverse) {
  const int n = static_cast<int>(re.size());
  constexpr float kTwoPi = 6.28318530717958647692f;
  for (int i = 1, j = 0; i < n; ++i) {
    int bit = n >> 1;
    for (; j & bit; bit >>= 1) j ^= bit;
    j ^= bit;
    if (i < j) {
      std::swap(re[i], re[j]);
      std::swap(im[i], im[j]);
    }
  }
  for (int len = 2; len <= n; len <<= 1) {
    const float ang = (inverse ? kTwoPi : -kTwoPi) / static_cast<float>(len);
    const float wlenRe = std::cos(ang);
    const float wlenIm = std::sin(ang);
    for (int i = 0; i < n; i += len) {
      float wRe = 1.0f, wIm = 0.0f;
      const int half = len >> 1;
      for (int j = 0; j < half; ++j) {
        const float uRe = re[i + j];
        const float uIm = im[i + j];
        const float vRe = re[i + j + half] * wRe - im[i + j + half] * wIm;
        const float vIm = re[i + j + half] * wIm + im[i + j + half] * wRe;
        re[i + j] = uRe + vRe;
        im[i + j] = uIm + vIm;
        re[i + j + half] = uRe - vRe;
        im[i + j + half] = uIm - vIm;
        const float nextRe = wRe * wlenRe - wIm * wlenIm;
        wIm = wRe * wlenIm + wIm * wlenRe;
        wRe = nextRe;
      }
    }
  }
  if (inverse) {
    for (int i = 0; i < n; ++i) {
      re[i] /= static_cast<float>(n);
      im[i] /= static_cast<float>(n);
    }
  }
}

std::vector<double> directConvolution(const std::vector<float>& x, const std::vector<float>& h) {
  std::vector<double> y(x.size(), 0.0);
  for (size_t n = 0; n < x.size(); ++n) {
    double acc = 0.0;
    const size_t kMax = std::min(h.size(), n + 1);
    for (size_t k = 0; k < kMax; ++k) acc += static_cast<double>(h[k]) * x[n - k];
    y[n] = acc;
  }
  return y;
}

AuditionSource diSourceForFile(const std::string& stem) {
  if (stem == "di_jrock") return AuditionSource::BuiltInJRock;
  if (stem == "di_lead") return AuditionSource::BuiltInLead;
  if (stem == "di_blues") return AuditionSource::BuiltInBlues;
  return AuditionSource::BuiltInClean;
}

// MARK: - 1. FFT convolver exactness

void testRealFftMatchesNaiveDftAndIosOracle() {
  std::mt19937 rng(1234);
  std::uniform_real_distribution<float> dist(-1.0f, 1.0f);
  for (int trial = 0; trial < 8; ++trial) {
    std::vector<float> x(512);
    for (auto& v : x) v = dist(rng);
    std::vector<float> re(256), im(256);
    detail::realFft512Forward(x.data(), re.data(), im.data());

    // Naive double DFT.
    double maxErr = 0.0;
    for (int k = 0; k <= 256; ++k) {
      std::complex<double> acc(0.0, 0.0);
      for (int n = 0; n < 512; ++n) {
        acc += static_cast<double>(x[n]) * std::polar(1.0, -2.0 * M_PI * k * n / 512.0);
      }
      std::complex<double> got;
      if (k == 0) got = {re[0], 0.0};
      else if (k == 256) got = {im[0], 0.0};
      else got = {re[k], im[k]};
      maxErr = std::max(maxErr, std::abs(got - acc));
    }
    CHECK_MSG(maxErr < 2e-4, "naive DFT maxErr=%g", maxErr);

    // iOS portable complex radix-2 oracle.
    std::vector<float> oRe(x.begin(), x.end()), oIm(512, 0.0f);
    iosRadix2FftOracle(oRe, oIm, false);
    double oracleErr = std::max(std::fabs(re[0] - oRe[0]), std::fabs(im[0] - oRe[256]));
    for (int k = 1; k < 256; ++k) {
      oracleErr = std::max(oracleErr, static_cast<double>(std::fabs(re[k] - oRe[k])));
      oracleErr = std::max(oracleErr, static_cast<double>(std::fabs(im[k] - oIm[k])));
    }
    CHECK_MSG(oracleErr < 2e-4, "iOS oracle maxErr=%g", oracleErr);

    // Round trip: inverse(forward(x)) == 512 * x.
    std::vector<float> back(512);
    detail::realFft512Inverse(re.data(), im.data(), back.data());
    double rtErr = 0.0;
    for (int n = 0; n < 512; ++n) rtErr = std::max(rtErr, std::fabs(back[n] / 512.0 - x[n]));
    CHECK_MSG(rtErr < 1e-5, "round-trip maxErr=%g", rtErr);
  }
}

void testConvolverDeltaMatchesImpulseAcrossHeadAndTail() {
  const int irLen = 1600;
  std::vector<float> ir(irLen);
  for (int i = 0; i < irLen; ++i) ir[i] = std::exp(-i / 420.0f) * std::sin(i * 0.13f + 0.4f);
  const int n = 2048;
  std::vector<float> in(n, 0.0f), out(n, 0.0f);
  in[0] = 1.0f;
  IrCabinetConvolver conv;
  CHECK(conv.loadImpulse(ir));
  CHECK(conv.tailPartitionCount() == (irLen - 256 + 255) / 256);
  conv.process(in.data(), out.data(), n);
  float headErr = 0, tailErr = 0, postErr = 0;
  for (int i = 0; i < 256; ++i) headErr = std::max(headErr, std::fabs(out[i] - ir[i]));
  for (int i = 256; i < irLen; ++i) tailErr = std::max(tailErr, std::fabs(out[i] - ir[i]));
  for (int i = irLen; i < n; ++i) postErr = std::max(postErr, std::fabs(out[i]));
  CHECK_MSG(headErr < 1e-5f, "headErr=%g", headErr);
  CHECK_MSG(tailErr < 1e-4f, "tailErr=%g", tailErr);
  CHECK_MSG(postErr < 1e-5f, "postTailErr=%g", postErr);
}

void testConvolverRandomIrAllBlockSizesMatchesDirectConvolution() {
  std::mt19937 rng(42);
  std::uniform_real_distribution<float> dist(-1.0f, 1.0f);
  for (const int irLen : {3333, IrCabinetConvolver::kHeadSize +
                                    IrCabinetConvolver::kMaxPartitions *
                                        IrCabinetConvolver::kBlockSize}) {
    std::vector<float> ir(static_cast<size_t>(irLen));
    double l2 = 0.0;
    for (auto& v : ir) {
      v = dist(rng);
      l2 += static_cast<double>(v) * v;
    }
    for (auto& v : ir) v = static_cast<float>(v / std::sqrt(l2));  // unit-energy IR
    const int n = irLen + 4000;
    std::vector<float> x(static_cast<size_t>(n));
    for (auto& v : x) v = 0.5f * dist(rng);
    const std::vector<double> ref = directConvolution(x, ir);

    for (const int block : {1, 64, 100, 256, 480, 1024}) {
      if (irLen > 4000 && block != 1 && block != 480) continue;  // keep runtime bounded
      IrCabinetConvolver conv;
      CHECK(conv.loadImpulse(ir));
      std::vector<float> y(static_cast<size_t>(n), 0.0f);
      for (int off = 0; off < n; off += block) {
        const int len = std::min(block, n - off);
        conv.process(x.data() + off, y.data() + off, len);
      }
      double maxErr = 0.0;
      for (int i = 0; i < n; ++i) maxErr = std::max(maxErr, std::fabs(y[i] - ref[i]));
      CHECK_MSG(maxErr < 1e-4, "irLen=%d block=%d maxAbsErr=%g", irLen, block, maxErr);
      std::printf("    irLen=%d block=%4d maxAbsErr=%.3g\n", irLen, block, maxErr);
    }
  }
}

// MARK: - 2. All bundled TonePack assets

void testAllBundledNamModelsLoadAndRun() {
  const auto files = listFiles(gAssetRoot / "nam", ".nam");
  CHECK_MSG(files.size() == 64, "found %zu .nam files", files.size());
  int amps = 0, pedals = 0, fullRigs = 0;
  const std::vector<float> in = sineMix(256, 48000.0, {{0.2, 110.0}, {0.05, 440.0}});
  AmpSignalChain chain(48000.0, 256);
  for (const auto& f : files) {
    const std::string stem = f.stem().string();
    const bool isPedal = stem.rfind("pedal_", 0) == 0;
    if (isPedal) ++pedals;
    else if (stem.rfind("fullrig_", 0) == 0) ++fullRigs;
    else ++amps;

    const std::vector<uint8_t> bytes = readBytes(f);
    std::string err;
    auto model = NamModel::loadFromJsonBytes(bytes.data(), bytes.size(), 256, &err);
    CHECK_MSG(model != nullptr, "%s: %s", stem.c_str(), err.c_str());
    if (!model) continue;
    const NamMetadata& m = model->metadata();
    CHECK_MSG(m.architecture == "SlimmableContainer", "%s arch=%s", stem.c_str(),
              m.architecture.c_str());
    CHECK_MSG(m.isSlimmable, "%s not slimmable", stem.c_str());
    CHECK_MSG(m.weightCount > 0, "%s weightCount=%d", stem.c_str(), m.weightCount);
    std::vector<float> out(256, 0.0f);
    model->process(in.data(), out.data(), 256);
    CHECK_MSG(allFinite(out), "%s non-finite full-quality output", stem.c_str());
    model->setSlimRatio(0.25f);
    model->process(in.data(), out.data(), 256);
    CHECK_MSG(allFinite(out), "%s non-finite slim(0.25) output", stem.c_str());

    // Chain loaders: file path AND in-memory UTF-8 bytes.
    NamMetadata fm, bm;
    std::string fe, be;
    const bool fileOk = isPedal ? chain.loadPedalNamFile(f.string(), &fm, &fe)
                                : chain.loadAmpNamFile(f.string(), &fm, &fe);
    const bool bytesOk =
        isPedal ? chain.loadPedalNamJsonBytes(bytes.data(), bytes.size(), &bm, &be, -1.5f)
                : chain.loadAmpNamJsonBytes(bytes.data(), bytes.size(), &bm, &be, -1.5f);
    CHECK_MSG(fileOk, "%s file load: %s", stem.c_str(), fe.c_str());
    CHECK_MSG(bytesOk, "%s bytes load: %s", stem.c_str(), be.c_str());
    CHECK(fm.weightCount == bm.weightCount && fm.architecture == bm.architecture);
    chain.collectGarbage();
  }
  CHECK_MSG(amps == 44 && fullRigs == 4 && pedals == 16, "amps=%d fullRigs=%d pedals=%d",
            amps, fullRigs, pedals);
}

void testAllBundledIrsLoadFromFileAndBytes() {
  const auto files = listFiles(gAssetRoot / "ir", ".wav");
  CHECK_MSG(files.size() == 12, "found %zu IR files", files.size());
  AmpSignalChain chain(48000.0, 256);
  for (const auto& f : files) {
    const std::string stem = f.stem().string();
    std::string e1, e2;
    CHECK_MSG(chain.loadCabIrFile(f.string(), &e1), "%s file: %s", stem.c_str(), e1.c_str());
    const auto bytes = readBytes(f);
    CHECK_MSG(chain.loadCabIrWavBytes(bytes.data(), bytes.size(), &e2), "%s bytes: %s",
              stem.c_str(), e2.c_str());
    for (const double hostSr : {48000.0, 44100.0, 96000.0}) {
      IrCabinetConvolver conv;
      std::string e3;
      CHECK_MSG(conv.loadWavBytes(bytes.data(), bytes.size(), hostSr, &e3), "%s @%g: %s",
                stem.c_str(), hostSr, e3.c_str());
      CHECK(conv.lengthSamples() > IrCabinetConvolver::kHeadSize);
      std::vector<float> delta(16384, 0.0f), out(16384, 0.0f);
      delta[0] = 1.0f;
      conv.process(delta.data(), out.data(), 16384);
      double l2 = 0.0;
      for (float v : out) l2 += static_cast<double>(v) * v;
      l2 = std::sqrt(l2);
      CHECK(allFinite(out));
      // -10 dB L2 normalization applied to every WAV IR.
      CHECK_MSG(std::fabs(l2 - 0.31622777) < 0.31622777 * 0.02, "%s @%g L2=%g", stem.c_str(),
                hostSr, l2);
    }
    chain.collectGarbage();
  }
  std::string err;
  const std::vector<uint8_t> junk = {'R', 'I', 'F', 'F', 0, 0, 0, 0};
  CHECK(!chain.loadCabIrWavBytes(junk.data(), junk.size(), &err) && !err.empty());
}

void testAllBundledDiLoopsLoadAndAudition() {
  const auto files = listFiles(gAssetRoot / "di", ".wav");
  CHECK_MSG(files.size() == 4, "found %zu DI files", files.size());
  for (const auto& f : files) {
    const std::string stem = f.stem().string();
    const AuditionSource src = diSourceForFile(stem);
    for (const bool viaBytes : {false, true}) {
      AmpSignalChain chain(48000.0, 256);
      std::string err;
      bool ok;
      if (viaBytes) {
        const auto bytes = readBytes(f);
        ok = chain.loadAuditionSampleWavBytes(src, bytes.data(), bytes.size(), &err);
      } else {
        ok = chain.loadAuditionSampleFile(src, f.string(), &err);
      }
      CHECK_MSG(ok, "%s (%s): %s", stem.c_str(), viaBytes ? "bytes" : "file", err.c_str());
      AmpChainParams p;
      p.monitorEnabled = false;  // offline DI audition: no live input at all
      p.auditionSource = src;
      chain.updateParams(p);
      std::vector<float> l, r;
      renderBlocks(chain, nullptr, 48000, 192, l, r);
      CHECK(allFinite(l) && allFinite(r));
      CHECK_MSG(peakAbs(l) > 0.01f, "%s audition peak=%g", stem.c_str(), peakAbs(l));
      CHECK(peakAbs(l) <= 1.05f);
    }
  }
  AmpSignalChain chain(48000.0, 256);
  std::string err;
  const auto bytes = readBytes(files.empty() ? fs::path() : files[0]);
  CHECK(!chain.loadAuditionSampleWavBytes(AuditionSource::LiveInput, bytes.data(), bytes.size(),
                                          &err));
}

// MARK: - 3. Full chain presets & 5 drive modes

struct PresetCase {
  const char* name;
  const char* pedal;
  const char* amp;
  const char* ir;
  std::function<void(AmpChainParams&)> apply;
};

void testFullChainPresetsProduceFiniteLimitedStereo() {
  const std::vector<PresetCase> cases = {
      {"Mayer Solo", "pedal_klon_bb_stack", "amp_dumble_bluesy", "ir_fender_66_deluxe_c12na",
       [](AmpChainParams& p) {
         p.gateThresholdDb = -60; p.gateReleaseMs = 130;
         p.driveEnabled = true; p.driveMode = DriveMode::PedalNam; p.driveTone = 0.52f;
         p.pedalNamMix = 0.85f; p.pedalNamTone = 0.52f;
         p.ampInputTrimDb = 1.0f; p.ampOutputDb = -2.5f;
         p.cabHpfHz = 75; p.cabLpfHz = 8000;
         p.eqBassDb = 0.5f; p.eqMidDb = 1.8f; p.eqTrebleDb = 0.5f; p.eqPresenceDb = 0.6f;
         p.compEnabled = true; p.compThresholdDb = -19; p.compRatio = 2.3f;
         p.delayEnabled = true; p.delayPingPong = false; p.delayTimeMs = 340; p.delayFeedback = 0.22f;
         p.delayToneHz = 3200; p.delayMix = 0.13f;
         p.reverbDecay = 0.62f; p.reverbDamping = 0.5f; p.reverbMix = 0.22f;
       }},
      {"J-Rock Rhythm", "pedal_bd2_edge", "amp_jcm900_crunch", "ir_marsh_4x12_greenback",
       [](AmpChainParams& p) {
         p.gateThresholdDb = -50; p.gateReleaseMs = 80;
         p.driveEnabled = true; p.driveMode = DriveMode::PedalNam; p.driveLevelDb = 1.0f;
         p.pedalNamMix = 1.0f; p.pedalNamTone = 0.55f;
         p.ampInputTrimDb = 0.5f; p.ampOutputDb = 2.0f;
         p.cabHpfHz = 100; p.cabLpfHz = 8200;
         p.eqBassDb = -0.5f; p.eqMidDb = 2.0f; p.eqTrebleDb = 1.0f; p.eqPresenceDb = 1.5f;
         p.delayEnabled = false; p.reverbDecay = 0.4f; p.reverbDamping = 0.54f; p.reverbMix = 0.12f;
       }},
      {"J-Rock Solo", "pedal_rat_solo", "amp_jcm900_lead", "ir_marsh_4x12_greenback",
       [](AmpChainParams& p) {
         p.gateThresholdDb = -56; p.gateReleaseMs = 120;
         p.driveEnabled = true; p.driveMode = DriveMode::PedalNam; p.driveLevelDb = 1.0f;
         p.pedalNamInputDb = 0.5f; p.pedalNamMix = 1.0f; p.pedalNamTone = 0.48f;
         p.ampInputTrimDb = 0.5f; p.ampOutputDb = 3.0f;
         p.cabHpfHz = 85; p.cabLpfHz = 7000; p.eqMidDb = 3.0f; p.eqPresenceDb = 0.5f;
         p.delayEnabled = true; p.delayPingPong = false; p.delayTimeMs = 320; p.delayFeedback = 0.22f;
         p.delayToneHz = 3200; p.delayMix = 0.15f;
         p.reverbDecay = 0.56f; p.reverbDamping = 0.54f; p.reverbMix = 0.2f;
       }},
  };
  const int total = 24000;
  const std::vector<float> in = sineMix(total, 48000.0, {{0.12, 220.0}, {0.05, 330.0}});
  for (const auto& c : cases) {
    AmpSignalChain chain(48000.0, 256);
    std::string e1, e2, e3;
    CHECK_MSG(chain.loadPedalNamFile((gAssetRoot / "nam" / (std::string(c.pedal) + ".nam")).string(),
                                     nullptr, &e1), "%s pedal: %s", c.name, e1.c_str());
    CHECK_MSG(chain.loadAmpNamFile((gAssetRoot / "nam" / (std::string(c.amp) + ".nam")).string(),
                                   nullptr, &e2), "%s amp: %s", c.name, e2.c_str());
    CHECK_MSG(chain.loadCabIrFile((gAssetRoot / "ir" / (std::string(c.ir) + ".wav")).string(), &e3),
              "%s ir: %s", c.name, e3.c_str());
    AmpChainParams p;
    p.monitorEnabled = true;
    c.apply(p);
    chain.updateParams(p);
    std::vector<float> l, r;
    renderBlocks(chain, &in, total, 64, l, r);
    const float pk = std::max(peakAbs(l), peakAbs(r));
    CHECK(allFinite(l) && allFinite(r));
    CHECK_MSG(pk > 0.01f, "%s peak=%g", c.name, pk);
    CHECK_MSG(pk <= 1.05f, "%s peak=%g", c.name, pk);
    const auto tel = chain.drainRenderTelemetry();
    CHECK(tel.ampLoaded && tel.pedalLoaded && tel.cabLoaded && tel.irTailPartitions > 0);
    std::printf("    %-14s peak=%.3f\n", c.name, pk);
  }
}

void testAllFiveDriveModesFiniteAndDistinct() {
  const int total = 9600;
  const std::vector<float> in = sineMix(total, 48000.0, {{0.25, 196.0}, {0.08, 587.0}});
  const std::vector<std::pair<DriveMode, const char*>> modes = {
      {DriveMode::BuiltInTS808, "TS808"}, {DriveMode::BuiltInBD2, "BD2"},
      {DriveMode::BuiltInRAT, "RAT"}, {DriveMode::BuiltInCleanBoost, "CleanBoost"},
      {DriveMode::PedalNam, "PedalNam"}};
  std::vector<std::vector<float>> outs;
  for (const auto& [mode, name] : modes) {
    AmpSignalChain chain(48000.0, 256);
    if (mode == DriveMode::PedalNam) {
      std::string err;
      CHECK_MSG(chain.loadPedalNamFile((gAssetRoot / "nam" / "pedal_ts9_hot.nam").string(),
                                       nullptr, &err), "pedal: %s", err.c_str());
    }
    AmpChainParams p = cleanBypassParams();
    p.driveEnabled = true;
    p.driveMode = mode;
    p.driveAmount = 0.7f;
    p.driveTone = 0.5f;
    p.pedalNamTone = 0.65f;
    p.pedalNamMix = 0.9f;
    chain.updateParams(p);
    std::vector<float> l, r;
    renderBlocks(chain, &in, total, 64, l, r);
    CHECK_MSG(allFinite(l), "%s non-finite", name);
    CHECK_MSG(peakAbs(l) > 0.01f, "%s peak=%g", name, peakAbs(l));
    outs.push_back(l);
  }
  for (size_t a = 0; a < outs.size(); ++a) {
    for (size_t b = a + 1; b < outs.size(); ++b) {
      double diff = 0.0, ref = 0.0;
      for (int i = total / 2; i < total; ++i) {
        diff += std::pow(outs[a][i] - outs[b][i], 2.0);
        ref += std::pow(outs[a][i], 2.0);
      }
      const double rel = std::sqrt(diff / std::max(ref, 1e-12));
      CHECK_MSG(rel > 0.02, "%s vs %s too similar (rel=%g)", modes[a].second, modes[b].second,
                rel);
    }
  }
}

void testSectionPanLevelAndTunerMute() {
  const int total = 9600;
  const std::vector<float> in = sineMix(total, 48000.0, {{0.2, 330.0}});
  AmpSignalChain chain(48000.0, 256);
  AmpChainParams p = cleanBypassParams();
  p.sectionPan = -1.0f;
  chain.updateParams(p);
  std::vector<float> l, r;
  renderBlocks(chain, &in, total, 64, l, r);
  float pl = 0, pr = 0;
  for (int i = total / 2; i < total; ++i) {
    pl = std::max(pl, std::fabs(l[i]));
    pr = std::max(pr, std::fabs(r[i]));
  }
  CHECK_MSG(pl > 0.2f && pr < 1e-3f, "hard-left pan L=%g R=%g", pl, pr);
  p.sectionPan = 0.0f;
  p.sectionLevelOffsetDb = -6.0f;
  chain.updateParams(p);
  renderBlocks(chain, &in, total, 64, l, r);
  float pk = 0;
  for (int i = total / 2; i < total; ++i) pk = std::max(pk, std::fabs(l[i]));
  CHECK_MSG(std::fabs(pk - 0.2f * 0.501187f) < 0.01f, "-6 dB section trim peak=%g", pk);
}

// MARK: - 4. HotSwapSlot crossfade & GC

void testHotSwapRapidSwapsStayFiniteAndReclaim() {
  const auto namDir = gAssetRoot / "nam";
  const std::vector<std::string> amps = {"amp_ac30_crunch", "amp_plexi_hot", "amp_twin_vib",
                                         "fullrig_mayer_trio_3in1", "amp_evh5153_red"};
  const std::vector<std::string> irs = {"ir_mesa_os_v30", "ir_roland_jc120",
                                        "ir_vox_64_ac30_blue"};
  const std::vector<std::string> pedals = {"pedal_ts9_mid", "pedal_fuzz_ge"};
  std::vector<std::vector<uint8_t>> ampBytes;
  for (const auto& a : amps) ampBytes.push_back(readBytes(namDir / (a + ".nam")));

  AmpSignalChain chain(48000.0, 256);
  AmpChainParams p;
  p.monitorEnabled = true;
  p.driveEnabled = true;
  p.driveMode = DriveMode::PedalNam;
  chain.updateParams(p);
  const int blocks = 400, block = 64;
  const std::vector<float> in = sineMix(blocks * block, 48000.0, {{0.15, 147.0}, {0.05, 440.0}});
  std::vector<float> l(block), r(block), all;
  all.reserve(static_cast<size_t>(blocks * block));
  int swaps = 0;
  uint32_t xfadeCallbacks = 0;
  for (int b = 0; b < blocks; ++b) {
    if (b % 9 == 0) {
      const auto& bytes = ampBytes[static_cast<size_t>(swaps) % ampBytes.size()];
      CHECK(chain.loadAmpNamJsonBytes(bytes.data(), bytes.size(), nullptr, nullptr,
                                      (swaps % 2) ? 1.5f : -1.5f));
      ++swaps;
    }
    if (b % 14 == 0) {
      CHECK(chain.loadCabIrFile((gAssetRoot / "ir" / (irs[(b / 14) % irs.size()] + ".wav")).string()));
    }
    if (b % 23 == 0) {
      CHECK(chain.loadPedalNamFile((namDir / (pedals[(b / 23) % pedals.size()] + ".nam")).string()));
    }
    if (b == 200) chain.clearAmpNam();  // fall back to analytical amp mid-stream
    if (b % 31 == 0) chain.collectGarbage();
    chain.processStereo(in.data() + b * block, nullptr, l.data(), r.data(), block);
    all.insert(all.end(), l.begin(), l.end());
    if (b % 50 == 49) xfadeCallbacks += chain.drainRenderTelemetry().xfadeCallbacks;
  }
  xfadeCallbacks += chain.drainRenderTelemetry().xfadeCallbacks;
  chain.collectGarbage();
  CHECK(allFinite(all));
  CHECK_MSG(peakAbs(all) <= 1.05f, "peak=%g", peakAbs(all));
  float maxStep = 0.0f;
  for (size_t i = 1; i < all.size(); ++i) maxStep = std::max(maxStep, std::fabs(all[i] - all[i - 1]));
  CHECK_MSG(maxStep < 0.9f, "discontinuity maxStep=%g", maxStep);
  CHECK_MSG(xfadeCallbacks > 0, "no crossfade callbacks recorded");

  // 40 swaps without GC overflow the 32-slot retire ring; must stay safe.
  for (int i = 0; i < 40; ++i) {
    CHECK(chain.loadCabIrFile((gAssetRoot / "ir" / (irs[i % irs.size()] + ".wav")).string()));
    chain.processStereo(in.data(), nullptr, l.data(), r.data(), block);
    chain.processStereo(in.data(), nullptr, l.data(), r.data(), block);
  }
  chain.collectGarbage();
  CHECK(allFinite(l));
  std::printf("    swaps=%d xfadeCallbacks=%u maxStep=%.3f\n", swaps, xfadeCallbacks, maxStep);
}

void testSampleRateAdaptedNamAndPrepare() {
  const auto namPath = (gAssetRoot / "nam" / "amp_jcm800_crunch.nam").string();
  for (const double sr : {44100.0, 96000.0}) {
    AmpSignalChain chain(sr, 1024);
    CHECK(chain.loadAmpNamFile(namPath));
    AmpChainParams p = cleanBypassParams();
    p.ampEnabled = true;
    chain.updateParams(p);
    const std::vector<float> in = sineMix(static_cast<int>(sr / 2), sr, {{0.2, 220.0}});
    std::vector<float> l, r;
    renderBlocks(chain, &in, static_cast<int>(in.size()), 100, l, r);
    CHECK(allFinite(l));
    CHECK(peakAbs(l) > 0.01f);
    CHECK(chain.peekRenderTelemetry().ampResampling);
  }
  // Recorded DI survives prepare() at a new rate.
  AmpSignalChain chain(48000.0, 256);
  AmpChainParams p = cleanBypassParams();
  p.recordDI = true;
  chain.updateParams(p);
  const std::vector<float> in = sineMix(48000, 48000.0, {{0.3, 220.0}});
  std::vector<float> l, r;
  renderBlocks(chain, &in, 48000, 256, l, r);
  const float secs = chain.readMeters().recordedDISeconds;
  CHECK_MSG(std::fabs(secs - 1.0f) < 0.01f, "recorded=%g", secs);
  chain.prepare(44100.0, 1024);
  CHECK(std::fabs(chain.readMeters().recordedDISeconds - 1.0f) < 0.01f);
  chain.clearRecordedDI();
  CHECK(chain.readMeters().recordedDISeconds == 0.0f);
}

void testSyntheticLinearNamExactAndAdversarialJson() {
  const std::string json = R"({"version":"0.5.4","architecture":"Linear",
    "config":{"receptive_field":2,"bias":true},"weights":[0.25,0.5,0.1],"sample_rate":48000})";
  std::string err;
  auto m = NamModel::loadFromJsonBytes(reinterpret_cast<const uint8_t*>(json.data()),
                                       json.size(), 64, &err);
  CHECK_MSG(m != nullptr, "%s", err.c_str());
  if (m) {
    const float in[5] = {1.0f, 2.0f, -1.0f, 0.0f, 0.5f};
    const float expect[5] = {0.6f, 1.35f, 0.1f, -0.15f, 0.35f};
    float out[5] = {};
    m->process(in, out, 5);
    for (int i = 0; i < 5; ++i) CHECK_MSG(std::fabs(out[i] - expect[i]) < 1e-5f, "i=%d", i);
  }
  // UTF-8 BOM tolerated.
  const std::string bom = "\xEF\xBB\xBF" + json;
  CHECK(NamModel::loadFromJsonBytes(reinterpret_cast<const uint8_t*>(bom.data()), bom.size(), 64,
                                    nullptr) != nullptr);
  std::string deep(200, '[');
  CHECK(NamModel::loadFromJsonBytes(reinterpret_cast<const uint8_t*>(deep.data()), deep.size(),
                                    64, &err) == nullptr);
  CHECK(NamModel::loadFromJsonBytes(nullptr, 0, 64, &err) == nullptr);
}

// MARK: - 5. YIN chromatic tuner

void testYinTunerDetectsOpenStrings() {
  struct Case { double hz; int midi; };
  for (const Case c : {Case{82.4069, 40}, Case{110.0, 45}, Case{329.63, 64}}) {
    AmpSignalChain chain(48000.0, 512);
    AmpChainParams p;
    p.monitorEnabled = false;
    p.tunerMute = true;
    chain.updateParams(p);
    const std::vector<float> in = sineMix(4096, 48000.0, {{0.35, c.hz}});
    std::vector<float> l, r;
    renderBlocks(chain, &in, 4096, 512, l, r);
    const TunerReading t = chain.computeTunerReading();
    CHECK_MSG(t.valid, "%.2f Hz invalid", c.hz);
    CHECK_MSG(t.midiNote == c.midi, "%.2f Hz midi=%d", c.hz, t.midiNote);
    CHECK_MSG(std::fabs(t.frequencyHz - c.hz) < 0.5, "%.2f Hz got %.3f", c.hz, t.frequencyHz);
    CHECK_MSG(std::fabs(t.centsOffset) < 4.0f, "%.2f Hz cents=%.2f", c.hz, t.centsOffset);
    CHECK_MSG(peakAbs(l) < 1e-6f && peakAbs(r) < 1e-6f, "tunerMute leak %g", peakAbs(l));
    std::printf("    %.4f Hz -> %.3f Hz midi=%d cents=%+.2f conf=%.2f\n", c.hz, t.frequencyHz,
                t.midiNote, t.centsOffset, t.confidence);
  }
  AmpSignalChain quiet(48000.0, 512);
  CHECK(!quiet.computeTunerReading().valid);
}

// MARK: - 6. Lock-free StereoSpscRingBuffer

void testRingBufferPrimingTransferUnderrunAndDrift() {
  auto ring = std::make_unique<StereoSpscRingBuffer>();
  ring->reset(128, 128 * 2 + 256);
  float ramp[4096], rampR[4096];
  for (int i = 0; i < 4096; ++i) {
    ramp[i] = static_cast<float>(i + 1);
    rampR[i] = -static_cast<float>(i + 1);
  }
  float l[1024], r[1024];
  // Priming.
  CHECK(ring->pullForOutput(l, r, 64) == StereoSpscRingBuffer::PullResult::Priming);
  CHECK(l[0] == 0.0f && r[63] == 0.0f);
  ring->write(ramp, rampR, 100);
  CHECK(ring->pullForOutput(l, r, 64) == StereoSpscRingBuffer::PullResult::Priming);
  CHECK(ring->availableToRead() == 100);
  ring->write(ramp + 100, rampR + 100, 28);
  CHECK(ring->pullForOutput(l, r, 64) == StereoSpscRingBuffer::PullResult::Ok);
  CHECK(ring->isPrimed());
  CHECK(l[0] == 1.0f && l[63] == 64.0f && r[63] == -64.0f);
  // Steady-state transfer with continuity.
  int next = 128;
  float expect = 65.0f;
  bool continuous = true;
  for (int it = 0; it < 50; ++it) {
    ring->write(ramp + next, rampR + next, 64);
    next += 64;
    CHECK(ring->pullForOutput(l, r, 64) == StereoSpscRingBuffer::PullResult::Ok);
    for (int i = 0; i < 64; ++i) {
      if (l[i] != expect || r[i] != -expect) continuous = false;
      expect += 1.0f;
    }
  }
  CHECK(continuous);
  CHECK(ring->availableToRead() == 64);
  CHECK(ring->underrunCount() == 0 && ring->overrunCount() == 0);
  // Underrun: 64 available, 128 requested -> fade tail + zero fill + re-prime.
  // Pending frames hold values expect .. expect + 63.
  CHECK(ring->pullForOutput(l, r, 128) == StereoSpscRingBuffer::PullResult::Underrun);
  CHECK(ring->underrunCount() == 1);
  CHECK(!ring->isPrimed());
  CHECK(l[0] == expect && l[47] == expect + 47.0f);  // untouched pre-fade samples
  CHECK(l[63] == 0.0f && r[63] == 0.0f);              // fade reaches zero
  CHECK(l[56] < expect + 56.0f && l[56] > 0.0f);      // mid-fade attenuated
  bool zeroTail = true;
  for (int i = 64; i < 128; ++i) zeroTail &= (l[i] == 0.0f && r[i] == 0.0f);
  CHECK(zeroTail);
  // Clock-drift trimming.
  ring->reset(128, 512);
  ring->write(ramp, rampR, 128);
  CHECK(ring->pullForOutput(l, r, 64) == StereoSpscRingBuffer::PullResult::Ok);
  ring->write(ramp + 128, rampR + 128, 600);  // 664 buffered > maxFill 512
  CHECK(ring->pullForOutput(l, r, 64) == StereoSpscRingBuffer::PullResult::Ok);
  CHECK(ring->overrunCount() == 1);
  CHECK(ring->availableToRead() == 64);  // trimmed to prime (128) then read 64
  // Newest 128 frames kept: write positions 600..727 -> values 601..728.
  CHECK_MSG(l[0] == 601.0f, "first kept frame %g", l[0]);
  // Producer overflow drops excess safely.
  ring->reset(128, 512);
  std::vector<float> big(20000, 0.5f);
  CHECK(ring->write(big.data(), big.data(), 20000) == StereoSpscRingBuffer::kCapacity);
  CHECK(ring->producerDropCount() == 1);
  CHECK(ring->availableToWrite() == 0);
}

void testRingBufferThreadedSpscStress() {
  auto ring = std::make_unique<StereoSpscRingBuffer>();
  ring->reset(256, 16000);
  constexpr uint32_t kTotal = 2'000'000;
  std::atomic<bool> done{false};
  std::thread producer([&] {
    std::mt19937 rng(7);
    std::vector<float> l(1024), r(1024);
    uint32_t sent = 0;
    while (sent < kTotal) {
      const uint32_t n = std::min<uint32_t>(1 + rng() % 700, kTotal - sent);
      for (uint32_t i = 0; i < n; ++i) {
        l[i] = static_cast<float>((sent + i) % 1000003);
        r[i] = -l[i];
      }
      uint32_t w = 0;
      while (w < n) {
        // Only offer what fits so the drop counter must stay at zero.
        const uint32_t space = std::min(ring->availableToWrite(), n - w);
        if (space == 0) {
          std::this_thread::yield();
          continue;
        }
        w += ring->write(l.data() + w, r.data() + w, space);
      }
      sent += n;
    }
    done.store(true);
  });
  std::mt19937 rng(9);
  std::vector<float> l(1024), r(1024);
  uint32_t got = 0;
  bool ordered = true;
  while (got < kTotal) {
    const uint32_t n = 1 + rng() % 900;
    const uint32_t k = ring->read(l.data(), r.data(), n);
    for (uint32_t i = 0; i < k; ++i) {
      const float e = static_cast<float>((got + i) % 1000003);
      if (l[i] != e || r[i] != -e) ordered = false;
    }
    got += k;
    if (k == 0) std::this_thread::yield();
  }
  producer.join();
  CHECK(ordered);
  CHECK(got == kTotal);
  CHECK(ring->producerDropCount() == 0);
}

void testRenderTelemetryRecordsAndDrains() {
  AmpSignalChain chain(48000.0, 256);
  chain.recordRenderCallbackTiming(64, 100000, 2000, 0, 1333333);
  chain.recordRenderCallbackTiming(64, 2000000, 2000, 1, 5000000);  // overrun + late + pull err
  const auto t = chain.drainRenderTelemetry();
  CHECK(t.callbackCount == 2 && t.overrunCount == 1 && t.lateGapCount == 1);
  CHECK(t.pullErrorCount == 1 && t.lastPullStatus == 1 && t.minFrames == 64);
  CHECK(t.dspOptimized);
  const auto t2 = chain.peekRenderTelemetry();
  CHECK(t2.callbackCount == 0 && t2.lifetimeCallbacks == 2 && t2.lifetimeOverruns == 1);
  chain.resetRenderTelemetry();
  CHECK(chain.peekRenderTelemetry().lifetimeCallbacks == 0);
}

void testPcmInputConvertersAllFormatsAndChannelLayouts() {
  float outL[4] = {};
  float outR[4] = {};

  // 1. PCM_FLOAT mono + stereo with frameOffset
  const float fMono[4] = {-0.5f, 0.25f, 0.75f, -1.0f};
  CHECK(deinterleaveInputToStereoFloat(InputSampleFormat::PcmFloat, fMono, 1, 2, 1, outL, outR));
  CHECK(std::fabs(outL[0] - 0.25f) < 1e-6f && std::fabs(outR[0] - 0.25f) < 1e-6f);
  CHECK(std::fabs(outL[1] - 0.75f) < 1e-6f && std::fabs(outR[1] - 0.75f) < 1e-6f);

  const float fQuad[8] = {0.1f, -0.2f, 0.9f, 0.9f, -0.4f, 0.6f, 0.8f, 0.8f};
  CHECK(deinterleaveInputToStereoFloat(InputSampleFormat::PcmFloat, fQuad, 0, 2, 4, outL, outR));
  CHECK(std::fabs(outL[0] - 0.1f) < 1e-6f && std::fabs(outR[0] - (-0.2f)) < 1e-6f);
  CHECK(std::fabs(outL[1] - (-0.4f)) < 1e-6f && std::fabs(outR[1] - 0.6f) < 1e-6f);

  // 2. PCM_I16 stereo
  const int16_t i16Stereo[6] = {0, 0, 16384, -32768, -16384, 32767};
  CHECK(deinterleaveInputToStereoFloat(InputSampleFormat::PcmI16, i16Stereo, 1, 2, 2, outL, outR));
  CHECK(std::fabs(outL[0] - 0.5f) < 1e-5f && std::fabs(outR[0] - (-1.0f)) < 1e-5f);
  CHECK(std::fabs(outL[1] - (-0.5f)) < 1e-5f && std::fabs(outR[1] - (32767.0f / 32768.0f)) < 1e-5f);

  // 3. PCM_I24_PACKED little-endian mono (+0.5 = 0x400000, -1.0 = 0x800000, -0.5 = 0xC00000)
  const uint8_t i24Mono[9] = {
      0x00, 0x00, 0x40,  // +0.5
      0x00, 0x00, 0x80,  // -1.0
      0x00, 0x00, 0xC0,  // -0.5
  };
  CHECK(deinterleaveInputToStereoFloat(InputSampleFormat::PcmI24Packed, i24Mono, 0, 3, 1, outL, outR));
  CHECK(std::fabs(outL[0] - 0.5f) < 1e-6f && std::fabs(outR[0] - 0.5f) < 1e-6f);
  CHECK(std::fabs(outL[1] - (-1.0f)) < 1e-6f && std::fabs(outR[1] - (-1.0f)) < 1e-6f);
  CHECK(std::fabs(outL[2] - (-0.5f)) < 1e-6f && std::fabs(outR[2] - (-0.5f)) < 1e-6f);

  // 4. PCM_I32 stereo
  const int32_t i32Stereo[4] = {1073741824, -1073741824, INT32_MIN, 0};
  CHECK(deinterleaveInputToStereoFloat(InputSampleFormat::PcmI32, i32Stereo, 0, 2, 2, outL, outR));
  CHECK(std::fabs(outL[0] - 0.5f) < 1e-6f && std::fabs(outR[0] - (-0.5f)) < 1e-6f);
  CHECK(std::fabs(outL[1] - (-1.0f)) < 1e-6f && std::fabs(outR[1]) < 1e-6f);

  // 5. Invalid args / Unspecified rejected safely
  CHECK(!deinterleaveInputToStereoFloat(InputSampleFormat::Unspecified, fMono, 0, 2, 1, outL, outR));
  CHECK(!deinterleaveInputToStereoFloat(InputSampleFormat::PcmFloat, nullptr, 0, 2, 1, outL, outR));
  CHECK(!deinterleaveInputToStereoFloat(InputSampleFormat::PcmFloat, fMono, -1, 2, 1, outL, outR));
}

void testPcmOutputEncodersAllFormatsAndChannelLayouts() {
  const float inL[3] = {0.5f, -1.0f, 1.5f};   // 1.5f tests clamping
  const float inR[3] = {-0.5f, 0.25f, -2.0f}; // -2.0f tests clamping

  // 1. PCM_FLOAT stereo + mono + quad + dstFrameOffset
  float fOut[12] = {};
  CHECK(interleaveStereoFloatToOutput(InputSampleFormat::PcmFloat, inL, inR, 2, 2, fOut, 1));
  CHECK(std::fabs(fOut[0]) < 1e-6f && std::fabs(fOut[1]) < 1e-6f);
  CHECK(std::fabs(fOut[2] - 0.5f) < 1e-6f && std::fabs(fOut[3] - (-0.5f)) < 1e-6f);
  CHECK(std::fabs(fOut[4] - (-1.0f)) < 1e-6f && std::fabs(fOut[5] - 0.25f) < 1e-6f);

  float fMono[3] = {};
  CHECK(interleaveStereoFloatToOutput(InputSampleFormat::PcmFloat, inL, inR, 2, 1, fMono, 0));
  CHECK(std::fabs(fMono[0] - 0.0f) < 1e-6f && std::fabs(fMono[1] - (-0.375f)) < 1e-6f);

  float fQuad[8] = {9, 9, 9, 9, 9, 9, 9, 9};
  CHECK(interleaveStereoFloatToOutput(InputSampleFormat::PcmFloat, inL, inR, 2, 4, fQuad, 0));
  CHECK(std::fabs(fQuad[0] - 0.5f) < 1e-6f && std::fabs(fQuad[1] - (-0.5f)) < 1e-6f);
  CHECK(fQuad[2] == 0.0f && fQuad[3] == 0.0f && fQuad[6] == 0.0f && fQuad[7] == 0.0f);

  // 2. PCM_I16 stereo + clamping
  int16_t i16Out[6] = {};
  CHECK(interleaveStereoFloatToOutput(InputSampleFormat::PcmI16, inL, inR, 3, 2, i16Out, 0));
  CHECK(std::abs(i16Out[0] - 16384) <= 1 && std::abs(i16Out[1] - (-16384)) <= 1);
  CHECK(i16Out[2] <= -32767 && std::abs(i16Out[3] - 8192) <= 1);
  CHECK(i16Out[4] == 32767 && i16Out[5] <= -32767);

  // 3. PCM_I24_PACKED stereo round-trip + clamping
  uint8_t i24Out[18] = {};
  CHECK(interleaveStereoFloatToOutput(InputSampleFormat::PcmI24Packed, inL, inR, 3, 2, i24Out, 0));
  float rtL[3] = {}, rtR[3] = {};
  CHECK(deinterleaveInputToStereoFloat(InputSampleFormat::PcmI24Packed, i24Out, 0, 3, 2, rtL, rtR));
  CHECK(std::fabs(rtL[0] - 0.5f) < 1e-5f && std::fabs(rtR[0] - (-0.5f)) < 1e-5f);
  CHECK(std::fabs(rtL[1] - (-1.0f)) < 1e-5f && std::fabs(rtR[1] - 0.25f) < 1e-5f);
  CHECK(std::fabs(rtL[2] - 1.0f) < 1e-5f && std::fabs(rtR[2] - (-1.0f)) < 1e-5f);

  // 4. PCM_I32 stereo round-trip + clamping
  int32_t i32Out[6] = {};
  CHECK(interleaveStereoFloatToOutput(InputSampleFormat::PcmI32, inL, inR, 3, 2, i32Out, 0));
  CHECK(deinterleaveInputToStereoFloat(InputSampleFormat::PcmI32, i32Out, 0, 3, 2, rtL, rtR));
  CHECK(std::fabs(rtL[0] - 0.5f) < 1e-5f && std::fabs(rtR[0] - (-0.5f)) < 1e-5f);
  CHECK(std::fabs(rtL[2] - 1.0f) < 1e-5f && std::fabs(rtR[2] - (-1.0f)) < 1e-5f);

  // 5. NaN / Inf inputs encode cleanly to 0 in integer PCM formats
  const float nanIn[2] = {std::numeric_limits<float>::quiet_NaN(),
                          std::numeric_limits<float>::infinity()};
  int16_t nanI16[4] = {1, 1, 1, 1};
  CHECK(interleaveStereoFloatToOutput(InputSampleFormat::PcmI16, nanIn, nanIn, 2, 2, nanI16, 0));
  CHECK(nanI16[0] == 0 && nanI16[1] == 0 && nanI16[2] == 0 && nanI16[3] == 0);
  uint8_t nanI24[12] = {};
  CHECK(interleaveStereoFloatToOutput(InputSampleFormat::PcmI24Packed, nanIn, nanIn, 2, 2, nanI24, 0));
  for (uint8_t b : nanI24) CHECK(b == 0);
  int32_t nanI32[4] = {1, 1, 1, 1};
  CHECK(interleaveStereoFloatToOutput(InputSampleFormat::PcmI32, nanIn, nanIn, 2, 2, nanI32, 0));
  CHECK(nanI32[0] == 0 && nanI32[1] == 0 && nanI32[2] == 0 && nanI32[3] == 0);

  // 6. Invalid args rejected safely
  CHECK(!interleaveStereoFloatToOutput(InputSampleFormat::Unspecified, inL, inR, 2, 2, fOut, 0));
  CHECK(!interleaveStereoFloatToOutput(InputSampleFormat::PcmFloat, inL, inR, 2, 2, nullptr, 0));
  CHECK(!interleaveStereoFloatToOutput(InputSampleFormat::PcmFloat, inL, inR, 2, 2, fOut, -1));
  CHECK(!interleaveStereoFloatToOutput(InputSampleFormat::PcmFloat, inL, inR, 0, 2, fOut, 0));
}

void testRawInputPeakTracksPreTrimSignal() {
  AmpSignalChain chain(48000.0, 256);
  AmpChainParams p;
  p.monitorEnabled = true;
  p.auditionSource = AuditionSource::LiveInput;
  p.gateEnabled = false;
  p.ampEnabled = false;
  p.cabEnabled = false;
  p.eqEnabled = false;
  p.spaceEnabled = false;
  p.inputGainDb = -18.0f;  // -18 dB pad (~0.1259 linear)
  chain.updateParams(p);

  std::vector<float> inL(256, 0.8f), inR(256, 0.8f), outL(256, 0.0f), outR(256, 0.0f);
  chain.processStereo(inL.data(), inR.data(), outL.data(), outR.data(), 256);
  const auto m = chain.readMeters(false);
  CHECK(std::fabs(m.rawInputPeakLinear - 0.8f) < 1e-4f);
  CHECK(std::fabs(m.rawInputRmsLinear - 0.8f) < 1e-4f);
  const float expectedTrimmed = 0.8f * std::pow(10.0f, -18.0f / 20.0f);
  CHECK(std::fabs(m.inputPeakLinear - expectedTrimmed) < 1e-3f);
  CHECK(!m.inputClipped);

  // An upstream OS/HAL soft-limiter capping at -0.50 dBFS (0.945 linear) must
  // still trigger inputClipped EVEN when the user dials -30 dB in-app trim,
  // because post-capture attenuation cannot undo pre-app HAL clipping.
  p.inputGainDb = -30.0f;
  chain.updateParams(p);
  std::vector<float> halClamped(256, 0.945f);
  chain.processStereo(halClamped.data(), halClamped.data(), outL.data(), outR.data(), 256);
  const auto mHal = chain.readMeters(true);
  CHECK(std::fabs(mHal.rawInputPeakLinear - 0.945f) < 1e-4f);
  CHECK(std::fabs(mHal.rawInputRmsLinear - 0.945f) < 1e-4f);
  CHECK(mHal.inputClipped);

  // An upstream OS/HAL soft-limiter capping at -0.35 dBFS (0.96 linear) must
  // also trigger inputClipped when inputGainDb == 0.0.
  p.inputGainDb = 0.0f;
  chain.updateParams(p);
  std::vector<float> hotIn(256, 0.96f);
  chain.processStereo(hotIn.data(), hotIn.data(), outL.data(), outR.data(), 256);
  const auto mHot = chain.readMeters(true);
  CHECK(std::fabs(mHot.rawInputPeakLinear - 0.96f) < 1e-4f);
  CHECK(std::fabs(mHot.rawInputRmsLinear - 0.96f) < 1e-4f);
  CHECK(mHot.inputClipped);
}

void testFullDuplexPullDrainMismatchDriftAndUnderrun() {
  // 1. Startup drain + mismatched 240f USB input vs 192f output over 2000 callbacks
  //    (simulates RODE AI-1 on OnePlus PKX110: 5 ms in / 4 ms out).
  FullDuplexPullPolicy policy;
  policy.reset(/*inBurstFrames=*/240, /*outBurstFrames=*/192);
  CHECK(policy.cushionFrames() == 240);
  CHECK(policy.maxBacklogFrames() == 736);  // 240 + 192 + 240 + 64

  std::vector<float> fifo;
  size_t fifoReadPos = 0;
  int64_t nextSampleIdx = 0;
  auto pushFrames = [&](int32_t count) {
    for (int32_t i = 0; i < count; ++i) {
      fifo.push_back(static_cast<float>(nextSampleIdx++));
    }
  };
  auto availFn = [&]() -> int64_t {
    return static_cast<int64_t>(fifo.size() - fifoReadPos);
  };
  bool splitReads = false;
  auto readFn = [&](void* dst, int32_t maxFrames) -> int32_t {
    const int32_t avail = static_cast<int32_t>(fifo.size() - fifoReadPos);
    if (avail <= 0) return 0;
    int32_t n = std::min(avail, maxFrames);
    if (splitReads && n > 128) n = 128;  // Simulate ring wrap-around split
    auto* out = static_cast<float*>(dst);
    for (int32_t i = 0; i < n; ++i) {
      out[i] = fifo[fifoReadPos++];
    }
    return n;
  };

  // Pre-queue 1200 stale startup frames (25 ms Binder start lag)
  pushFrames(1200);
  std::vector<uint8_t> raw(1024 * 4, 0);
  float outL[256] = {};
  float outR[256] = {};

  // First callback drains stale 1200 frames to 0 and transitions to Cushion
  const auto rDrain = policy.pull(InputSampleFormat::PcmFloat, 1, raw.data(), 1024,
                                  outL, outR, 192, readFn, availFn);
  CHECK(rDrain == FullDuplexPullPolicy::PullOutcome::Priming);
  CHECK(availFn() == 0);
  CHECK(policy.phase() == FullDuplexPullPolicy::Phase::Cushion);

  // Only 1 input burst (240f) is NOT enough to survive the 5ms/4ms beat frequency
  // (`startThreshold = 192 + 240 = 432`), so policy stays in Cushion instead of
  // entering Running and immediately underrunning 4 ms later.
  splitReads = true;
  pushFrames(240);
  const auto rOneBurst = policy.pull(InputSampleFormat::PcmFloat, 1, raw.data(), 1024,
                                     outL, outR, 192, readFn, availFn);
  CHECK(rOneBurst == FullDuplexPullPolicy::PullOutcome::Priming);
  CHECK(policy.phase() == FullDuplexPullPolicy::Phase::Cushion);

  // Feed 2nd input burst (total 480f >= 432) and run 2000 output callbacks
  pushFrames(240);
  int64_t expectedSample = -1;
  int32_t maxObservedBacklog = 0;
  for (int cb = 0; cb < 2000; ++cb) {
    const int32_t curAvail = static_cast<int32_t>(availFn());
    if (curAvail > maxObservedBacklog) maxObservedBacklog = curAvail;
    const auto res = policy.pull(InputSampleFormat::PcmFloat, 1, raw.data(), 1024,
                                 outL, outR, 192, readFn, availFn);
    CHECK(res == FullDuplexPullPolicy::PullOutcome::Ok);
    if (expectedSample < 0) expectedSample = static_cast<int64_t>(outL[0]);
    for (int i = 0; i < 192; ++i) {
      CHECK(std::fabs(outL[i] - static_cast<float>(expectedSample)) < 1e-4f);
      CHECK(std::fabs(outR[i] - outL[i]) < 1e-6f);
      ++expectedSample;
    }
    // Every 5 output callbacks (20 ms) equals 4 input bursts (4 * 240 = 960 = 5 * 192).
    const int mod = cb % 5;
    if (mod == 0 || mod == 1 || mod == 2 || mod == 4) {
      pushFrames(240);
    }
  }
  CHECK(policy.underrunCount() == 0);
  CHECK(policy.overrunCount() == 0);
  CHECK(maxObservedBacklog <= 624);

  // 1b. Exhaustive all-phase wall-clock simulation (5.0 ms USB input vs 4.0 ms FastMixer output)
  //     across every 0.25 ms phase offset in [0.0, 4.0) ms: MUST achieve 0 underruns and 0 overruns.
  for (int phaseStep = 0; phaseStep < 16; ++phaseStep) {
    const double phaseMs = phaseStep * 0.25;
    FullDuplexPullPolicy phPolicy;
    phPolicy.reset(/*inBurstFrames=*/240, /*outBurstFrames=*/192);
    fifo.clear();
    fifoReadPos = 0;
    nextSampleIdx = 0;
    splitReads = true;
    pushFrames(960);  // Startup Binder lag

    double nextInMs = 5.0;
    double nextOutMs = phaseMs;
    int outCallbacks = 0;
    while (outCallbacks < 500) {
      if (nextInMs <= nextOutMs) {
        pushFrames(240);
        nextInMs += 5.0;
      } else {
        const auto res = phPolicy.pull(InputSampleFormat::PcmFloat, 1, raw.data(), 1024,
                                       outL, outR, 192, readFn, availFn);
        CHECK_MSG(res == FullDuplexPullPolicy::PullOutcome::Priming ||
                      res == FullDuplexPullPolicy::PullOutcome::Ok,
                  "phase=%.2fms cb=%d res=%d", phaseMs, outCallbacks, static_cast<int>(res));
        nextOutMs += 4.0;
        ++outCallbacks;
      }
    }
    CHECK_MSG(phPolicy.underrunCount() == 0, "phase=%.2fms underruns=%u", phaseMs,
              phPolicy.underrunCount());
    CHECK_MSG(phPolicy.overrunCount() == 0, "phase=%.2fms overruns=%u", phaseMs,
              phPolicy.overrunCount());
    CHECK(phPolicy.phase() == FullDuplexPullPolicy::Phase::Running);
  }

  // 2. Clock drift excess (> effectiveMaxBacklog = 736) trims cleanly while
  //    preserving `cushionFrames_ + totalCallbackFrames` before the read so the
  //    very next callback STILL survives with 0 underruns even with no new push.
  fifo.clear();
  fifoReadPos = 0;
  nextSampleIdx = 0;
  splitReads = true;
  pushFrames(900);
  const auto rTrim = policy.pull(InputSampleFormat::PcmFloat, 1, raw.data(), 1024,
                                 outL, outR, 192, readFn, availFn);
  CHECK(rTrim == FullDuplexPullPolicy::PullOutcome::Ok);
  CHECK(policy.overrunCount() == 1);
  CHECK(availFn() == 240);
  const auto rPostTrimNext = policy.pull(InputSampleFormat::PcmFloat, 1, raw.data(), 1024,
                                         outL, outR, 192, readFn, availFn);
  CHECK(rPostTrimNext == FullDuplexPullPolicy::PullOutcome::Ok);
  CHECK(policy.underrunCount() == 0);

  // 3. Large-burst fallback (960f > 512f) + multi-chunk callback (1536f split
  //    into 1024 + 512) must not loop on underruns or prematurely trim chunk 2.
  {
    FullDuplexPullPolicy largePolicy;
    largePolicy.reset(/*inBurstFrames=*/960, /*outBurstFrames=*/960);
    CHECK(largePolicy.cushionFrames() == 960);
    fifo.clear();
    fifoReadPos = 0;
    nextSampleIdx = 0;
    splitReads = false;
    pushFrames(500);  // startup stale data
    CHECK(largePolicy.beginCallback(1536, InputSampleFormat::PcmFloat, 1, raw.data(), 1024,
                                    readFn, availFn) ==
          FullDuplexPullPolicy::PullOutcome::Priming);
    CHECK(availFn() == 0);
    // startThreshold = max(1536, 1536 + 960) = 2496
    pushFrames(2496);
    CHECK(largePolicy.beginCallback(1536, InputSampleFormat::PcmFloat, 1, raw.data(), 1024,
                                    readFn, availFn) ==
          FullDuplexPullPolicy::PullOutcome::Ok);
    std::vector<float> bigL(1536, 0.0f), bigR(1536, 0.0f);
    CHECK(largePolicy.readChunk(InputSampleFormat::PcmFloat, 1, raw.data(), 1024,
                                bigL.data(), bigR.data(), 1024, readFn) ==
          FullDuplexPullPolicy::PullOutcome::Ok);
    CHECK(largePolicy.readChunk(InputSampleFormat::PcmFloat, 1, raw.data(), 1024,
                                bigL.data() + 1024, bigR.data() + 1024, 512, readFn) ==
          FullDuplexPullPolicy::PullOutcome::Ok);
    CHECK(largePolicy.underrunCount() == 0);
    CHECK(largePolicy.overrunCount() == 0);
    CHECK(std::fabs(bigL[0] - 500.0f) < 1e-4f);
    CHECK(std::fabs(bigL[1535] - 2035.0f) < 1e-4f);
  }

  // 4. Genuine underrun fades tail to 0, zero-pads remainder, and re-cushions
  fifoReadPos = fifo.size();
  for (int i = 0; i < 40; ++i) fifo.push_back(1.0f);
  const auto rUnder = policy.pull(InputSampleFormat::PcmFloat, 1, raw.data(), 1024,
                                  outL, outR, 192, readFn, availFn);
  CHECK(rUnder == FullDuplexPullPolicy::PullOutcome::Underrun);
  CHECK(policy.underrunCount() == 1);
  CHECK(policy.phase() == FullDuplexPullPolicy::Phase::Cushion);
  CHECK(std::fabs(outL[0] - 1.0f) < 1e-6f);
  CHECK(std::fabs(outL[39]) < 1e-6f);   // Faded down to 0 at end of available tail
  CHECK(std::fabs(outL[100]) < 1e-6f);  // Zero-padded remainder

  // 4. Negative error code surfaces PullOutcome::Error
  int32_t errCode = 0;
  policy.reset(192, 192);
  const auto rErr = policy.pull(
      InputSampleFormat::PcmFloat, 1, raw.data(), 1024, outL, outR, 192,
      [](void*, int32_t) -> int32_t { return -899; },
      []() -> int64_t { return 0; }, &errCode);
  CHECK(rErr == FullDuplexPullPolicy::PullOutcome::Error);
  CHECK(errCode == -899);
}

void testUsbAudioDescriptorsRodeAi1Uac1Uac2AndEdgeCases() {
  auto pushU16 = [](std::vector<uint8_t>& v, uint16_t x) {
    v.push_back(static_cast<uint8_t>(x & 0xFF));
    v.push_back(static_cast<uint8_t>((x >> 8) & 0xFF));
  };
  auto pushU24 = [](std::vector<uint8_t>& v, int32_t x) {
    v.push_back(static_cast<uint8_t>(x & 0xFF));
    v.push_back(static_cast<uint8_t>((x >> 8) & 0xFF));
    v.push_back(static_cast<uint8_t>((x >> 16) & 0xFF));
  };

  // 1. Realistic RODE AI-1 (19f7:000a) UAC1 full-duplex descriptor:
  //    if0=AC, if1=AS IN (alt1 16-bit, alt2 24-bit 3B ep=0x82),
  //    if2=AS OUT (alt1 16-bit, alt2 24-bit 3B ep=0x01 + feedback ep=0x81), if3=HID.
  std::vector<uint8_t> raw;
  // Device descriptor (18B)
  raw.insert(raw.end(), {18, 0x01, 0x00, 0x02, 0x00, 0x00, 0x00, 64});
  pushU16(raw, 0x19f7);
  pushU16(raw, 0x000a);
  raw.insert(raw.end(), {0x00, 0x01, 1, 2, 3, 1});
  // Config descriptor (9B)
  raw.insert(raw.end(), {9, 0x02, 0x00, 0x01, 4, 1, 0, 0x80, 250});
  // Interface 0: AudioControl (UAC1 proto=0x00)
  raw.insert(raw.end(), {9, 0x04, 0, 0, 0, 0x01, 0x01, 0x00, 0});
  // Interface 1 alt 0: AudioStreaming IN idle
  raw.insert(raw.end(), {9, 0x04, 1, 0, 0, 0x01, 0x02, 0x00, 0});
  // Interface 1 alt 1: 1ch 16-bit PCM @ 48kHz
  raw.insert(raw.end(), {9, 0x04, 1, 1, 1, 0x01, 0x02, 0x00, 0});
  raw.insert(raw.end(), {7, 0x24, 0x01, 2, 1, 0x01, 0x00});
  raw.insert(raw.end(), {11, 0x24, 0x02, 0x01, 1, 2, 16, 1});
  pushU24(raw, 48000);
  raw.insert(raw.end(), {9, 0x05, 0x82, 0x05, 0x64, 0x00, 1, 0, 0});
  raw.insert(raw.end(), {7, 0x25, 0x01, 0x01, 0, 0, 0});
  // Interface 1 alt 2: 1ch 24-bit packed (3B) PCM @ 44.1/48/88.2/96kHz
  raw.insert(raw.end(), {9, 0x04, 1, 2, 1, 0x01, 0x02, 0x00, 0});
  raw.insert(raw.end(), {7, 0x24, 0x01, 2, 1, 0x01, 0x00});
  raw.insert(raw.end(), {20, 0x24, 0x02, 0x01, 1, 3, 24, 4});
  pushU24(raw, 44100);
  pushU24(raw, 48000);
  pushU24(raw, 88200);
  pushU24(raw, 96000);
  raw.insert(raw.end(), {9, 0x05, 0x82, 0x05, 0x26, 0x01, 1, 0, 0});  // maxPkt=294
  raw.insert(raw.end(), {7, 0x25, 0x01, 0x01, 0, 0, 0});
  // Interface 2 alt 0: AudioStreaming OUT idle
  raw.insert(raw.end(), {9, 0x04, 2, 0, 0, 0x01, 0x02, 0x00, 0});
  // Interface 2 alt 1: 2ch 16-bit PCM @ 48kHz
  raw.insert(raw.end(), {9, 0x04, 2, 1, 1, 0x01, 0x02, 0x00, 0});
  raw.insert(raw.end(), {7, 0x24, 0x01, 1, 1, 0x01, 0x00});
  raw.insert(raw.end(), {11, 0x24, 0x02, 0x01, 2, 2, 16, 1});
  pushU24(raw, 48000);
  raw.insert(raw.end(), {9, 0x05, 0x01, 0x05, 0xC8, 0x00, 1, 0, 0});
  raw.insert(raw.end(), {7, 0x25, 0x01, 0x01, 0, 0, 0});
  // Interface 2 alt 2: 2ch 24-bit packed (3B) PCM @ 44.1/48/88.2/96kHz + feedback ep=0x81
  raw.insert(raw.end(), {9, 0x04, 2, 2, 2, 0x01, 0x02, 0x00, 0});
  raw.insert(raw.end(), {7, 0x24, 0x01, 1, 1, 0x01, 0x00});
  raw.insert(raw.end(), {20, 0x24, 0x02, 0x01, 2, 3, 24, 4});
  pushU24(raw, 44100);
  pushU24(raw, 48000);
  pushU24(raw, 88200);
  pushU24(raw, 96000);
  raw.insert(raw.end(), {9, 0x05, 0x01, 0x05, 0x4C, 0x02, 1, 0, 0x81});  // data ep=0x01 maxPkt=588
  raw.insert(raw.end(), {7, 0x25, 0x01, 0x01, 0, 0, 0});
  // USB 1.1 / UAC 1.0 (§4.6.2.1) explicit feedback endpoint uses bmAttributes=0x01 (usageType=0)
  // and must NOT overwrite the OUT data endpoint or its supportsSamFreqControl flag.
  raw.insert(raw.end(), {9, 0x05, 0x81, 0x01, 0x03, 0x00, 1, 5, 0});
  raw.insert(raw.end(), {7, 0x25, 0x01, 0x00, 0, 0, 0});
  // Interface 2 alt 3: 24-in-32 LSB-justified S24_LE (subframeSize=4, bitResolution=24) must be
  // skipped rather than mis-encoded as 32-bit MSB-justified PcmI32.
  raw.insert(raw.end(), {9, 0x04, 2, 3, 1, 0x01, 0x02, 0x00, 0});
  raw.insert(raw.end(), {7, 0x24, 0x01, 1, 1, 0x01, 0x00});
  raw.insert(raw.end(), {11, 0x24, 0x02, 0x01, 2, 4, 24, 1});
  pushU24(raw, 48000);
  raw.insert(raw.end(), {9, 0x05, 0x01, 0x05, 0x80, 0x01, 1, 0, 0});
  // Interface 3: HID
  raw.insert(raw.end(), {9, 0x04, 3, 0, 1, 0x03, 0x00, 0x00, 0});

  const ParsedUsbAudioDevice parsed = parseUsbAudioDescriptors(raw.data(), raw.size());
  CHECK(parsed.vendorId == 0x19f7);
  CHECK(parsed.productId == 0x000a);
  CHECK(parsed.uacVersion == 1);
  CHECK(parsed.audioControlInterface == 0);
  CHECK(parsed.altSettings.size() == 5);

  const DirectUsbFullDuplexPlan plan = selectDirectUsbUac1Plan(parsed, 48000);
  CHECK(plan.valid);
  CHECK(plan.sampleRate == 48000);
  CHECK(plan.inputAlt.interfaceNumber == 1);
  CHECK(plan.inputAlt.alternateSetting == 2);
  CHECK(plan.inputAlt.channels == 1);
  CHECK(plan.inputAlt.subframeSize == 3);
  CHECK(plan.inputAlt.bitResolution == 24);
  CHECK(plan.inputAlt.pcmFormat() == InputSampleFormat::PcmI24Packed);
  CHECK(plan.inputAlt.dataEpAddress == 0x82);
  CHECK(plan.inputAlt.supportsSamFreqControl);
  CHECK(plan.outputAlt.interfaceNumber == 2);
  CHECK(plan.outputAlt.alternateSetting == 2);
  CHECK(!plan.outputAlt.isInput);
  CHECK(plan.outputAlt.channels == 2);
  CHECK(plan.outputAlt.subframeSize == 3);
  CHECK(plan.outputAlt.dataEpAddress == 0x01);
  CHECK(plan.outputAlt.feedbackEpAddress == 0x81);
  CHECK(plan.outputAlt.supportsSamFreqControl);
  CHECK(plan.diagnosticSummary.find("vid=19f7 pid=000a uac=1") != std::string::npos);

  // 2. UAC2 interface is recognized cleanly and falls back with descriptive message.
  std::vector<uint8_t> uac2;
  uac2.insert(uac2.end(), {18, 0x01, 0x00, 0x02, 0xEF, 0x02, 0x01, 64});
  pushU16(uac2, 0x1235);
  pushU16(uac2, 0x8211);
  uac2.insert(uac2.end(), {0x00, 0x01, 1, 2, 3, 1});
  uac2.insert(uac2.end(), {9, 0x02, 0x40, 0x00, 3, 1, 0, 0x80, 250});
  uac2.insert(uac2.end(), {9, 0x04, 0, 0, 0, 0x01, 0x01, 0x20, 0});
  uac2.insert(uac2.end(), {9, 0x04, 1, 1, 1, 0x01, 0x02, 0x20, 0});
  uac2.insert(uac2.end(), {16, 0x24, 0x01, 1, 0, 0x01, 0x01, 0, 0, 0, 2, 0, 0, 0, 0, 0});
  uac2.insert(uac2.end(), {6, 0x24, 0x02, 0x01, 4, 24});
  uac2.insert(uac2.end(), {7, 0x05, 0x01, 0x05, 0x00, 0x01, 1});
  const ParsedUsbAudioDevice parsed2 = parseUsbAudioDescriptors(uac2.data(), uac2.size());
  const DirectUsbFullDuplexPlan plan2 = selectDirectUsbUac1Plan(parsed2, 48000);
  CHECK(!plan2.valid);
  CHECK(plan2.uacVersion == 2);
  CHECK(plan2.errorMessage.find("UAC2") != std::string::npos);

  // 3. Truncated / zero-length garbage never crashes.
  const uint8_t garbage[] = {0x00, 0x04, 0xFF, 0x01};
  const ParsedUsbAudioDevice parsedBad = parseUsbAudioDescriptors(garbage, sizeof(garbage));
  CHECK(parsedBad.altSettings.empty());
  CHECK(!selectDirectUsbUac1Plan(parsedBad, 48000).valid);

  // 4. Buffer-to-URB cadence and ISO packet frame distribution math.
  CHECK(computeDirectUsbPacketsPerUrb(32) == 1);
  CHECK(computeDirectUsbPacketsPerUrb(64) == 2);
  CHECK(computeDirectUsbPacketsPerUrb(128) == 3);
  CHECK(computeDirectUsbPacketsPerUrb(256) == 4);

  int32_t pkts[4] = {};
  CHECK(distributeIsoPacketFrames(96, 2, 48, pkts) == 96);
  CHECK(pkts[0] == 48 && pkts[1] == 48);
  CHECK(distributeIsoPacketFrames(89, 2, 45, pkts) == 89);
  CHECK(pkts[0] == 45 && pkts[1] == 44);
  CHECK(distributeIsoPacketFrames(200, 2, 48, pkts) == 96);
  CHECK(pkts[0] == 48 && pkts[1] == 48);
}

void testAmpLoudnessNormCrossfadeContinuityAndClamping() {
  constexpr double kSr = 48000.0;
  constexpr int kBlock = 64;
  constexpr int kSettleFrames = 4096;
  constexpr int kMeasureFrames = 4096;
  constexpr int kXfadeFrames = 960;  // 20 ms @ 48 kHz

  auto makeAmpOnlyParams = []() {
    AmpChainParams p = cleanBypassParams();
    p.ampEnabled = true;
    p.ampOutputDb = 0.0f;
    p.masterGainLinear = 0.2f;  // well below soft limiter threshold (0.85)
    return p;
  };

  auto linearNamJson = [](float weight, double loudnessDb) {
    char buf[512];
    std::snprintf(
        buf, sizeof(buf),
        R"({"version":"0.5.4","architecture":"Linear","metadata":{"loudness":%.4f},"config":{"receptive_field":1,"bias":false},"weights":[%.8f],"sample_rate":48000})",
        loudnessDb, weight);
    return std::string(buf);
  };

  auto windowPeak = [](const std::vector<float>& v, int start, int count) {
    float p = 0.0f;
    for (int i = start; i < start + count; ++i) p = std::max(p, std::fabs(v[i]));
    return p;
  };
  auto windowRms = [](const std::vector<float>& v, int start, int count) {
    double s = 0.0;
    for (int i = start; i < start + count; ++i) s += static_cast<double>(v[i]) * v[i];
    return static_cast<float>(std::sqrt(s / std::max(1, count)));
  };

  // Continuous 220 Hz sine wave (zero phase discontinuity across segments).
  auto sineSegment = [&](int startSample, int count, float amp) {
    std::vector<float> s(static_cast<size_t>(count), 0.0f);
    for (int i = 0; i < count; ++i) {
      s[i] = amp * static_cast<float>(
                       std::sin(2.0 * M_PI * 220.0 * static_cast<double>(startSample + i) / kSr));
    }
    return s;
  };

  // 1. Real bundled hot amp (`amp_plexi_driven.nam`, loudness = -7.66 dB) <->
  //    quiet clean amp (`amp_jc120_clean.nam`, loudness = -30.96 dB) in BOTH directions.
  {
    const auto hotBytes = readBytes(gAssetRoot / "nam" / "amp_plexi_driven.nam");
    const auto cleanBytes = readBytes(gAssetRoot / "nam" / "amp_jc120_clean.nam");
    CHECK(!hotBytes.empty() && !cleanBytes.empty());

    AmpSignalChain chain(kSr, 256);
    chain.updateParams(makeAmpOnlyParams());
    NamMetadata hotMeta, cleanMeta;
    CHECK(chain.loadAmpNamJsonBytes(hotBytes.data(), hotBytes.size(), &hotMeta));
    CHECK(hotMeta.hasLoudness && std::fabs(hotMeta.loudness - (-7.66)) < 0.2);

    int cursor = 0;
    auto runSeg = [&](int frames) {
      const auto in = sineSegment(cursor, frames, 0.05f);
      cursor += frames;
      std::vector<float> l, r;
      renderBlocks(chain, &in, frames, kBlock, l, r);
      CHECK(allFinite(l));
      return l;
    };

    // Settle & measure hot amp steady state.
    (void)runSeg(kSettleFrames);
    const auto hotSteady = runSeg(kMeasureFrames);
    const float steadyPeakHot = peakAbs(hotSteady);
    const float steadyRmsHot = windowRms(hotSteady, 0, kMeasureFrames);
    CHECK_MSG(steadyPeakHot > 1e-3f && steadyPeakHot < 0.5f, "steadyPeakHot=%g", steadyPeakHot);

    // Hot -> Clean swap: capture 20 ms crossfade + new steady state.
    CHECK(chain.loadAmpNamJsonBytes(cleanBytes.data(), cleanBytes.size(), &cleanMeta));
    CHECK(cleanMeta.hasLoudness && std::fabs(cleanMeta.loudness - (-30.96)) < 0.2);
    const auto xfadeHotToClean = runSeg(kXfadeFrames);
    (void)runSeg(kSettleFrames);
    const auto cleanSteady = runSeg(kMeasureFrames);
    const float steadyPeakClean = peakAbs(cleanSteady);
    const float steadyRmsClean = windowRms(cleanSteady, 0, kMeasureFrames);
    CHECK_MSG(steadyPeakClean > 1e-3f && steadyPeakClean < 0.5f, "steadyPeakClean=%g",
              steadyPeakClean);

    const float xfadePeakH2C = peakAbs(xfadeHotToClean);
    const float maxSteady = std::max(steadyPeakHot, steadyPeakClean);
    const float overshootRatio = xfadePeakH2C / std::max(maxSteady, 1e-9f);
    const float overshootDb = 20.0f * std::log10(std::max(overshootRatio, 1e-9f));
    std::printf(
        "    [Real NAM] Hot->Clean: steadyHot=%.4f steadyClean=%.4f xfadePeak=%.4f (%.2fx / %+.2f dB)\n",
        steadyPeakHot, steadyPeakClean, xfadePeakH2C, overshootRatio, overshootDb);
    CHECK_MSG(xfadePeakH2C <= 1.15f * maxSteady,
              "Hot->Clean crossfade blast: xfadePeak=%.4f > 1.15 * maxSteady=%.4f (%+.2f dB)",
              xfadePeakH2C, 1.15f * maxSteady, overshootDb);

    // Clean -> Hot reverse swap: first 5 ms (256 samples, wOld >= 0.83) must NOT suffer a
    // -22.3 dB dropout notch, nor overshoot either steady peak.
    CHECK(chain.loadAmpNamJsonBytes(hotBytes.data(), hotBytes.size()));
    const auto xfadeCleanToHot = runSeg(kXfadeFrames);
    const float xfadePeakC2H = peakAbs(xfadeCleanToHot);
    const float firstQuarterRmsC2H = windowRms(xfadeCleanToHot, 0, 256);
    const float notchRatio = firstQuarterRmsC2H / std::max(steadyRmsClean, 1e-9f);
    const float notchDb = 20.0f * std::log10(std::max(notchRatio, 1e-9f));
    std::printf(
        "    [Real NAM] Clean->Hot: steadyRmsClean=%.4f steadyRmsHot=%.4f first5msRms=%.4f (%+.2f dB) xfadePeak=%.4f\n",
        steadyRmsClean, steadyRmsHot, firstQuarterRmsC2H, notchDb, xfadePeakC2H);
    CHECK_MSG(xfadePeakC2H <= 1.15f * maxSteady,
              "Clean->Hot crossfade spike: xfadePeak=%.4f > 1.15 * maxSteady=%.4f",
              xfadePeakC2H, 1.15f * maxSteady);
    CHECK_MSG(firstQuarterRmsC2H >= 0.50f * std::min(steadyRmsClean, steadyRmsHot),
              "Clean->Hot crossfade dropout notch: first5msRms=%.4f (%+.2f dB vs clean)",
              firstQuarterRmsC2H, notchDb);
  }

  // 2. Phase-aligned synthetic Linear NAMs (exact -7.66 dB hot vs -30.96 dB quiet, both
  //    normalizing to exact unity 1.0x gain): verifies zero blast AND zero dropout notch
  //    across the entire 20 ms crossfade in both directions.
  {
    const float hotRawGain = std::pow(10.0f, 10.34f / 20.0f);    // * -10.34 dB norm = 1.0
    const float cleanRawGain = std::pow(10.0f, -12.0f / 20.0f);  // * +12.00 dB norm = 1.0
    const std::string hotJson = linearNamJson(hotRawGain, -7.66);
    const std::string cleanJson = linearNamJson(cleanRawGain, -30.96);

    AmpSignalChain chain(kSr, 256);
    chain.updateParams(makeAmpOnlyParams());
    CHECK(chain.loadAmpNamJson(hotJson));

    int cursor = 0;
    auto runSeg = [&](int frames) {
      const auto in = sineSegment(cursor, frames, 0.05f);
      cursor += frames;
      std::vector<float> l, r;
      renderBlocks(chain, &in, frames, kBlock, l, r);
      CHECK(allFinite(l));
      return l;
    };

    (void)runSeg(kSettleFrames);
    const auto hotSteady = runSeg(kMeasureFrames);
    const float expectedPeak = 0.05f * 0.2f;  // 0.01 linear
    const float steadyPeakHot = peakAbs(hotSteady);
    CHECK_MSG(std::fabs(steadyPeakHot - expectedPeak) < 2e-4f, "synth hot peak=%g", steadyPeakHot);

    // Hot -> Clean
    CHECK(chain.loadAmpNamJson(cleanJson));
    const auto xfadeH2C = runSeg(kXfadeFrames);
    const float peakH2C = peakAbs(xfadeH2C);
    const float overshootDb = 20.0f * std::log10(std::max(peakH2C / expectedPeak, 1e-9f));
    std::printf("    [Synthetic] Hot->Clean: expected=%.4f xfadePeak=%.4f (%+.2f dB)\n",
                expectedPeak, peakH2C, overshootDb);
    CHECK_MSG(peakH2C <= 1.05f * expectedPeak,
              "Synthetic Hot->Clean overshoot: %g (%+.2f dB)", peakH2C, overshootDb);

    (void)runSeg(kSettleFrames);
    const auto cleanSteady = runSeg(kMeasureFrames);
    CHECK_MSG(std::fabs(peakAbs(cleanSteady) - expectedPeak) < 2e-4f, "synth clean peak=%g",
              peakAbs(cleanSteady));

    // Clean -> Hot
    CHECK(chain.loadAmpNamJson(hotJson));
    const auto xfadeC2H = runSeg(kXfadeFrames);
    float minWindowRms = 1e9f;
    const float expectedRms = expectedPeak / std::sqrt(2.0f);
    for (int off = 0; off + 240 <= kXfadeFrames; off += 120) {
      minWindowRms = std::min(minWindowRms, windowRms(xfadeC2H, off, 240));
    }
    const float dipDb = 20.0f * std::log10(std::max(minWindowRms / expectedRms, 1e-9f));
    std::printf("    [Synthetic] Clean->Hot: expectedRms=%.4f minXfadeRms=%.4f (%+.2f dB)\n",
                expectedRms, minWindowRms, dipDb);
    CHECK_MSG(minWindowRms >= 0.90f * expectedRms,
              "Synthetic Clean->Hot dropout notch: minRms=%.4f vs expected=%.4f (%+.2f dB)",
              minWindowRms, expectedRms, dipDb);
  }

  // 3. FallbackTubeAmp -> Quiet Amp (`amp_jc120_clean.nam` with loudness = -30.96 dB -> +12 dB):
  //    FallbackTubeAmp must NOT receive the incoming quiet amp's +12 dB normalization gain!
  {
    const auto cleanBytes = readBytes(gAssetRoot / "nam" / "amp_jc120_clean.nam");
    AmpSignalChain chain(kSr, 256);
    chain.updateParams(makeAmpOnlyParams());

    int cursor = 0;
    auto runSeg = [&](int frames) {
      const auto in = sineSegment(cursor, frames, 0.05f);
      cursor += frames;
      std::vector<float> l, r;
      renderBlocks(chain, &in, frames, kBlock, l, r);
      CHECK(allFinite(l));
      return l;
    };

    // Settle FallbackTubeAmp (no NAM loaded).
    (void)runSeg(kSettleFrames);
    const auto fbSteady = runSeg(kMeasureFrames);
    const float steadyPeakFb = peakAbs(fbSteady);
    CHECK_MSG(steadyPeakFb > 1e-3f && steadyPeakFb < 0.2f, "steadyPeakFb=%g", steadyPeakFb);

    // Hot-swap in quiet clean amp (+12 dB norm).
    CHECK(chain.loadAmpNamJsonBytes(cleanBytes.data(), cleanBytes.size()));
    const auto xfadeFbToClean = runSeg(kXfadeFrames);
    (void)runSeg(kSettleFrames);
    const auto cleanSteady = runSeg(kMeasureFrames);
    const float steadyPeakClean = peakAbs(cleanSteady);

    const float xfadePeak = peakAbs(xfadeFbToClean);
    const float maxSteady = std::max(steadyPeakFb, steadyPeakClean);
    const float overshootDb = 20.0f * std::log10(std::max(xfadePeak / maxSteady, 1e-9f));
    std::printf(
        "    [Fallback->Quiet] fb=%.4f clean=%.4f xfadePeak=%.4f (%+.2f dB)\n",
        steadyPeakFb, steadyPeakClean, xfadePeak, overshootDb);
    CHECK_MSG(xfadePeak <= 1.15f * maxSteady,
              "Fallback->Quiet crossfade spike: xfadePeak=%.4f > 1.15 * maxSteady=%.4f (%+.2f dB)",
              xfadePeak, 1.15f * maxSteady, overshootDb);
  }

  // 4. Pedal NAM with loudness = -35.0 dB MUST remain unaffected (no -18 dB norm applied).
  {
    const std::string pedalJson = linearNamJson(1.0f, -35.0);
    for (const bool useBytes : {false, true}) {
      AmpSignalChain chain(kSr, 256);
      if (useBytes) {
        CHECK(chain.loadPedalNamJsonBytes(
            reinterpret_cast<const uint8_t*>(pedalJson.data()), pedalJson.size()));
      } else {
        CHECK(chain.loadPedalNamJson(pedalJson));
      }
      AmpChainParams p = cleanBypassParams();
      p.driveEnabled = true;
      p.driveMode = DriveMode::PedalNam;
      p.pedalNamMix = 1.0f;
      p.pedalNamTone = 0.5f;
      p.pedalNamInputDb = 0.0f;
      p.driveLevelDb = 0.0f;
      p.masterGainLinear = 0.2f;
      chain.updateParams(p);

      const auto in = sineSegment(0, kSettleFrames + kMeasureFrames, 0.05f);
      std::vector<float> l, r;
      renderBlocks(chain, &in, static_cast<int>(in.size()), kBlock, l, r);
      const float pk = windowPeak(l, kSettleFrames, kMeasureFrames);
      const float expected = 0.05f * 0.2f;  // unity pedal * 0.2 master = 0.01 (NOT +12 dB = 0.0398!)
      CHECK_MSG(std::fabs(pk - expected) < 2e-4f,
                "Pedal NAM (useBytes=%d) unexpectedly loudness-normalized: peak=%.5f expected=%.5f",
                useBytes ? 1 : 0, pk, expected);
    }
  }

  // 5. Independent clamping of `stageCompensationDb` [-18, +18] and `loudnessNormDb` [-18, +12]:
  //    e.g., stage=+10 dB + loudness=-30 dB (+12 dB norm) => +22 dB total (NOT clamped to +18 dB),
  //    tested across loadAmpNamJson, loadAmpNamJsonBytes, and loadAmpNamFile.
  {
    struct ClampCase {
      float stageDb;
      double modelLoudnessDb;
      float expectedTotalDb;
    };
    const std::vector<ClampCase> cases = {
        {10.0f, -30.0, 22.0f},    // +10 + +12 = +22 dB (exceeds +18 dB!)
        {25.0f, -40.0, 30.0f},    // clamp(+18) + clamp(+12) = +30 dB
        {-10.0f, 0.0, -28.0f},    // -10 + -18 = -28 dB (below -18 dB!)
        {-25.0f, 10.0, -36.0f},   // clamp(-18) + clamp(-18) = -36 dB
    };
    for (const auto& c : cases) {
      const std::string json = linearNamJson(1.0f, c.modelLoudnessDb);
      const fs::path tmpPath =
          fs::temp_directory_path() / "miniplayer_amp_clamp_test_model.nam";
      {
        std::ofstream ofs(tmpPath, std::ios::binary);
        ofs.write(json.data(), static_cast<std::streamsize>(json.size()));
      }
      for (int loader = 0; loader < 3; ++loader) {
        AmpSignalChain chain(kSr, 256);
        chain.updateParams(makeAmpOnlyParams());
        bool ok = false;
        if (loader == 0) {
          ok = chain.loadAmpNamJson(json, nullptr, nullptr, c.stageDb);
        } else if (loader == 1) {
          ok = chain.loadAmpNamJsonBytes(
              reinterpret_cast<const uint8_t*>(json.data()), json.size(), nullptr, nullptr,
              c.stageDb);
        } else {
          ok = chain.loadAmpNamFile(tmpPath.string(), nullptr, nullptr, c.stageDb);
        }
        CHECK(ok);
        const float inAmp = 0.01f;  // even +30 dB * 0.2 master = 0.063 << 0.85 soft limiter
        const auto in = sineSegment(0, kSettleFrames + kMeasureFrames, inAmp);
        std::vector<float> l, r;
        renderBlocks(chain, &in, static_cast<int>(in.size()), kBlock, l, r);
        const float pk = windowPeak(l, kSettleFrames, kMeasureFrames);
        const float expectedPeak = inAmp * 0.2f * std::pow(10.0f, c.expectedTotalDb / 20.0f);
        const float gotDb = 20.0f * std::log10(std::max(pk / (inAmp * 0.2f), 1e-12f));
        CHECK_MSG(std::fabs(gotDb - c.expectedTotalDb) < 0.05f,
                  "loader=%d stage=%+.1f loudness=%+.1f got=%+.2f dB expected=%+.2f dB (pk=%g exp=%g)",
                  loader, c.stageDb, c.modelLoudnessDb, gotDb, c.expectedTotalDb, pk, expectedPeak);
      }
      std::error_code ec;
      fs::remove(tmpPath, ec);
    }
  }
}

}  // namespace

int main(int argc, char** argv) {
  gAssetRoot = (argc > 1) ? fs::path(argv[1])
                          : fs::path(__FILE__).parent_path() / ".." / ".." / "assets" / "tone";
  gAssetRoot = fs::weakly_canonical(gAssetRoot);
  std::printf("Amp DSP host tests (assets: %s)\n", gAssetRoot.string().c_str());

  runTest("RealFft512 matches naive DFT + iOS radix-2 oracle", testRealFftMatchesNaiveDftAndIosOracle);
  runTest("Convolver delta exact across head + FFT tail", testConvolverDeltaMatchesImpulseAcrossHeadAndTail);
  runTest("Convolver random IR x block sizes {1,64,100,256,480,1024} vs direct conv",
          testConvolverRandomIrAllBlockSizesMatchesDirectConvolution);
  runTest("All 64 bundled .nam load (file+bytes) & run", testAllBundledNamModelsLoadAndRun);
  runTest("All 12 bundled IRs load (file+bytes, 44.1/48/96k)", testAllBundledIrsLoadFromFileAndBytes);
  runTest("All 4 bundled DI loops load (file+bytes) & audition", testAllBundledDiLoopsLoadAndAudition);
  runTest("Full chain presets (Mayer Solo, J-Rock Rhythm/Solo)", testFullChainPresetsProduceFiniteLimitedStereo);
  runTest("5 Drive modes finite & distinct", testAllFiveDriveModesFiniteAndDistinct);
  runTest("Section pan / level offset", testSectionPanLevelAndTunerMute);
  runTest("HotSwapSlot rapid swaps + crossfade + GC", testHotSwapRapidSwapsStayFiniteAndReclaim);
  runTest("SampleRateAdaptedNam 44.1/96k + DI survives prepare", testSampleRateAdaptedNamAndPrepare);
  runTest("Synthetic Linear NAM exact + adversarial JSON", testSyntheticLinearNamExactAndAdversarialJson);
  runTest("YIN tuner E2/A2/E4 + tunerMute", testYinTunerDetectsOpenStrings);
  runTest("StereoSpscRingBuffer priming/transfer/underrun/drift", testRingBufferPrimingTransferUnderrunAndDrift);
  runTest("StereoSpscRingBuffer threaded SPSC stress", testRingBufferThreadedSpscStress);
  runTest("Render telemetry record/drain/reset", testRenderTelemetryRecordsAndDrains);
  runTest("PCM input converters (FLOAT/I32/I24/I16 x mono/stereo/quad)",
          testPcmInputConvertersAllFormatsAndChannelLayouts);
  runTest("PCM output encoders (FLOAT/I32/I24/I16 x mono/stereo/quad + clamp)",
          testPcmOutputEncodersAllFormatsAndChannelLayouts);
  runTest("Raw input peak tracks pre-trim signal", testRawInputPeakTracksPreTrimSignal);
  runTest("FullDuplexPullPolicy drain/mismatch/drift/underrun",
          testFullDuplexPullDrainMismatchDriftAndUnderrun);
  runTest("USB Audio descriptor parser (RODE AI-1 UAC1, UAC2, malformed, URB framing)",
          testUsbAudioDescriptorsRodeAi1Uac1Uac2AndEdgeCases);
  runTest("Amp loudness norm baked into SampleRateAdaptedNam (crossfade continuity + independent clamp)",
          testAmpLoudnessNormCrossfadeContinuityAndClamping);

  std::printf("\n%d tests, %d passed, %d failed | %d checks, %d failed\n", gTests,
              gTests - gTestFailures, gTestFailures, gChecks, gFailures);
  return gFailures == 0 ? 0 : 1;
}
