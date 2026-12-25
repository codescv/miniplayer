#ifndef MINIPLAYER_AMP_DSP_NAM_MODEL_ENGINE_H_
#define MINIPLAYER_AMP_DSP_NAM_MODEL_ENGINE_H_

#include <cstddef>
#include <cstdint>
#include <memory>
#include <string>
#include <vector>

namespace miniplayer::amp {

struct NamMetadata {
  std::string architecture;
  std::string version;
  double sampleRate = 48000.0;
  bool hasSampleRate = false;
  bool hasInputLevelDbu = false;
  double inputLevelDbu = 12.0;
  bool hasOutputLevelDbu = false;
  double outputLevelDbu = 12.0;
  bool hasLoudness = false;
  double loudness = -18.0;
  bool isSlimmable = false;
  std::vector<int> allowedChannels;
  int weightCount = 0;
};

/// Real-time safe Neural Amp Modeler inference engine (WaveNet A1/A2, LSTM,
/// ConvNet, Linear). Loading happens on a background thread; `process` performs
/// zero heap allocations and zero locks.
class NamModel {
 public:
  virtual ~NamModel() = default;

  virtual void reset() = 0;
  /// Feeds silent frames on a background thread so layer biases reach steady
  /// state before live swap (8192 covers full NAM A2 WaveNet receptive field).
  virtual void prewarm(int frames = 8192);
  /// Processes `numFrames` mono samples from `input` into `output` (`input ==
  /// output` allowed).
  virtual void process(const float* input, float* output, int numFrames) = 0;
  /// Optional A2 slimmable quality ratio in [0.0, 1.0]. No-op for non-slimmable
  /// models.
  virtual void setSlimRatio(float ratio) { (void)ratio; }

  const NamMetadata& metadata() const { return metadata_; }

  /// Parses a `.nam` JSON string and preallocates real-time scratch for up to
  /// `maxBlockSize` frames. Returns nullptr and fills `errorOut` on failure.
  static std::unique_ptr<NamModel> loadFromJson(
      const std::string& jsonText, int maxBlockSize,
      std::string* errorOut = nullptr);

  /// Parses a `.nam` JSON document directly from raw UTF-8 bytes (zero extra
  /// copy; tolerates a leading UTF-8 BOM). Used for bundled Android assets.
  static std::unique_ptr<NamModel> loadFromJsonBytes(
      const uint8_t* data, size_t size, int maxBlockSize,
      std::string* errorOut = nullptr);

  /// Convenience wrapper that loads a `.nam` file from disk.
  static std::unique_ptr<NamModel> loadFromFile(
      const std::string& filePath, int maxBlockSize,
      std::string* errorOut = nullptr);

 protected:
  NamMetadata metadata_;
};

/// Wraps a `NamModel` with automatic zero-allocation linear/cubic resampling
/// when the model's trained sample rate differs from the host audio engine's
/// sample rate.
class SampleRateAdaptedNam {
 public:
  SampleRateAdaptedNam(std::unique_ptr<NamModel> model, double hostSampleRate,
                       int maxBlockSize, float stageCompensationDb = 0.0f,
                       float loudnessNormDb = 0.0f);

  void reset();
  void process(const float* input, float* output, int numFrames);
  void setSlimRatio(float ratio);
  const NamMetadata& metadata() const { return model_->metadata(); }
  bool needsResampling() const { return needsResample_; }

 private:
  std::unique_ptr<NamModel> model_;
  double hostSampleRate_ = 48000.0;
  double modelSampleRate_ = 48000.0;
  int maxBlockSize_ = 1024;
  bool needsResample_ = false;
  double ratio_ = 1.0;  // modelRate / hostRate
  double inPhase_ = 0.0;
  double outPhase_ = 0.0;
  float lastIn_ = 0.0f;
  std::vector<float> resampledIn_;
  std::vector<float> resampledOut_;
  std::vector<float> outFifo_;
  int outFifoCount_ = 0;
  float stageGainLinear_ = 1.0f;
};

}  // namespace miniplayer::amp

#endif  // MINIPLAYER_AMP_DSP_NAM_MODEL_ENGINE_H_
