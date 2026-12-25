#include "NamModelEngine.h"

#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <fstream>
#if defined(__ARM_NEON) || defined(__aarch64__)
#include <arm_neon.h>
#endif
#include <ios>
#include <map>
#include <memory>
#include <span>  // NOLINT(build/c++20)
#include <sstream>
#include <string_view>
#include <utility>

namespace miniplayer::amp {
namespace {

// MARK: - Minimal Zero-Dependency JSON Parser

struct JsonValue {
  enum class Type { Null, Bool, Number, String, Array, Object };
  Type type = Type::Null;
  bool boolVal = false;
  double numVal = 0.0;
  std::string strVal;
  std::vector<JsonValue> arrVal;
  std::map<std::string, JsonValue> objVal;

  bool isNull() const { return type == Type::Null; }
  bool isBool() const { return type == Type::Bool; }
  bool isNumber() const { return type == Type::Number; }
  bool isString() const { return type == Type::String; }
  bool isArray() const { return type == Type::Array; }
  bool isObject() const { return type == Type::Object; }

  const JsonValue* get(const std::string& key) const {
    if (type != Type::Object) return nullptr;
    auto it = objVal.find(key);
    return it == objVal.end() ? nullptr : &it->second;
  }

  int asInt(int fallback = 0) const {
    return type == Type::Number ? static_cast<int>(std::llround(numVal))
                                : fallback;
  }
  double asDouble(double fallback = 0.0) const {
    return type == Type::Number ? numVal : fallback;
  }
  bool asBool(bool fallback = false) const {
    return type == Type::Bool ? boolVal : fallback;
  }
  std::string asString(const std::string& fallback = "") const {
    return type == Type::String ? strVal : fallback;
  }
};

class JsonParser {
 public:
  explicit JsonParser(std::string_view src) : src_(src) {}

  bool parse(JsonValue& out, std::string* err) {
    skipWs();
    if (!parseValue(out, err)) return false;
    skipWs();
    if (pos_ != src_.size()) {
      setErr(err, "Trailing characters after JSON root");
      return false;
    }
    return true;
  }

 private:
  std::string_view src_;
  size_t pos_ = 0;

  static void setErr(std::string* err, const char* msg) {
    if (err && err->empty()) *err = msg;
  }

  void skipWs() {
    while (pos_ < src_.size() && (src_[pos_] == ' ' || src_[pos_] == '\t' ||
                                  src_[pos_] == '\n' || src_[pos_] == '\r')) {
      ++pos_;
    }
  }

  static constexpr int kMaxJsonDepth = 64;
  int depth_ = 0;

  bool parseValue(JsonValue& out, std::string* err) {
    if (depth_ >= kMaxJsonDepth) {
      setErr(err, "JSON nesting depth limit exceeded");
      return false;
    }
    skipWs();
    if (pos_ >= src_.size()) {
      setErr(err, "Unexpected end of JSON");
      return false;
    }
    char c = src_[pos_];
    if (c == '{') return parseObject(out, err);
    if (c == '[') return parseArray(out, err);
    if (c == '"') {
      out.type = JsonValue::Type::String;
      return parseString(out.strVal, err);
    }
    if (c == 't') {
      if (src_.size() - pos_ >= 4 && src_.substr(pos_, 4) == "true") {
        pos_ += 4;
        out.type = JsonValue::Type::Bool;
        out.boolVal = true;
        return true;
      }
      setErr(err, "Invalid token");
      return false;
    }
    if (c == 'f') {
      if (src_.size() - pos_ >= 5 && src_.substr(pos_, 5) == "false") {
        pos_ += 5;
        out.type = JsonValue::Type::Bool;
        out.boolVal = false;
        return true;
      }
      setErr(err, "Invalid token");
      return false;
    }
    if (c == 'n') {
      if (src_.size() - pos_ >= 4 && src_.substr(pos_, 4) == "null") {
        pos_ += 4;
        out.type = JsonValue::Type::Null;
        return true;
      }
      setErr(err, "Invalid token");
      return false;
    }
    if (c == '-' || (c >= '0' && c <= '9')) return parseNumber(out, err);
    setErr(err, "Unexpected JSON character");
    return false;
  }

  bool parseString(std::string& out, std::string* err) {
    if (pos_ >= src_.size() || src_[pos_] != '"') return false;
    ++pos_;
    out.clear();
    while (pos_ < src_.size()) {
      char c = src_[pos_++];
      if (c == '"') return true;
      if (c == '\\') {
        if (pos_ >= src_.size()) {
          setErr(err, "Unterminated escape sequence");
          return false;
        }
        char e = src_[pos_++];
        switch (e) {
          case '"':
            out.push_back('"');
            break;
          case '\\':
            out.push_back('\\');
            break;
          case '/':
            out.push_back('/');
            break;
          case 'b':
            out.push_back('\b');
            break;
          case 'f':
            out.push_back('\f');
            break;
          case 'n':
            out.push_back('\n');
            break;
          case 'r':
            out.push_back('\r');
            break;
          case 't':
            out.push_back('\t');
            break;
          case 'u': {
            if (src_.size() - pos_ < 4) {
              setErr(err, "Invalid unicode escape");
              return false;
            }
            unsigned int cp = 0;
            for (size_t k = 0; k < 4; ++k) {
              char h = src_[pos_ + k];
              cp <<= 4;
              if (h >= '0' && h <= '9')
                cp |= (h - '0');
              else if (h >= 'a' && h <= 'f')
                cp |= (h - 'a' + 10);
              else if (h >= 'A' && h <= 'F')
                cp |= (h - 'A' + 10);
              else {
                setErr(err, "Invalid hex digit in unicode escape");
                return false;
              }
            }
            pos_ += 4;
            if (cp < 0x80) {
              out.push_back(static_cast<char>(cp));
            } else if (cp < 0x800) {
              out.push_back(static_cast<char>(0xC0 | (cp >> 6)));
              out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
            } else {
              out.push_back(static_cast<char>(0xE0 | (cp >> 12)));
              out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
              out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
            }
            break;
          }
          default:
            out.push_back(e);
            break;
        }
      } else {
        out.push_back(c);
      }
    }
    setErr(err, "Unterminated string");
    return false;
  }

  bool parseNumber(JsonValue& out, std::string* err) {
    size_t end = pos_;
    if (end < src_.size() && src_[end] == '-') ++end;
    bool hasDigit = false;
    while (end < src_.size() && src_[end] >= '0' && src_[end] <= '9') {
      hasDigit = true;
      ++end;
    }
    if (end < src_.size() && src_[end] == '.') {
      ++end;
      while (end < src_.size() && src_[end] >= '0' && src_[end] <= '9') {
        hasDigit = true;
        ++end;
      }
    }
    if (!hasDigit) {
      setErr(err, "Invalid number");
      return false;
    }
    if (end < src_.size() && (src_[end] == 'e' || src_[end] == 'E')) {
      size_t expPos = end + 1;
      if (expPos < src_.size() &&
          (src_[expPos] == '+' || src_[expPos] == '-')) {
        ++expPos;
      }
      size_t expDigits = expPos;
      while (expDigits < src_.size() && src_[expDigits] >= '0' &&
             src_[expDigits] <= '9') {
        ++expDigits;
      }
      if (expDigits > expPos) end = expDigits;
    }

    const std::string_view token = src_.substr(pos_, end - pos_);
    std::array<char, 128> stackBuf{};
    std::string heapBuf;
    const char* cStr = nullptr;
    if (token.size() < stackBuf.size()) {
      std::copy(token.begin(), token.end(), stackBuf.begin());
      stackBuf[token.size()] = '\0';
      cStr = stackBuf.data();
    } else {
      heapBuf.assign(token);
      cStr = heapBuf.c_str();
    }
    char* next = nullptr;
    double v = std::strtod(cStr, &next);
    if (next == cStr) {
      setErr(err, "Invalid number");
      return false;
    }
    pos_ = end;
    out.type = JsonValue::Type::Number;
    out.numVal = v;
    return true;
  }

  bool parseArray(JsonValue& out, std::string* err) {
    ++depth_;
    ++pos_;  // '['
    out.type = JsonValue::Type::Array;
    skipWs();
    if (pos_ < src_.size() && src_[pos_] == ']') {
      ++pos_;
      --depth_;
      return true;
    }
    while (pos_ < src_.size()) {
      JsonValue elem;
      if (!parseValue(elem, err)) {
        --depth_;
        return false;
      }
      out.arrVal.push_back(std::move(elem));
      skipWs();
      if (pos_ < src_.size() && src_[pos_] == ',') {
        ++pos_;
        continue;
      }
      if (pos_ < src_.size() && src_[pos_] == ']') {
        ++pos_;
        --depth_;
        return true;
      }
      setErr(err, "Expected ',' or ']' in array");
      --depth_;
      return false;
    }
    setErr(err, "Unterminated array");
    --depth_;
    return false;
  }

  bool parseObject(JsonValue& out, std::string* err) {
    ++depth_;
    ++pos_;  // '{'
    out.type = JsonValue::Type::Object;
    skipWs();
    if (pos_ < src_.size() && src_[pos_] == '}') {
      ++pos_;
      --depth_;
      return true;
    }
    while (pos_ < src_.size()) {
      skipWs();
      std::string key;
      if (!parseString(key, err)) {
        --depth_;
        return false;
      }
      skipWs();
      if (pos_ >= src_.size() || src_[pos_] != ':') {
        setErr(err, "Expected ':' after object key");
        --depth_;
        return false;
      }
      ++pos_;
      JsonValue val;
      if (!parseValue(val, err)) {
        --depth_;
        return false;
      }
      out.objVal.emplace(std::move(key), std::move(val));
      skipWs();
      if (pos_ < src_.size() && src_[pos_] == ',') {
        ++pos_;
        continue;
      }
      if (pos_ < src_.size() && src_[pos_] == '}') {
        ++pos_;
        --depth_;
        return true;
      }
      setErr(err, "Expected ',' or '}' in object");
      --depth_;
      return false;
    }
    setErr(err, "Unterminated object");
    --depth_;
    return false;
  }
};

// MARK: - Math / SIMD Helpers

/// Computes C = alpha * A * B + beta * C (row-major).
/// A: (M x K, lda), B: (K x N, ldb), C: (M x N, ldc).
/// Optional `initBias` (length >= M): when non-null and `beta == 0.0f`,
/// initializes each output row `m` with `initBias[m]` before accumulating.
inline void sgemmRowMajor(int M, int N, int K, float alpha,
                          std::span<const float> A, int lda,
                          std::span<const float> B, int ldb, float beta,
                          std::span<float> C, int ldc,
                          const float* initBias = nullptr) {
  if (M <= 0 || N <= 0 || K <= 0) return;
  const float* __restrict aBase = A.data();
  const float* __restrict bBase = B.data();
  float* __restrict cBase = C.data();

  // Outer-product / 4-row streaming microkernel: streams each B row `bRow[0..N)`
  // contiguously through SIMD FMAs into 4 contiguous C rows (`c0..c3`), keeping
  // L1 prefetching 100% linear and avoiding register spills on both x86 SSE and
  // ARM64 NEON.
  int m = 0;
  for (; m + 3 < M; m += 4) {
    float* __restrict c0 = cBase + static_cast<size_t>(m) * ldc;
    float* __restrict c1 = cBase + static_cast<size_t>(m + 1) * ldc;
    float* __restrict c2 = cBase + static_cast<size_t>(m + 2) * ldc;
    float* __restrict c3 = cBase + static_cast<size_t>(m + 3) * ldc;
    const float* __restrict a0 = aBase + static_cast<size_t>(m) * lda;
    const float* __restrict a1 = aBase + static_cast<size_t>(m + 1) * lda;
    const float* __restrict a2 = aBase + static_cast<size_t>(m + 2) * lda;
    const float* __restrict a3 = aBase + static_cast<size_t>(m + 3) * lda;

    int kStart = 0;
    if (beta == 0.0f) {
      if (initBias != nullptr) {
        const float b0 = initBias[m];
        const float b1 = initBias[m + 1];
        const float b2 = initBias[m + 2];
        const float b3 = initBias[m + 3];
        const float a00 = alpha * a0[0];
        const float a10 = alpha * a1[0];
        const float a20 = alpha * a2[0];
        const float a30 = alpha * a3[0];
        const float* __restrict bRow = bBase;
        for (int n = 0; n < N; ++n) {
          const float bv = bRow[n];
          c0[n] = b0 + a00 * bv;
          c1[n] = b1 + a10 * bv;
          c2[n] = b2 + a20 * bv;
          c3[n] = b3 + a30 * bv;
        }
        kStart = 1;
      } else {
        const float a00 = alpha * a0[0];
        const float a10 = alpha * a1[0];
        const float a20 = alpha * a2[0];
        const float a30 = alpha * a3[0];
        const float* __restrict bRow = bBase;
        for (int n = 0; n < N; ++n) {
          const float bv = bRow[n];
          c0[n] = a00 * bv;
          c1[n] = a10 * bv;
          c2[n] = a20 * bv;
          c3[n] = a30 * bv;
        }
        kStart = 1;
      }
    } else if (beta != 1.0f) {
      for (int n = 0; n < N; ++n) {
        c0[n] *= beta;
        c1[n] *= beta;
        c2[n] *= beta;
        c3[n] *= beta;
      }
    }

    int k = kStart;
#if defined(__aarch64__)
    // ARM64 NEON 4x4 streaming microkernel: 4 output rows x 4 input channels
    // per pass (4 accumulators + 4 input vectors + 4 weight vectors = 12/32
    // NEON registers, zero spills, linear L1 prefetch, 4x fewer C RMWs).
    for (; k + 3 < K; k += 4) {
      const float* __restrict b0 = bBase + static_cast<size_t>(k) * ldb;
      const float* __restrict b1 = bBase + static_cast<size_t>(k + 1) * ldb;
      const float* __restrict b2 = bBase + static_cast<size_t>(k + 2) * ldb;
      const float* __restrict b3 = bBase + static_cast<size_t>(k + 3) * ldb;
      const float32x4_t va = vdupq_n_f32(alpha);
      const float32x4_t w0 = vmulq_f32(vld1q_f32(a0 + k), va);
      const float32x4_t w1 = vmulq_f32(vld1q_f32(a1 + k), va);
      const float32x4_t w2 = vmulq_f32(vld1q_f32(a2 + k), va);
      const float32x4_t w3 = vmulq_f32(vld1q_f32(a3 + k), va);
      int n = 0;
      for (; n + 3 < N; n += 4) {
        float32x4_t r0 = vld1q_f32(c0 + n);
        float32x4_t r1 = vld1q_f32(c1 + n);
        float32x4_t r2 = vld1q_f32(c2 + n);
        float32x4_t r3 = vld1q_f32(c3 + n);
        const float32x4_t v0 = vld1q_f32(b0 + n);
        const float32x4_t v1 = vld1q_f32(b1 + n);
        const float32x4_t v2 = vld1q_f32(b2 + n);
        const float32x4_t v3 = vld1q_f32(b3 + n);
        r0 = vfmaq_laneq_f32(r0, v0, w0, 0);
        r1 = vfmaq_laneq_f32(r1, v0, w1, 0);
        r2 = vfmaq_laneq_f32(r2, v0, w2, 0);
        r3 = vfmaq_laneq_f32(r3, v0, w3, 0);
        r0 = vfmaq_laneq_f32(r0, v1, w0, 1);
        r1 = vfmaq_laneq_f32(r1, v1, w1, 1);
        r2 = vfmaq_laneq_f32(r2, v1, w2, 1);
        r3 = vfmaq_laneq_f32(r3, v1, w3, 1);
        r0 = vfmaq_laneq_f32(r0, v2, w0, 2);
        r1 = vfmaq_laneq_f32(r1, v2, w1, 2);
        r2 = vfmaq_laneq_f32(r2, v2, w2, 2);
        r3 = vfmaq_laneq_f32(r3, v2, w3, 2);
        r0 = vfmaq_laneq_f32(r0, v3, w0, 3);
        r1 = vfmaq_laneq_f32(r1, v3, w1, 3);
        r2 = vfmaq_laneq_f32(r2, v3, w2, 3);
        r3 = vfmaq_laneq_f32(r3, v3, w3, 3);
        vst1q_f32(c0 + n, r0);
        vst1q_f32(c1 + n, r1);
        vst1q_f32(c2 + n, r2);
        vst1q_f32(c3 + n, r3);
      }
      for (; n < N; ++n) {
        const float s0 = b0[n], s1 = b1[n], s2 = b2[n], s3 = b3[n];
        c0[n] += alpha * (a0[k]*s0 + a0[k+1]*s1 + a0[k+2]*s2 + a0[k+3]*s3);
        c1[n] += alpha * (a1[k]*s0 + a1[k+1]*s1 + a1[k+2]*s2 + a1[k+3]*s3);
        c2[n] += alpha * (a2[k]*s0 + a2[k+1]*s1 + a2[k+2]*s2 + a2[k+3]*s3);
        c3[n] += alpha * (a3[k]*s0 + a3[k+1]*s1 + a3[k+2]*s2 + a3[k+3]*s3);
      }
    }
#endif
    // Unroll K by 2 so C is read/written half as often per block while staying
    // comfortably inside 16 SIMD registers (verified fastest on x86_64 & ARMv7).
    for (; k + 1 < K; k += 2) {
      const float a0k0 = alpha * a0[k];
      const float a1k0 = alpha * a1[k];
      const float a2k0 = alpha * a2[k];
      const float a3k0 = alpha * a3[k];
      const float a0k1 = alpha * a0[k + 1];
      const float a1k1 = alpha * a1[k + 1];
      const float a2k1 = alpha * a2[k + 1];
      const float a3k1 = alpha * a3[k + 1];
      const float* __restrict bRow0 = bBase + static_cast<size_t>(k) * ldb;
      const float* __restrict bRow1 = bBase + static_cast<size_t>(k + 1) * ldb;
      for (int n = 0; n < N; ++n) {
        const float bv0 = bRow0[n];
        const float bv1 = bRow1[n];
        c0[n] += a0k0 * bv0 + a0k1 * bv1;
        c1[n] += a1k0 * bv0 + a1k1 * bv1;
        c2[n] += a2k0 * bv0 + a2k1 * bv1;
        c3[n] += a3k0 * bv0 + a3k1 * bv1;
      }
    }
    for (; k < K; ++k) {
      const float a0k = alpha * a0[k];
      const float a1k = alpha * a1[k];
      const float a2k = alpha * a2[k];
      const float a3k = alpha * a3[k];
      const float* __restrict bRow = bBase + static_cast<size_t>(k) * ldb;
      for (int n = 0; n < N; ++n) {
        const float bv = bRow[n];
        c0[n] += a0k * bv;
        c1[n] += a1k * bv;
        c2[n] += a2k * bv;
        c3[n] += a3k * bv;
      }
    }
  }
  for (; m < M; ++m) {
    float* __restrict cRow = cBase + static_cast<size_t>(m) * ldc;
    const float* __restrict aRow = aBase + static_cast<size_t>(m) * lda;
    if (beta == 0.0f) {
      const float bInit = initBias ? initBias[m] : 0.0f;
      const float a00 = alpha * aRow[0];
      const float* __restrict bRow = bBase;
      for (int n = 0; n < N; ++n) cRow[n] = bInit + a00 * bRow[n];
      for (int k = 1; k < K; ++k) {
        const float aik = alpha * aRow[k];
        const float* __restrict bR = bBase + static_cast<size_t>(k) * ldb;
        for (int n = 0; n < N; ++n) cRow[n] += aik * bR[n];
      }
    } else {
      if (beta != 1.0f) {
        for (int n = 0; n < N; ++n) cRow[n] *= beta;
      }
      for (int k = 0; k < K; ++k) {
        const float aik = alpha * aRow[k];
        const float* __restrict bR = bBase + static_cast<size_t>(k) * ldb;
        for (int n = 0; n < N; ++n) cRow[n] += aik * bR[n];
      }
    }
  }
}

/// Branchless, SIMD-auto-vectorizable Padé [9/8] rational approximation of
/// `tanh(x)` with normalized coefficients. Max absolute error across all finite
/// floats is < 7e-6 (-103 dB), odd-symmetric, monotonic, and saturates cleanly
/// to [-1, 1] without calling libm `std::tanh`.
inline float preciseFastTanh(float x) {
  const float xc = x > 7.0f ? 7.0f : (x < -7.0f ? -7.0f : x);
  const float x2 = xc * xc;
  constexpr float kN1 = 4729725.0f / 34459425.0f;
  constexpr float kN2 = 135135.0f / 34459425.0f;
  constexpr float kN3 = 990.0f / 34459425.0f;
  constexpr float kN4 = 1.0f / 34459425.0f;
  constexpr float kD1 = 16216200.0f / 34459425.0f;
  constexpr float kD2 = 945945.0f / 34459425.0f;
  constexpr float kD3 = 13860.0f / 34459425.0f;
  constexpr float kD4 = 45.0f / 34459425.0f;
  const float num =
      xc * (1.0f + x2 * (kN1 + x2 * (kN2 + x2 * (kN3 + x2 * kN4))));
  const float den =
      1.0f + x2 * (kD1 + x2 * (kD2 + x2 * (kD3 + x2 * kD4)));
  const float y = num / den;
  return y > 1.0f ? 1.0f : (y < -1.0f ? -1.0f : y);
}

inline void vectorTanhInPlace(std::span<float> data) {
  const int count = static_cast<int>(data.size());
  if (count <= 0) return;
  float* __restrict p = data.data();
  for (int i = 0; i < count; ++i) p[i] = preciseFastTanh(p[i]);
}

inline float fastTanh(float x) {
  if (x < -3.0f) return -1.0f;
  if (x > 3.0f) return 1.0f;
  const float x2 = x * x;
  return x * (27.0f + x2) / (27.0f + 9.0f * x2);
}

inline float sigmoidf(float x) {
  return 0.5f + 0.5f * preciseFastTanh(0.5f * x);
}

// MARK: - Activations

enum class ActType {
  Identity,
  Tanh,
  FastTanh,
  HardTanh,
  LeakyHardTanh,
  Sigmoid,
  SoftSigmoid,
  Softsign,
  ReLU,
  LeakyReLU,
  PReLU,
  SiLU,
  GELU,
  ELU,
  HardSwish,
};

struct ActivationSpec {
  ActType type = ActType::Tanh;
  float negativeSlope = 0.01f;
  float minVal = -1.0f;
  float maxVal = 1.0f;
  float minSlope = 0.01f;
  float maxSlope = 0.01f;
  std::vector<float> preluSlopes;
};

enum class GatingMode { None, Gated, Blended };

ActivationSpec parseSingleActivation(const JsonValue* v) {
  ActivationSpec spec;
  if (!v || v->isNull()) {
    spec.type = ActType::Identity;
    return spec;
  }
  std::string name;
  if (v->isString()) {
    name = v->asString();
  } else if (v->isObject()) {
    if (const auto* t = v->get("type"))
      name = t->asString();
    else if (const auto* n = v->get("name"))
      name = n->asString();
    if (const auto* ns = v->get("negative_slope"))
      spec.negativeSlope = static_cast<float>(ns->asDouble(0.01));
    if (const auto* mv = v->get("min_val"))
      spec.minVal = static_cast<float>(mv->asDouble(-1.0));
    if (const auto* xv = v->get("max_val"))
      spec.maxVal = static_cast<float>(xv->asDouble(1.0));
    if (const auto* ms = v->get("min_slope"))
      spec.minSlope = static_cast<float>(ms->asDouble(0.01));
    if (const auto* xs = v->get("max_slope"))
      spec.maxSlope = static_cast<float>(xs->asDouble(0.01));
    if (const auto* ps = v->get("negative_slopes"); ps && ps->isArray()) {
      for (const auto& e : ps->arrVal)
        spec.preluSlopes.push_back(static_cast<float>(e.asDouble(0.25)));
    }
  }
  if (name == "Tanh")
    spec.type = ActType::Tanh;
  else if (name == "Fasttanh" || name == "FastTanh")
    spec.type = ActType::FastTanh;
  else if (name == "Hardtanh" || name == "HardTanh")
    spec.type = ActType::HardTanh;
  else if (name == "LeakyHardtanh" || name == "LeakyHardTanh")
    spec.type = ActType::LeakyHardTanh;
  else if (name == "Sigmoid")
    spec.type = ActType::Sigmoid;
  else if (name == "Softsigmoid" || name == "SoftSigmoid")
    spec.type = ActType::SoftSigmoid;
  else if (name == "Softsign")
    spec.type = ActType::Softsign;
  else if (name == "ReLU")
    spec.type = ActType::ReLU;
  else if (name == "LeakyReLU")
    spec.type = ActType::LeakyReLU;
  else if (name == "PReLU")
    spec.type = ActType::PReLU;
  else if (name == "SiLU" || name == "Swish")
    spec.type = ActType::SiLU;
  else if (name == "GELU")
    spec.type = ActType::GELU;
  else if (name == "ELU")
    spec.type = ActType::ELU;
  else if (name == "Hardswish" || name == "HardSwish")
    spec.type = ActType::HardSwish;
  else if (name == "Identity" || name.empty())
    spec.type = ActType::Identity;
  else
    spec.type = ActType::Tanh;
  return spec;
}

void applyActivation(const ActivationSpec& spec, std::span<float> data,
                     int channels, int frames, int stride) {
  switch (spec.type) {
    case ActType::Identity:
      return;
    case ActType::Tanh:
      if (stride == frames) {
        vectorTanhInPlace(data.first(static_cast<size_t>(channels) * frames));
      } else {
        for (int c = 0; c < channels; ++c)
          vectorTanhInPlace(
              data.subspan(static_cast<size_t>(c) * stride, frames));
      }
      return;
    case ActType::FastTanh:
      for (int c = 0; c < channels; ++c) {
        const std::span<float> row =
            data.subspan(static_cast<size_t>(c) * stride, frames);
        for (int n = 0; n < frames; ++n) row[n] = fastTanh(row[n]);
      }
      return;
    case ActType::HardTanh:
      for (int c = 0; c < channels; ++c) {
        const std::span<float> row =
            data.subspan(static_cast<size_t>(c) * stride, frames);
        for (int n = 0; n < frames; ++n)
          row[n] = std::clamp(row[n], spec.minVal, spec.maxVal);
      }
      return;
    case ActType::LeakyHardTanh:
      for (int c = 0; c < channels; ++c) {
        const std::span<float> row =
            data.subspan(static_cast<size_t>(c) * stride, frames);
        for (int n = 0; n < frames; ++n) {
          float x = row[n];
          if (x < spec.minVal)
            row[n] = (x - spec.minVal) * spec.minSlope + spec.minVal;
          else if (x > spec.maxVal)
            row[n] = (x - spec.maxVal) * spec.maxSlope + spec.maxVal;
        }
      }
      return;
    case ActType::Sigmoid:
      for (int c = 0; c < channels; ++c) {
        const std::span<float> row =
            data.subspan(static_cast<size_t>(c) * stride, frames);
        for (int n = 0; n < frames; ++n) row[n] = sigmoidf(row[n]);
      }
      return;
    case ActType::SoftSigmoid:
      for (int c = 0; c < channels; ++c) {
        const std::span<float> row =
            data.subspan(static_cast<size_t>(c) * stride, frames);
        for (int n = 0; n < frames; ++n) {
          float x = row[n];
          row[n] = 0.5f * (1.0f + x / (1.0f + std::fabs(x)));
        }
      }
      return;
    case ActType::Softsign:
      for (int c = 0; c < channels; ++c) {
        const std::span<float> row =
            data.subspan(static_cast<size_t>(c) * stride, frames);
        for (int n = 0; n < frames; ++n) {
          float x = row[n];
          row[n] = x / (1.0f + std::fabs(x));
        }
      }
      return;
    case ActType::ReLU:
      if (stride == frames) {
        float* __restrict p = data.data();
        const int total = channels * frames;
        for (int i = 0; i < total; ++i) p[i] = p[i] > 0.0f ? p[i] : 0.0f;
      } else {
        for (int c = 0; c < channels; ++c) {
          float* __restrict row = data.data() + static_cast<size_t>(c) * stride;
          for (int n = 0; n < frames; ++n) row[n] = row[n] > 0.0f ? row[n] : 0.0f;
        }
      }
      return;
    case ActType::LeakyReLU: {
      const float slope = spec.negativeSlope;
      if (stride == frames) {
        float* __restrict p = data.data();
        const int total = channels * frames;
        for (int i = 0; i < total; ++i) p[i] = p[i] > 0.0f ? p[i] : p[i] * slope;
      } else {
        for (int c = 0; c < channels; ++c) {
          float* __restrict row = data.data() + static_cast<size_t>(c) * stride;
          for (int n = 0; n < frames; ++n)
            row[n] = row[n] > 0.0f ? row[n] : row[n] * slope;
        }
      }
      return;
    }
    case ActType::PReLU:
      for (int c = 0; c < channels; ++c) {
        float slope = (!spec.preluSlopes.empty())
                          ? spec.preluSlopes[std::min<size_t>(
                                c, spec.preluSlopes.size() - 1)]
                          : spec.negativeSlope;
        const std::span<float> row =
            data.subspan(static_cast<size_t>(c) * stride, frames);
        for (int n = 0; n < frames; ++n)
          row[n] = row[n] > 0.0f ? row[n] : row[n] * slope;
      }
      return;
    case ActType::SiLU:
      for (int c = 0; c < channels; ++c) {
        const std::span<float> row =
            data.subspan(static_cast<size_t>(c) * stride, frames);
        for (int n = 0; n < frames; ++n) row[n] = row[n] * sigmoidf(row[n]);
      }
      return;
    case ActType::GELU:
      for (int c = 0; c < channels; ++c) {
        const std::span<float> row =
            data.subspan(static_cast<size_t>(c) * stride, frames);
        for (int n = 0; n < frames; ++n) {
          float x = row[n];
          row[n] = 0.5f * x * (1.0f + std::erff(x * 0.7071067811865475f));
        }
      }
      return;
    case ActType::ELU:
      for (int c = 0; c < channels; ++c) {
        const std::span<float> row =
            data.subspan(static_cast<size_t>(c) * stride, frames);
        for (int n = 0; n < frames; ++n) {
          float x = row[n];
          row[n] = x >= 0.0f ? x : std::expm1f(x);
        }
      }
      return;
    case ActType::HardSwish:
      for (int c = 0; c < channels; ++c) {
        const std::span<float> row =
            data.subspan(static_cast<size_t>(c) * stride, frames);
        for (int n = 0; n < frames; ++n) {
          float x = row[n];
          if (x <= -3.0f)
            row[n] = 0.0f;
          else if (x < 3.0f)
            row[n] = x * (x + 3.0f) / 6.0f;
        }
      }
      return;
  }
}

// MARK: - Causal 1D Convolution (Supports groups, dilation, slimmable slicing)

struct CausalConv1d {
  int inChannels = 0;
  int outChannels = 0;
  int kernelSize = 1;
  int dilation = 1;
  int groups = 1;
  bool hasBias = false;
  int histLen = 0;
  int maxBlock = 0;
  int stateStride = 0;
  int writePos = 0;

  // Weights reorganized per tap k in [0..kernelSize):
  // tapWeights[k] has shape [outChannels, inChannels / groups] row-major.
  std::vector<std::vector<float>> tapWeights;
  std::vector<float> bias;
  // Sliding causal buffer with slack space to amortize compaction:
  // [inChannels, stateStride], where stateStride = histLen + slack.
  std::vector<float> state;

  bool init(int inCh, int outCh, int kSize, int dil, int grp, bool biasFlag,
            int maxBlk, const std::vector<float>& flatWeights, size_t& cursor) {
    if (inCh <= 0 || outCh <= 0 || kSize <= 0 || dil <= 0 || grp <= 0)
      return false;
    if (inCh > 512 || outCh > 512 || kSize > 64 || dil > 65536) return false;
    if (inCh % grp != 0 || outCh % grp != 0) return false;
    const int64_t histLen64 =
        static_cast<int64_t>(kSize - 1) * static_cast<int64_t>(dil);
    if (histLen64 < 0 || histLen64 > 262144) return false;
    inChannels = inCh;
    outChannels = outCh;
    kernelSize = kSize;
    dilation = dil;
    groups = grp;
    hasBias = biasFlag;
    histLen = static_cast<int>(histLen64);
    maxBlock = maxBlk;
    const int slack = (histLen > 0) ? (maxBlock + 512) : maxBlock;
    stateStride = histLen + slack;
    writePos = histLen;

    const int inPerGroup = inChannels / groups;
    const size_t numW =
        static_cast<size_t>(outChannels) * inPerGroup * kernelSize;
    if (cursor + numW > flatWeights.size()) return false;

    tapWeights.assign(kernelSize,
                      std::vector<float>(
                          static_cast<size_t>(outChannels) * inPerGroup, 0.0f));
    // PyTorch flat layout: [outCh][inPerGroup][kernelSize]
    for (int o = 0; o < outChannels; ++o) {
      for (int i = 0; i < inPerGroup; ++i) {
        for (int k = 0; k < kernelSize; ++k) {
          tapWeights[k][static_cast<size_t>(o) * inPerGroup + i] =
              flatWeights[cursor++];
        }
      }
    }

    if (hasBias) {
      if (cursor + outChannels > flatWeights.size()) return false;
      bias.assign(flatWeights.begin() + cursor,
                  flatWeights.begin() + cursor + outChannels);
      cursor += outChannels;
    } else {
      bias.clear();
    }

    if (histLen > 0) {
      state.assign(static_cast<size_t>(inChannels) * stateStride, 0.0f);
    }
    return true;
  }

  void reset() {
    std::fill(state.begin(), state.end(), 0.0f);
    writePos = histLen;
  }

  /// Evaluates causal conv on `inData` [activeIn, frames] (row stride
  /// `inStride`) into `outData` [activeOut, frames] (row stride `outStride`).
  /// If `accumulate` is true, adds into `outData`; otherwise overwrites
  /// `outData`.
  void process(std::span<const float> inData, int inStride,
               std::span<float> outData, int outStride, int frames,
               bool accumulate = false, int activeIn = -1, int activeOut = -1,
               bool pairedOut = false) {
    const int useIn =
        activeIn > 0 ? std::min(activeIn, inChannels) : inChannels;
    const int useOut =
        activeOut > 0 ? std::min(activeOut, outChannels) : outChannels;

    // Fast path for kernelSize == 1, groups == 1, non-paired, !accumulate:
    // fuses bias initialization into register-blocked SGEMM (single write to C).
    if (kernelSize == 1 && groups == 1 && !(pairedOut && useOut < outChannels) &&
        !accumulate) {
      const std::span<const float> w(tapWeights[0]);
      sgemmRowMajor(useOut, frames, useIn, 1.0f, w, inChannels, inData,
                    inStride, 0.0f, outData, outStride,
                    hasBias ? bias.data() : nullptr);
      return;
    }

    // Fast path for multi-tap causal conv with groups == 1 and non-paired out:
    // uses slack-amortized history buffer + linear cache-friendly streaming
    // SGEMM (fusing bias into tap 0, unrolling K by 2 so C traffic is halved
    // without breaking sequential L1 prefetching).
    if (kernelSize > 1 && groups == 1 && !(pairedOut && useOut < outChannels)) {
      if (writePos + frames > stateStride) {
        const int shiftSrc = writePos - histLen;
        for (int c = 0; c < inChannels; ++c) {
          float* row = state.data() + static_cast<size_t>(c) * stateStride;
          std::memmove(row, row + shiftSrc,
                       static_cast<size_t>(histLen) * sizeof(float));
        }
        writePos = histLen;
      }
      for (int c = 0; c < useIn; ++c) {
        std::memcpy(state.data() + static_cast<size_t>(c) * stateStride +
                        writePos,
                    inData.data() + static_cast<size_t>(c) * inStride,
                    static_cast<size_t>(frames) * sizeof(float));
      }

      const std::span<const float> stateConst(state);
      const float* biasPtr = hasBias ? bias.data() : nullptr;
      if (accumulate && biasPtr != nullptr) {
        for (int o = 0; o < useOut; ++o) {
          float* __restrict r = outData.data() + static_cast<size_t>(o) * outStride;
          const float b = biasPtr[o];
          for (int n = 0; n < frames; ++n) r[n] += b;
        }
      }
      for (int tap = 0; tap < kernelSize; ++tap) {
        const int tapOff = writePos - (kernelSize - 1 - tap) * dilation;
        const std::span<const float> w(tapWeights[tap]);
        const bool firstOverwrite = (tap == 0 && !accumulate);
        sgemmRowMajor(useOut, frames, useIn, 1.0f, w, inChannels,
                      stateConst.subspan(tapOff), stateStride,
                      firstOverwrite ? 0.0f : 1.0f, outData, outStride,
                      firstOverwrite ? biasPtr : nullptr);
      }
      writePos += frames;
      return;
    }

    // Initialize output with bias (or zero) if not accumulating.
    if (!accumulate) {
      if (hasBias) {
        if (pairedOut && useOut < outChannels) {
          const int halfAct = useOut / 2;
          const int halfFull = outChannels / 2;
          for (int o = 0; o < halfAct; ++o) {
            std::fill_n(
                outData.subspan(static_cast<size_t>(o) * outStride).begin(),
                frames, bias[o]);
            std::fill_n(
                outData.subspan(static_cast<size_t>(halfAct + o) * outStride)
                    .begin(),
                frames, bias[halfFull + o]);
          }
        } else {
          for (int o = 0; o < useOut; ++o) {
            std::fill_n(
                outData.subspan(static_cast<size_t>(o) * outStride).begin(),
                frames, bias[o]);
          }
        }
      } else {
        for (int o = 0; o < useOut; ++o) {
          std::fill_n(
              outData.subspan(static_cast<size_t>(o) * outStride).begin(),
              frames, 0.0f);
        }
      }
    } else if (hasBias) {
      if (pairedOut && useOut < outChannels) {
        const int halfAct = useOut / 2;
        const int halfFull = outChannels / 2;
        for (int o = 0; o < halfAct; ++o) {
          const std::span<float> r1 =
              outData.subspan(static_cast<size_t>(o) * outStride, frames);
          const std::span<float> r2 = outData.subspan(
              static_cast<size_t>(halfAct + o) * outStride, frames);
          const float b1 = bias[o];
          const float b2 = bias[halfFull + o];
          for (int n = 0; n < frames; ++n) {
            r1[n] += b1;
            r2[n] += b2;
          }
        }
      } else {
        for (int o = 0; o < useOut; ++o) {
          const std::span<float> r =
              outData.subspan(static_cast<size_t>(o) * outStride, frames);
          const float b = bias[o];
          for (int n = 0; n < frames; ++n) r[n] += b;
        }
      }
    }

    if (kernelSize == 1) {
      const int inPerGroup = inChannels / groups;
      const int outPerGroup = outChannels / groups;
      const std::span<const float> w(tapWeights[0]);
      if (groups == 1 && pairedOut && useOut < outChannels) {
        const int halfAct = useOut / 2;
        const int halfFull = outChannels / 2;
        sgemmRowMajor(halfAct, frames, useIn, 1.0f, w, inPerGroup, inData,
                      inStride, 1.0f, outData, outStride);
        sgemmRowMajor(halfAct, frames, useIn, 1.0f,
                      w.subspan(static_cast<size_t>(halfFull) * inPerGroup),
                      inPerGroup, inData, inStride, 1.0f,
                      outData.subspan(static_cast<size_t>(halfAct) * outStride),
                      outStride);
      } else if (groups == 1) {
        sgemmRowMajor(useOut, frames, useIn, 1.0f, w, inPerGroup, inData,
                      inStride, 1.0f, outData, outStride);
      } else {
        for (int g = 0; g < groups; ++g) {
          sgemmRowMajor(
              outPerGroup, frames, inPerGroup, 1.0f,
              w.subspan(static_cast<size_t>(g * outPerGroup) * inPerGroup),
              inPerGroup,
              inData.subspan(static_cast<size_t>(g * inPerGroup) * inStride),
              inStride, 1.0f,
              outData.subspan(static_cast<size_t>(g * outPerGroup) * outStride),
              outStride);
        }
      }
      return;
    }

    // General multi-tap path (grouped or paired-slimmable) with slack history.
    if (writePos + frames > stateStride) {
      const int shiftSrc = writePos - histLen;
      for (int c = 0; c < inChannels; ++c) {
        float* row = state.data() + static_cast<size_t>(c) * stateStride;
        std::memmove(row, row + shiftSrc,
                     static_cast<size_t>(histLen) * sizeof(float));
      }
      writePos = histLen;
    }
    for (int c = 0; c < useIn; ++c) {
      std::memcpy(
          state.data() + static_cast<size_t>(c) * stateStride + writePos,
          inData.data() + static_cast<size_t>(c) * inStride,
          static_cast<size_t>(frames) * sizeof(float));
    }

    const int inPerGroup = inChannels / groups;
    const int outPerGroup = outChannels / groups;
    for (int k = 0; k < kernelSize; ++k) {
      const int offset = writePos - (kernelSize - 1 - k) * dilation;
      const std::span<const float> w(tapWeights[k]);
      const std::span<const float> stateConst(state);
      if (groups == 1 && pairedOut && useOut < outChannels) {
        const int halfAct = useOut / 2;
        const int halfFull = outChannels / 2;
        sgemmRowMajor(halfAct, frames, useIn, 1.0f, w, inPerGroup,
                      stateConst.subspan(offset), stateStride, 1.0f, outData,
                      outStride);
        sgemmRowMajor(halfAct, frames, useIn, 1.0f,
                      w.subspan(static_cast<size_t>(halfFull) * inPerGroup),
                      inPerGroup, stateConst.subspan(offset), stateStride, 1.0f,
                      outData.subspan(static_cast<size_t>(halfAct) * outStride),
                      outStride);
      } else if (groups == 1) {
        sgemmRowMajor(useOut, frames, useIn, 1.0f, w, inPerGroup,
                      stateConst.subspan(offset), stateStride, 1.0f, outData,
                      outStride);
      } else {
        for (int g = 0; g < groups; ++g) {
          sgemmRowMajor(
              outPerGroup, frames, inPerGroup, 1.0f,
              w.subspan(static_cast<size_t>(g * outPerGroup) * inPerGroup),
              inPerGroup,
              stateConst.subspan(
                  static_cast<size_t>(g * inPerGroup) * stateStride + offset),
              stateStride, 1.0f,
              outData.subspan(static_cast<size_t>(g * outPerGroup) * outStride),
              outStride);
        }
      }
    }

    writePos += frames;
  }
};

// MARK: - FiLM Layer

struct FilmLayer {
  bool active = false;
  bool shift = true;
  int inputDim = 0;
  CausalConv1d conv;
  std::vector<float> scratch;

  bool init(const JsonValue* cfg, int condSize, int inDim, int maxBlk,
            const std::vector<float>& flatWeights, size_t& cursor) {
    if (!cfg || !cfg->isObject()) {
      active = false;
      return true;
    }
    const auto* act = cfg->get("active");
    if (!act || !act->asBool(false)) {
      active = false;
      return true;
    }
    active = true;
    shift = cfg->get("shift") ? cfg->get("shift")->asBool(true) : true;
    const int grp = cfg->get("groups") ? cfg->get("groups")->asInt(1) : 1;
    inputDim = inDim;
    const int outCh = (shift ? 2 : 1) * inDim;
    if (!conv.init(condSize, outCh, 1, 1, grp, true, maxBlk, flatWeights,
                   cursor))
      return false;
    scratch.assign(static_cast<size_t>(outCh) * maxBlk, 0.0f);
    return true;
  }

  void applyInPlace(std::span<float> x, int xStride,
                    std::span<const float> cond, int condStride, int frames) {
    if (!active) return;
    conv.process(cond, condStride, scratch, frames, frames, false);
    const std::span<const float> scratchSpan(scratch);
    if (shift) {
      for (int c = 0; c < inputDim; ++c) {
        const std::span<float> xRow =
            x.subspan(static_cast<size_t>(c) * xStride, frames);
        const std::span<const float> sRow =
            scratchSpan.subspan(static_cast<size_t>(c) * frames, frames);
        const std::span<const float> bRow = scratchSpan.subspan(
            static_cast<size_t>(inputDim + c) * frames, frames);
        for (int n = 0; n < frames; ++n) xRow[n] = xRow[n] * sRow[n] + bRow[n];
      }
    } else {
      for (int c = 0; c < inputDim; ++c) {
        const std::span<float> xRow =
            x.subspan(static_cast<size_t>(c) * xStride, frames);
        const std::span<const float> sRow =
            scratchSpan.subspan(static_cast<size_t>(c) * frames, frames);
        for (int n = 0; n < frames; ++n) xRow[n] *= sRow[n];
      }
    }
  }
};

// MARK: - WaveNet Implementation (A1 + Gated + A2 / FiLM / Bottleneck /
// Slimmable)

class WaveNetModel final : public NamModel {
 public:
  struct Layer {
    int channels = 0;
    int bottleneck = 0;
    int conditionSize = 0;
    GatingMode gating = GatingMode::None;
    ActivationSpec primaryAct;
    ActivationSpec secondaryAct;
    bool hasLayer1x1 = true;
    bool hasHead1x1 = false;
    int head1x1OutChannels = 0;

    CausalConv1d conv;
    CausalConv1d inputMixer;
    CausalConv1d layer1x1;
    CausalConv1d head1x1;

    FilmLayer convPreFilm;
    FilmLayer convPostFilm;
    FilmLayer inputMixinPreFilm;
    FilmLayer inputMixinPostFilm;
    FilmLayer actPreFilm;
    FilmLayer actPostFilm;
    FilmLayer layer1x1PostFilm;
    FilmLayer head1x1PostFilm;

    void reset() {
      conv.reset();
      inputMixer.reset();
      layer1x1.reset();
      head1x1.reset();
    }
  };

  struct LayerArray {
    int inputSize = 1;
    int conditionSize = 1;
    int channels = 0;
    int bottleneck = 0;
    int headInChannels = 0;
    int headOutChannels = 1;
    bool isSlimmable = false;
    std::vector<int> allowedChannels;
    int activeChannels = 0;

    CausalConv1d rechannel;
    std::vector<Layer> layers;
    CausalConv1d headRechannel;

    void reset() {
      rechannel.reset();
      for (auto& l : layers) l.reset();
      headRechannel.reset();
    }
  };

  struct HeadBlock {
    ActivationSpec act;
    CausalConv1d conv;
    void reset() { conv.reset(); }
  };

  bool init(const JsonValue& cfg, const std::vector<float>& weights, int maxBlk,
            NamMetadata meta, std::string* err, int condDepth = 0) {
    metadata_ = std::move(meta);
    maxBlock_ = maxBlk;
    size_t cursor = 0;

    // Optional condition_dsp (nested WaveNet, max depth 1)
    if (const auto* cdsp = cfg.get("condition_dsp"); cdsp && cdsp->isObject()) {
      if (condDepth >= 1) {
        if (err) *err = "Nested condition_dsp depth exceeded";
        return false;
      }
      const auto* cdCfg = cdsp->get("config");
      const auto* cdW = cdsp->get("weights");
      if (!cdCfg || !cdW || !cdW->isArray()) {
        if (err) *err = "Invalid condition_dsp in WaveNet";
        return false;
      }
      std::vector<float> subW;
      subW.reserve(cdW->arrVal.size());
      for (const auto& w : cdW->arrVal)
        subW.push_back(static_cast<float>(w.asDouble()));
      conditionDsp_ = std::make_unique<WaveNetModel>();
      NamMetadata subMeta;
      subMeta.architecture = "WaveNet";
      if (!conditionDsp_->init(*cdCfg, subW, maxBlk, subMeta, err,
                               condDepth + 1))
        return false;
    }

    const auto* layersVal = cfg.get("layers");
    if (!layersVal || !layersVal->isArray() || layersVal->arrVal.empty()) {
      if (err) *err = "WaveNet missing layers array";
      return false;
    }

    int maxChannels = 1;
    int maxMidChannels = 1;
    int maxHeadChannels = 1;
    int maxCondChannels = 1;

    for (size_t arrIdx = 0; arrIdx < layersVal->arrVal.size(); ++arrIdx) {
      const JsonValue& lc = layersVal->arrVal[arrIdx];
      if (!lc.isObject()) {
        if (err) *err = "WaveNet layer array entry is not an object";
        return false;
      }
      LayerArray arr;
      arr.inputSize = lc.get("input_size") ? lc.get("input_size")->asInt(1) : 1;
      arr.conditionSize =
          lc.get("condition_size") ? lc.get("condition_size")->asInt(1) : 1;
      arr.channels = lc.get("channels") ? lc.get("channels")->asInt(0) : 0;
      arr.bottleneck = lc.get("bottleneck")
                           ? lc.get("bottleneck")->asInt(arr.channels)
                           : arr.channels;
      arr.activeChannels = arr.channels;

      // Head rechannel config: modern `head: {out_channels, kernel_size, bias,
      // dilation}` or legacy `head_size`/`head_bias`.
      int headKernelSize = 1;
      int headDilation = 1;
      bool headBias = false;
      if (const auto* hObj = lc.get("head"); hObj && hObj->isObject()) {
        arr.headOutChannels =
            hObj->get("out_channels") ? hObj->get("out_channels")->asInt(1) : 1;
        headKernelSize =
            hObj->get("kernel_size") ? hObj->get("kernel_size")->asInt(1) : 1;
        headDilation =
            hObj->get("dilation") ? hObj->get("dilation")->asInt(1) : 1;
        headBias = hObj->get("bias") ? hObj->get("bias")->asBool(false) : false;
      } else {
        arr.headOutChannels =
            lc.get("head_size") ? lc.get("head_size")->asInt(1) : 1;
        headBias =
            lc.get("head_bias") ? lc.get("head_bias")->asBool(false) : false;
      }

      // Slimmable config
      if (const auto* slim = lc.get("slimmable"); slim && slim->isObject()) {
        arr.isSlimmable = true;
        metadata_.isSlimmable = true;
        if (const auto* kw = slim->get("kwargs"); kw && kw->isObject()) {
          if (const auto* ac = kw->get("allowed_channels");
              ac && ac->isArray()) {
            for (const auto& c : ac->arrVal) {
              const int chVal = c.asInt();
              if (chVal >= 1 && chVal <= arr.channels) {
                arr.allowedChannels.push_back(chVal);
              }
            }
            std::sort(arr.allowedChannels.begin(), arr.allowedChannels.end());
            arr.allowedChannels.erase(std::unique(arr.allowedChannels.begin(),
                                                  arr.allowedChannels.end()),
                                      arr.allowedChannels.end());
            metadata_.allowedChannels = arr.allowedChannels;
          }
        }
      }

      const int groupsInput =
          lc.get("groups_input") ? lc.get("groups_input")->asInt(1) : 1;
      const int groupsMixin = lc.get("groups_input_mixin")
                                  ? lc.get("groups_input_mixin")->asInt(1)
                                  : 1;

      bool layer1x1Active = true;
      int layer1x1Groups = 1;
      if (const auto* l1 = lc.get("layer1x1"); l1 && l1->isObject()) {
        layer1x1Active =
            l1->get("active") ? l1->get("active")->asBool(true) : true;
        layer1x1Groups = l1->get("groups") ? l1->get("groups")->asInt(1) : 1;
      }

      bool head1x1Active = false;
      int head1x1Out = 1;
      int head1x1Groups = 1;
      if (const auto* h1 = lc.get("head1x1"); h1 && h1->isObject()) {
        head1x1Active =
            h1->get("active") ? h1->get("active")->asBool(false) : false;
        head1x1Out =
            h1->get("out_channels") ? h1->get("out_channels")->asInt(1) : 1;
        head1x1Groups = h1->get("groups") ? h1->get("groups")->asInt(1) : 1;
      }

      const auto* dilVal = lc.get("dilations");
      if (!dilVal || !dilVal->isArray() || dilVal->arrVal.empty()) {
        if (err) *err = "WaveNet layer array missing dilations";
        return false;
      }
      const size_t numLayers = dilVal->arrVal.size();

      // Kernel sizes: int or list under "kernel_sizes" / "kernel_size".
      std::vector<int> kernelSizes(numLayers, 3);
      if (const auto* ksVal = lc.get("kernel_sizes") ? lc.get("kernel_sizes")
                                                     : lc.get("kernel_size")) {
        if (ksVal->isArray()) {
          for (size_t i = 0; i < numLayers && i < ksVal->arrVal.size(); ++i) {
            kernelSizes[i] = ksVal->arrVal[i].asInt(3);
          }
        } else if (ksVal->isNumber()) {
          std::fill(kernelSizes.begin(), kernelSizes.end(), ksVal->asInt(3));
        }
      }

      // Activations & gating modes
      const bool legacyGated =
          lc.get("gated") ? lc.get("gated")->asBool(false) : false;
      const auto* actVal = lc.get("activation");
      const auto* gmodeVal = lc.get("gating_mode");
      const auto* secActVal = lc.get("secondary_activation");

      // RechannelIn (1x1, no bias)
      if (!arr.rechannel.init(arr.inputSize, arr.channels, 1, 1, 1, false,
                              maxBlk, weights, cursor)) {
        if (err) *err = "Weight underrun in WaveNet rechannel";
        return false;
      }

      arr.layers.resize(numLayers);
      for (size_t i = 0; i < numLayers; ++i) {
        Layer& layer = arr.layers[i];
        layer.channels = arr.channels;
        layer.bottleneck = arr.bottleneck;
        layer.conditionSize = arr.conditionSize;
        layer.hasLayer1x1 = layer1x1Active;
        layer.hasHead1x1 = head1x1Active;
        layer.head1x1OutChannels = head1x1Out;

        const JsonValue* pActNode =
            (actVal && actVal->isArray() && i < actVal->arrVal.size())
                ? &actVal->arrVal[i]
                : actVal;
        layer.primaryAct = parseSingleActivation(pActNode);

        if (gmodeVal && gmodeVal->isArray() && i < gmodeVal->arrVal.size()) {
          const std::string gm = gmodeVal->arrVal[i].asString("none");
          if (gm == "gated")
            layer.gating = GatingMode::Gated;
          else if (gm == "blended")
            layer.gating = GatingMode::Blended;
          else
            layer.gating = GatingMode::None;
        } else if (gmodeVal && gmodeVal->isString()) {
          const std::string gm = gmodeVal->asString("none");
          if (gm == "gated")
            layer.gating = GatingMode::Gated;
          else if (gm == "blended")
            layer.gating = GatingMode::Blended;
          else
            layer.gating = GatingMode::None;
        } else {
          layer.gating = legacyGated ? GatingMode::Gated : GatingMode::None;
        }

        if (layer.gating != GatingMode::None) {
          const JsonValue* sActNode = (secActVal && secActVal->isArray() &&
                                       i < secActVal->arrVal.size())
                                          ? &secActVal->arrVal[i]
                                          : secActVal;
          if (sActNode && !sActNode->isNull()) {
            layer.secondaryAct = parseSingleActivation(sActNode);
          } else {
            layer.secondaryAct.type = ActType::Sigmoid;
          }
        }

        const int midCh = (layer.gating != GatingMode::None)
                              ? (2 * arr.bottleneck)
                              : arr.bottleneck;
        const int dil = dilVal->arrVal[i].asInt(1);
        const int kSize = kernelSizes[i];

        if (!layer.conv.init(arr.channels, midCh, kSize, dil, groupsInput, true,
                             maxBlk, weights, cursor)) {
          if (err) *err = "Weight underrun in WaveNet layer conv";
          return false;
        }
        if (!layer.inputMixer.init(arr.conditionSize, midCh, 1, 1, groupsMixin,
                                   false, maxBlk, weights, cursor)) {
          if (err) *err = "Weight underrun in WaveNet input_mixer";
          return false;
        }
        if (layer.hasLayer1x1) {
          if (!layer.layer1x1.init(arr.bottleneck, arr.channels, 1, 1,
                                   layer1x1Groups, true, maxBlk, weights,
                                   cursor)) {
            if (err) *err = "Weight underrun in WaveNet layer1x1";
            return false;
          }
        }
        if (layer.hasHead1x1) {
          if (!layer.head1x1.init(arr.bottleneck, head1x1Out, 1, 1,
                                  head1x1Groups, true, maxBlk, weights,
                                  cursor)) {
            if (err) *err = "Weight underrun in WaveNet head1x1";
            return false;
          }
        }

        // Optional FiLM layers in exact NAM export order.
        if (!layer.convPreFilm.init(lc.get("conv_pre_film"), arr.conditionSize,
                                    arr.channels, maxBlk, weights, cursor) ||
            !layer.convPostFilm.init(lc.get("conv_post_film"),
                                     arr.conditionSize, midCh, maxBlk, weights,
                                     cursor) ||
            !layer.inputMixinPreFilm.init(lc.get("input_mixin_pre_film"),
                                          arr.conditionSize, arr.conditionSize,
                                          maxBlk, weights, cursor) ||
            !layer.inputMixinPostFilm.init(lc.get("input_mixin_post_film"),
                                           arr.conditionSize, midCh, maxBlk,
                                           weights, cursor) ||
            !layer.actPreFilm.init(lc.get("activation_pre_film"),
                                   arr.conditionSize, midCh, maxBlk, weights,
                                   cursor) ||
            !layer.actPostFilm.init(lc.get("activation_post_film"),
                                    arr.conditionSize, arr.bottleneck, maxBlk,
                                    weights, cursor) ||
            !layer.layer1x1PostFilm.init(lc.get("layer1x1_post_film"),
                                         arr.conditionSize, arr.channels,
                                         maxBlk, weights, cursor) ||
            !layer.head1x1PostFilm.init(
                lc.get("head1x1_post_film"), arr.conditionSize,
                head1x1Active ? head1x1Out : arr.bottleneck, maxBlk, weights,
                cursor)) {
          if (err) *err = "Weight underrun in WaveNet FiLM";
          return false;
        }

        maxMidChannels = std::max(maxMidChannels, midCh);
      }

      arr.headInChannels = head1x1Active ? head1x1Out : arr.bottleneck;
      if (!arr.headRechannel.init(arr.headInChannels, arr.headOutChannels,
                                  headKernelSize, headDilation, 1, headBias,
                                  maxBlk, weights, cursor)) {
        if (err) *err = "Weight underrun in WaveNet head_rechannel";
        return false;
      }

      maxChannels =
          std::max({maxChannels, arr.inputSize, arr.channels, arr.bottleneck});
      maxHeadChannels =
          std::max({maxHeadChannels, arr.headInChannels, arr.headOutChannels});
      maxCondChannels = std::max(maxCondChannels, arr.conditionSize);
      layerArrays_.push_back(std::move(arr));
    }

    // Optional WaveNet output Head MLP (`head: {channels, activation,
    // out_channels, kernel_sizes}`).
    if (const auto* headVal = cfg.get("head"); headVal && headVal->isObject()) {
      int cin = layerArrays_.back().headOutChannels;
      const int ch =
          headVal->get("channels") ? headVal->get("channels")->asInt(1) : 1;
      const int outCh = headVal->get("out_channels")
                            ? headVal->get("out_channels")->asInt(1)
                            : 1;
      const ActivationSpec act =
          parseSingleActivation(headVal->get("activation"));
      std::vector<int> kSizes;
      if (const auto* ks = headVal->get("kernel_sizes"); ks && ks->isArray()) {
        for (const auto& k : ks->arrVal) kSizes.push_back(k.asInt(1));
      } else {
        kSizes.push_back(1);
      }
      for (size_t i = 0; i < kSizes.size(); ++i) {
        HeadBlock blk;
        blk.act = act;
        const int cout = (i + 1 == kSizes.size()) ? outCh : ch;
        if (!blk.conv.init(cin, cout, kSizes[i], 1, 1, true, maxBlk, weights,
                           cursor)) {
          if (err) *err = "Weight underrun in WaveNet head MLP";
          return false;
        }
        maxHeadChannels = std::max({maxHeadChannels, cin, cout});
        cin = cout;
        headBlocks_.push_back(std::move(blk));
      }
    }

    headScale_ = static_cast<float>(
        cfg.get("head_scale") ? cfg.get("head_scale")->asDouble(1.0) : 1.0);
    if (cursor < weights.size()) {
      const float tailScale = weights[cursor++];
      if (std::fabs(tailScale - headScale_) > 1e-5f) {
        headScale_ = tailScale;
      }
    }

    // Ensure condBuf_ can accommodate condition_dsp output channels.
    if (conditionDsp_) {
      const int cdOutCh = conditionDsp_->outputChannels();
      if (cdOutCh <= 0 || cdOutCh > 256) {
        if (err) *err = "Invalid condition_dsp output channel count";
        return false;
      }
      maxCondChannels = std::max(maxCondChannels, cdOutCh);
    }

    // Ensure zBuf_ can safely alias actOut even when !hasLayer1x1 && bottleneck < channels.
    maxMidChannels = std::max(maxMidChannels, maxChannels);

    // Preallocate zero-alloc real-time scratch buffers.
    condBuf_.assign(static_cast<size_t>(maxCondChannels) * maxBlk, 0.0f);
    xBufA_.assign(static_cast<size_t>(maxChannels) * maxBlk, 0.0f);
    xBufB_.assign(static_cast<size_t>(maxChannels) * maxBlk, 0.0f);
    zBuf_.assign(static_cast<size_t>(maxMidChannels) * maxBlk, 0.0f);
    mixBuf_.assign(static_cast<size_t>(maxMidChannels) * maxBlk, 0.0f);
    actBuf_.assign(static_cast<size_t>(maxChannels) * maxBlk, 0.0f);
    layerOutBuf_.assign(static_cast<size_t>(maxChannels) * maxBlk, 0.0f);
    headAccBuf_.assign(static_cast<size_t>(maxHeadChannels) * maxBlk, 0.0f);
    headNextBuf_.assign(static_cast<size_t>(maxHeadChannels) * maxBlk, 0.0f);
    headTermBuf_.assign(static_cast<size_t>(maxHeadChannels) * maxBlk, 0.0f);
    convInBuf_.assign(static_cast<size_t>(maxChannels) * maxBlk, 0.0f);
    condModBuf_.assign(static_cast<size_t>(maxCondChannels) * maxBlk, 0.0f);

    return true;
  }

  void setSlimRatio(float ratio) override {
    const float clamped = std::clamp(ratio, 0.0f, 1.0f);
    for (auto& arr : layerArrays_) {
      if (!arr.isSlimmable) continue;
      if (!arr.allowedChannels.empty()) {
        int idx = static_cast<int>(std::lround(
            clamped * static_cast<float>(arr.allowedChannels.size() - 1)));
        idx = std::clamp(idx, 0,
                         static_cast<int>(arr.allowedChannels.size() - 1));
        arr.activeChannels = std::min(arr.channels, arr.allowedChannels[idx]);
      } else {
        arr.activeChannels = std::clamp(
            static_cast<int>(
                std::lround(clamped * static_cast<float>(arr.channels))),
            1, arr.channels);
      }
    }
  }

  void reset() override {
    if (conditionDsp_) conditionDsp_->reset();
    for (auto& arr : layerArrays_) arr.reset();
    for (auto& hb : headBlocks_) hb.reset();
  }

  void process(const float* input, float* output, int numFrames) override {
    if (numFrames <= 0 || !input || !output) return;
    const std::span<const float> inSpan(input, static_cast<size_t>(numFrames));
    const std::span<float> outSpan(output, static_cast<size_t>(numFrames));
    int done = 0;
    while (done < numFrames) {
      const int n = std::min(numFrames - done, maxBlock_);
      processChunk(inSpan.subspan(done, n), outSpan.subspan(done, n), n);
      done += n;
    }
  }

 private:
  void processChunk(std::span<const float> input, std::span<float> output,
                    int n) {
    // Condition path (1 channel unless conditionDsp_ is active).
    if (conditionDsp_) {
      conditionDsp_->processMultiOut(input, condBuf_, n);
    } else {
      std::copy_n(input.begin(), n, condBuf_.begin());
    }

    // Current residual tensor x starts as 1-channel input in xBufA_.
    std::copy_n(input.begin(), n, xBufA_.begin());
    std::span<float> curX(xBufA_);
    std::span<float> nextX(xBufB_);
    bool hasHeadInput = false;

    int prevActCh = 1;
    for (size_t arrIdx = 0; arrIdx < layerArrays_.size(); ++arrIdx) {
      auto& arr = layerArrays_[arrIdx];
      const bool slim = arr.isSlimmable && arr.activeChannels < arr.channels;
      const int actCh = slim ? arr.activeChannels : arr.channels;
      const int actBn = slim ? arr.activeChannels : arr.bottleneck;

      // Rechannel input -> actCh (respect previous array's active slim channel
      // count)
      const int rechannelIn =
          (arrIdx == 0) ? arr.inputSize : std::min(prevActCh, arr.inputSize);
      arr.rechannel.process(curX, n, nextX, n, n, false, rechannelIn, actCh);
      std::swap(curX, nextX);
      prevActCh = actCh;

      if (!hasHeadInput) {
        std::fill_n(headAccBuf_.begin(),
                    static_cast<size_t>(arr.headInChannels) * n, 0.0f);
        hasHeadInput = true;
      }

      for (auto& layer : arr.layers) {
        const bool paired = (layer.gating != GatingMode::None);
        const int actMid = paired ? (2 * actBn) : actBn;

        // Step 1: conv (with optional pre/post FiLM)
        std::span<const float> convSrc = curX;
        if (layer.convPreFilm.active) {
          std::copy_n(curX.begin(), static_cast<size_t>(actCh) * n,
                      convInBuf_.begin());
          layer.convPreFilm.applyInPlace(convInBuf_, n, condBuf_, n, n);
          convSrc = convInBuf_;
        }
        layer.conv.process(convSrc, n, zBuf_, n, n, false, actCh, actMid,
                           paired);
        if (layer.convPostFilm.active) {
          layer.convPostFilm.applyInPlace(zBuf_, n, condBuf_, n, n);
        }

        // Step 2: input_mixer (with optional pre/post FiLM)
        std::span<const float> mixinSrc = condBuf_;
        if (layer.inputMixinPreFilm.active) {
          std::copy_n(condBuf_.begin(),
                      static_cast<size_t>(layer.conditionSize) * n,
                      condModBuf_.begin());
          layer.inputMixinPreFilm.applyInPlace(condModBuf_, n, condBuf_, n, n);
          mixinSrc = condModBuf_;
        }
        if (layer.inputMixinPostFilm.active) {
          layer.inputMixer.process(mixinSrc, n, mixBuf_, n, n, false, -1,
                                   actMid, paired);
          layer.inputMixinPostFilm.applyInPlace(mixBuf_, n, condBuf_, n, n);
          const int total = actMid * n;
          for (int i = 0; i < total; ++i) zBuf_[i] += mixBuf_[i];
        } else {
          // Fast path: accumulate directly into zBuf_.
          layer.inputMixer.process(mixinSrc, n, zBuf_, n, n, true, -1, actMid,
                                   paired);
        }

        if (layer.actPreFilm.active) {
          layer.actPreFilm.applyInPlace(zBuf_, n, condBuf_, n, n);
        }

        // Step 3: activation (regular, gated, or blended)
        std::span<float> actOut(actBuf_);
        if (layer.gating == GatingMode::None) {
          applyActivation(layer.primaryAct, zBuf_, actBn, n, n);
          actOut = zBuf_;
        } else if (layer.gating == GatingMode::Gated) {
          const size_t blockElems = static_cast<size_t>(actBn) * n;
          const std::span<float> x1 = std::span<float>(zBuf_).first(blockElems);
          const std::span<float> x2 =
              std::span<float>(zBuf_).subspan(blockElems, blockElems);
          applyActivation(layer.primaryAct, x1, actBn, n, n);
          applyActivation(layer.secondaryAct, x2, actBn, n, n);
          const int total = actBn * n;
          for (int i = 0; i < total; ++i) actBuf_[i] = x1[i] * x2[i];
        } else {  // Blended
          const size_t blockElems = static_cast<size_t>(actBn) * n;
          const std::span<float> x1 = std::span<float>(zBuf_).first(blockElems);
          const std::span<float> x2 =
              std::span<float>(zBuf_).subspan(blockElems, blockElems);
          std::copy_n(x1.begin(), blockElems, actBuf_.begin());
          applyActivation(layer.primaryAct, actBuf_, actBn, n, n);
          applyActivation(layer.secondaryAct, x2, actBn, n, n);
          const int total = actBn * n;
          for (int i = 0; i < total; ++i) {
            const float b = x2[i];
            actBuf_[i] = b * actBuf_[i] + (1.0f - b) * x1[i];
          }
        }

        if (layer.actPostFilm.active) {
          layer.actPostFilm.applyInPlace(actOut, n, condBuf_, n, n);
        }

        // Step 4: residual layer1x1 + skip addition
        if (layer.hasLayer1x1) {
          layer.layer1x1.process(actOut, n, layerOutBuf_, n, n, false, actBn,
                                 actCh);
          if (layer.layer1x1PostFilm.active) {
            layer.layer1x1PostFilm.applyInPlace(layerOutBuf_, n, condBuf_, n,
                                                n);
          }
          const int total = actCh * n;
          float* __restrict dst = curX.data();
          const float* __restrict add = layerOutBuf_.data();
          for (int i = 0; i < total; ++i) dst[i] += add[i];
        } else {
          const int total = std::min(actCh, actBn) * n;
          float* __restrict dst = curX.data();
          const float* __restrict add = actOut.data();
          for (int i = 0; i < total; ++i) dst[i] += add[i];
        }

        // Step 5: head skip accumulation
        if (layer.hasHead1x1) {
          layer.head1x1.process(actOut, n, headTermBuf_, n, n, false, actBn,
                                layer.head1x1OutChannels);
          if (layer.head1x1PostFilm.active) {
            layer.head1x1PostFilm.applyInPlace(headTermBuf_, n, condBuf_, n, n);
          }
          const int total = layer.head1x1OutChannels * n;
          float* __restrict dst = headAccBuf_.data();
          const float* __restrict add = headTermBuf_.data();
          for (int i = 0; i < total; ++i) dst[i] += add[i];
        } else {
          const int total = actBn * n;
          float* __restrict dst = headAccBuf_.data();
          const float* __restrict add = actOut.data();
          for (int i = 0; i < total; ++i) dst[i] += add[i];
        }
      }

      // LayerArray head_rechannel -> becomes incoming headAccBuf_ for next
      // array.
      const int headActiveIn = slim ? actBn : arr.headInChannels;
      const int headActiveOut = (slim && arrIdx + 1 < layerArrays_.size())
                                    ? actCh
                                    : arr.headOutChannels;
      arr.headRechannel.process(headAccBuf_, n, headNextBuf_, n, n, false,
                                headActiveIn, headActiveOut);
      std::swap(headAccBuf_, headNextBuf_);
    }

    // Apply head_scale
    const int finalHeadCh = layerArrays_.back().headOutChannels;
    const int totalHead = finalHeadCh * n;
    for (int i = 0; i < totalHead; ++i) headAccBuf_[i] *= headScale_;

    // Optional Head MLP
    for (auto& blk : headBlocks_) {
      applyActivation(blk.act, headAccBuf_, blk.conv.inChannels, n, n);
      blk.conv.process(headAccBuf_, n, headNextBuf_, n, n, false);
      std::swap(headAccBuf_, headNextBuf_);
    }

    std::copy_n(headAccBuf_.begin(), n, output.begin());
  }

  int outputChannels() const {
    if (!headBlocks_.empty()) return headBlocks_.back().conv.outChannels;
    return layerArrays_.empty() ? 1 : layerArrays_.back().headOutChannels;
  }

  /// Internal helper for multi-channel condition_dsp output.
  void processMultiOut(std::span<const float> input,
                       std::span<float> outAllChannels, int n) {
    processChunk(input, outAllChannels, n);
    const int outCh = outputChannels();
    const size_t needed = static_cast<size_t>(outCh) * static_cast<size_t>(n);
    if (outCh > 1 && needed <= outAllChannels.size() &&
        needed <= headAccBuf_.size()) {
      std::copy_n(headAccBuf_.begin(), needed, outAllChannels.begin());
    }
  }

  int maxBlock_ = 512;
  float headScale_ = 1.0f;
  std::unique_ptr<WaveNetModel> conditionDsp_;
  std::vector<LayerArray> layerArrays_;
  std::vector<HeadBlock> headBlocks_;

  std::vector<float> condBuf_;
  std::vector<float> xBufA_;
  std::vector<float> xBufB_;
  std::vector<float> zBuf_;
  std::vector<float> mixBuf_;
  std::vector<float> actBuf_;
  std::vector<float> layerOutBuf_;
  std::vector<float> headAccBuf_;
  std::vector<float> headNextBuf_;
  std::vector<float> headTermBuf_;
  std::vector<float> convInBuf_;
  std::vector<float> condModBuf_;
};

// MARK: - LSTM Implementation

class LstmModel final : public NamModel {
 public:
  struct Cell {
    int inputDim = 1;
    int hiddenDim = 0;
    std::vector<float> w;      // [4*H, inputDim + H] row-major
    std::vector<float> bias;   // [4*H]
    std::vector<float> initH;  // [H]
    std::vector<float> initC;  // [H]
    std::vector<float> h;      // [H]
    std::vector<float> c;      // [H]
    std::vector<float> xh;     // [inputDim + H]
    std::vector<float> gates;  // [4*H]
  };

  bool init(const JsonValue& cfg, const std::vector<float>& weights,
            NamMetadata meta, std::string* err) {
    metadata_ = std::move(meta);
    const int numLayers =
        cfg.get("num_layers") ? cfg.get("num_layers")->asInt(1) : 1;
    const int hiddenSize =
        cfg.get("hidden_size") ? cfg.get("hidden_size")->asInt(0) : 0;
    const int inputSize =
        cfg.get("input_size") ? cfg.get("input_size")->asInt(1) : 1;
    if (numLayers <= 0 || numLayers > 16 || hiddenSize <= 0 ||
        hiddenSize > 512 || inputSize <= 0 || inputSize > 64) {
      if (err) *err = "Invalid LSTM config or dimensions out of bounds";
      return false;
    }

    size_t requiredWeights = static_cast<size_t>(hiddenSize) + 1;
    for (int l = 0; l < numLayers; ++l) {
      const size_t inD = static_cast<size_t>((l == 0) ? inputSize : hiddenSize);
      const size_t hD = static_cast<size_t>(hiddenSize);
      requiredWeights += (4 * hD) * (inD + hD) + 4 * hD + 2 * hD;
    }
    if (requiredWeights > weights.size()) {
      if (err) *err = "Weight underrun in LSTM model";
      return false;
    }

    size_t cursor = 0;
    cells_.resize(numLayers);
    for (int l = 0; l < numLayers; ++l) {
      Cell& cell = cells_[l];
      cell.inputDim = (l == 0) ? inputSize : hiddenSize;
      cell.hiddenDim = hiddenSize;
      const size_t wCount =
          static_cast<size_t>(4 * hiddenSize) * (cell.inputDim + hiddenSize);
      const size_t bCount = static_cast<size_t>(4 * hiddenSize);
      if (cursor + wCount + bCount + 2 * hiddenSize > weights.size()) {
        if (err) *err = "Weight underrun in LSTM cell";
        return false;
      }
      cell.w.assign(weights.begin() + cursor,
                    weights.begin() + cursor + wCount);
      cursor += wCount;
      cell.bias.assign(weights.begin() + cursor,
                       weights.begin() + cursor + bCount);
      cursor += bCount;
      cell.initH.assign(weights.begin() + cursor,
                        weights.begin() + cursor + hiddenSize);
      cursor += hiddenSize;
      cell.initC.assign(weights.begin() + cursor,
                        weights.begin() + cursor + hiddenSize);
      cursor += hiddenSize;
      cell.h = cell.initH;
      cell.c = cell.initC;
      cell.xh.assign(cell.inputDim + hiddenSize, 0.0f);
      cell.gates.assign(4 * hiddenSize, 0.0f);
    }

    if (cursor + hiddenSize + 1 > weights.size()) {
      if (err) *err = "Weight underrun in LSTM head";
      return false;
    }
    headWeight_.assign(weights.begin() + cursor,
                       weights.begin() + cursor + hiddenSize);
    cursor += hiddenSize;
    headBias_ = weights[cursor++];
    return true;
  }

  void reset() override {
    for (auto& cell : cells_) {
      cell.h = cell.initH;
      cell.c = cell.initC;
    }
  }

  void process(const float* input, float* output, int numFrames) override {
    if (numFrames <= 0 || !input || !output) return;
    const std::span<const float> inSpan(input, static_cast<size_t>(numFrames));
    const std::span<float> outSpan(output, static_cast<size_t>(numFrames));
    for (int n = 0; n < numFrames; ++n) {
      float sampleIn = inSpan[n];
      for (size_t l = 0; l < cells_.size(); ++l) {
        Cell& cell = cells_[l];
        const int H = cell.hiddenDim;
        const int D = cell.inputDim;
        const int cols = D + H;
        if (l == 0) {
          cell.xh[0] = sampleIn;
          for (int d = 1; d < D; ++d) cell.xh[d] = 0.0f;
        } else {
          std::copy_n(cells_[l - 1].h.begin(), D, cell.xh.begin());
        }
        std::copy_n(cell.h.begin(), H, cell.xh.begin() + D);

        // gates = W * xh + bias
        const std::span<const float> wSpan(cell.w);
        for (int row = 0; row < 4 * H; ++row) {
          const std::span<const float> wRow =
              wSpan.subspan(static_cast<size_t>(row) * cols, cols);
          float sum = cell.bias[row];
          for (int col = 0; col < cols; ++col) sum += wRow[col] * cell.xh[col];
          cell.gates[row] = sum;
        }
        // PyTorch order: i, f, g, o
        for (int j = 0; j < H; ++j) {
          const float ig = sigmoidf(cell.gates[j]);
          const float fg = sigmoidf(cell.gates[H + j]);
          const float gg = preciseFastTanh(cell.gates[2 * H + j]);
          const float og = sigmoidf(cell.gates[3 * H + j]);
          const float nc = fg * cell.c[j] + ig * gg;
          cell.c[j] = nc;
          cell.h[j] = og * preciseFastTanh(nc);
        }
      }
      const auto& lastH = cells_.back().h;
      float y = headBias_;
      for (size_t j = 0; j < lastH.size(); ++j) y += headWeight_[j] * lastH[j];
      outSpan[n] = y;
    }
  }

 private:
  std::vector<Cell> cells_;
  std::vector<float> headWeight_;
  float headBias_ = 0.0f;
};

// MARK: - Linear Model

class LinearModel final : public NamModel {
 public:
  bool init(const JsonValue& cfg, const std::vector<float>& weights, int maxBlk,
            NamMetadata meta, std::string* err) {
    metadata_ = std::move(meta);
    const int rf =
        cfg.get("receptive_field") ? cfg.get("receptive_field")->asInt(1) : 1;
    const bool bias = cfg.get("bias") ? cfg.get("bias")->asBool(false) : false;
    size_t cursor = 0;
    if (!conv_.init(1, 1, rf, 1, 1, bias, maxBlk, weights, cursor)) {
      if (err) *err = "Weight underrun in Linear model";
      return false;
    }
    maxBlock_ = maxBlk;
    return true;
  }

  void reset() override { conv_.reset(); }

  void process(const float* input, float* output, int numFrames) override {
    if (numFrames <= 0 || !input || !output) return;
    const std::span<const float> inSpan(input, static_cast<size_t>(numFrames));
    const std::span<float> outSpan(output, static_cast<size_t>(numFrames));
    int done = 0;
    while (done < numFrames) {
      const int n = std::min(numFrames - done, maxBlock_);
      conv_.process(inSpan.subspan(done, n), n, outSpan.subspan(done, n), n, n,
                    false);
      done += n;
    }
  }

 private:
  CausalConv1d conv_;
  int maxBlock_ = 512;
};

// MARK: - ConvNet Model

class ConvNetModel final : public NamModel {
 public:
  struct Block {
    CausalConv1d conv;
    bool hasBn = false;
    std::vector<float> bnScale;
    std::vector<float> bnBias;
    ActivationSpec act;
    void reset() { conv.reset(); }
  };

  bool init(const JsonValue& cfg, const std::vector<float>& weights, int maxBlk,
            NamMetadata meta, std::string* err) {
    metadata_ = std::move(meta);
    maxBlock_ = maxBlk;
    const int ch = cfg.get("channels") ? cfg.get("channels")->asInt(0) : 0;
    const auto* dilVal = cfg.get("dilations");
    const bool batchnorm =
        cfg.get("batchnorm") ? cfg.get("batchnorm")->asBool(false) : false;
    const ActivationSpec act = parseSingleActivation(cfg.get("activation"));
    if (ch <= 0 || !dilVal || !dilVal->isArray() || dilVal->arrVal.empty()) {
      if (err) *err = "Invalid ConvNet config";
      return false;
    }

    size_t cursor = 0;
    int prevCh = 1;
    blocks_.resize(dilVal->arrVal.size());
    for (size_t i = 0; i < dilVal->arrVal.size(); ++i) {
      Block& blk = blocks_[i];
      const int dil = dilVal->arrVal[i].asInt(1);
      // NAM ConvNet uses kernel_size = 2 when dilations are powers of 2, or
      // explicit kernel_size.
      const int kSize =
          cfg.get("kernel_size") ? cfg.get("kernel_size")->asInt(2) : 2;
      if (!blk.conv.init(prevCh, ch, kSize, dil, 1, !batchnorm, maxBlk, weights,
                         cursor)) {
        if (err) *err = "Weight underrun in ConvNet block";
        return false;
      }
      blk.hasBn = batchnorm;
      if (batchnorm) {
        // running_mean, running_var, weight, bias, eps
        if (cursor + static_cast<size_t>(4 * ch + 1) > weights.size()) {
          if (err) *err = "Weight underrun in ConvNet batchnorm";
          return false;
        }
        const std::span<const float> weightsSpan(weights);
        const std::span<const float> mean = weightsSpan.subspan(cursor, ch);
        cursor += ch;
        const std::span<const float> var = weightsSpan.subspan(cursor, ch);
        cursor += ch;
        const std::span<const float> gamma = weightsSpan.subspan(cursor, ch);
        cursor += ch;
        const std::span<const float> beta = weightsSpan.subspan(cursor, ch);
        cursor += ch;
        const float eps = weights[cursor++];
        blk.bnScale.resize(ch);
        blk.bnBias.resize(ch);
        for (int c = 0; c < ch; ++c) {
          const float s = gamma[c] / std::sqrt(var[c] + eps);
          blk.bnScale[c] = s;
          blk.bnBias[c] = beta[c] - mean[c] * s;
        }
      }
      blk.act = act;
      prevCh = ch;
    }

    if (!head_.init(ch, 1, 1, 1, 1, true, maxBlk, weights, cursor)) {
      if (err) *err = "Weight underrun in ConvNet head";
      return false;
    }
    bufA_.assign(static_cast<size_t>(ch) * maxBlk, 0.0f);
    bufB_.assign(static_cast<size_t>(ch) * maxBlk, 0.0f);
    return true;
  }

  void reset() override {
    for (auto& b : blocks_) b.reset();
    head_.reset();
  }

  void process(const float* input, float* output, int numFrames) override {
    if (numFrames <= 0 || !input || !output) return;
    const std::span<const float> inSpan(input, static_cast<size_t>(numFrames));
    const std::span<float> outSpan(output, static_cast<size_t>(numFrames));
    int done = 0;
    while (done < numFrames) {
      const int n = std::min(numFrames - done, maxBlock_);
      std::span<const float> cur = inSpan.subspan(done, n);
      bool useA = true;
      for (size_t i = 0; i < blocks_.size(); ++i) {
        auto& b = blocks_[i];
        const std::span<float> dst =
            useA ? std::span<float>(bufA_) : std::span<float>(bufB_);
        b.conv.process(cur, n, dst, n, n, false);
        if (b.hasBn) {
          for (int c = 0; c < b.conv.outChannels; ++c) {
            const std::span<float> row =
                dst.subspan(static_cast<size_t>(c) * n, n);
            const float s = b.bnScale[c];
            const float k = b.bnBias[c];
            for (int t = 0; t < n; ++t) row[t] = row[t] * s + k;
          }
        }
        applyActivation(b.act, dst, b.conv.outChannels, n, n);
        cur = dst;
        useA = !useA;
      }
      head_.process(cur, n, outSpan.subspan(done, n), n, n, false);
      done += n;
    }
  }

 private:
  std::vector<Block> blocks_;
  CausalConv1d head_;
  int maxBlock_ = 512;
  std::vector<float> bufA_;
  std::vector<float> bufB_;
};

// MARK: - NAM A2 SlimmableContainer Model

class SlimmableContainerModel final : public NamModel {
 public:
  struct Submodel {
    float maxValue = 1.0f;
    std::unique_ptr<NamModel> model;
  };

  bool init(std::vector<Submodel> submodels, NamMetadata meta,
            std::string* err) {
    if (submodels.empty()) {
      if (err) *err = "SlimmableContainer has no submodels";
      return false;
    }
    std::sort(submodels.begin(), submodels.end(),
              [](const Submodel& a, const Submodel& b) {
                return a.maxValue < b.maxValue;
              });
    submodels_ = std::move(submodels);
    activeIdx_.store(submodels_.size() - 1, std::memory_order_release);
    metadata_ = std::move(meta);
    metadata_.isSlimmable = true;
    metadata_.weightCount = submodels_.back().model->metadata().weightCount;
    if (!metadata_.hasSampleRate &&
        submodels_.back().model->metadata().hasSampleRate) {
      metadata_.sampleRate = submodels_.back().model->metadata().sampleRate;
      metadata_.hasSampleRate = true;
    }
    if (!metadata_.hasInputLevelDbu &&
        submodels_.back().model->metadata().hasInputLevelDbu) {
      metadata_.inputLevelDbu =
          submodels_.back().model->metadata().inputLevelDbu;
      metadata_.hasInputLevelDbu = true;
    }
    if (!metadata_.hasLoudness &&
        submodels_.back().model->metadata().hasLoudness) {
      metadata_.loudness = submodels_.back().model->metadata().loudness;
      metadata_.hasLoudness = true;
    }
    fadeTotal_ = std::max(64, static_cast<int>(metadata_.sampleRate * 0.010));
    return true;
  }

  void setSlimRatio(float ratio) override {
    if (submodels_.empty()) return;
    const float clamped = std::clamp(ratio, 0.0f, 1.0f);
    size_t target = submodels_.size() - 1;
    for (size_t i = 0; i < submodels_.size(); ++i) {
      if (clamped <= submodels_[i].maxValue + 1e-4f) {
        target = i;
        break;
      }
    }
    const size_t prev = activeIdx_.load(std::memory_order_acquire);
    if (target != prev) {
      submodels_[target].model->reset();
      fadeRemaining_ = fadeTotal_;
      activeIdx_.store(target, std::memory_order_release);
    }
  }

  void reset() override {
    fadeRemaining_ = 0;
    for (auto& sm : submodels_) {
      if (sm.model) sm.model->reset();
    }
  }

  void prewarm(int frames) override {
    for (auto& sm : submodels_) {
      if (sm.model) sm.model->prewarm(frames);
    }
  }

  void process(const float* input, float* output, int numFrames) override {
    if (submodels_.empty() || !output || numFrames <= 0) return;
    const size_t idx = activeIdx_.load(std::memory_order_acquire);
    submodels_[idx].model->process(input, output, numFrames);
    if (fadeRemaining_ > 0) {
      const std::span<float> outSpan(output, static_cast<size_t>(numFrames));
      const float invTotal = 1.0f / static_cast<float>(std::max(1, fadeTotal_));
      for (int i = 0; i < numFrames && fadeRemaining_ > 0; ++i) {
        const float progress =
            1.0f - static_cast<float>(fadeRemaining_) * invTotal;
        outSpan[i] *= progress;
        --fadeRemaining_;
      }
    }
  }

 private:
  std::vector<Submodel> submodels_;
  std::atomic<size_t> activeIdx_{0};
  int fadeTotal_ = 480;
  int fadeRemaining_ = 0;
};

std::unique_ptr<NamModel> loadNamFromJsonValue(const JsonValue& root,
                                               int maxBlockSize,
                                               std::string* errorOut,
                                               int recursionDepth = 0) {
  if (recursionDepth > 4) {
    if (errorOut) *errorOut = "NAM container recursion depth exceeded";
    return nullptr;
  }
  if (!root.isObject()) {
    if (errorOut) *errorOut = "NAM root must be a JSON object";
    return nullptr;
  }

  NamMetadata meta;
  if (const auto* arch = root.get("architecture"))
    meta.architecture = arch->asString();
  if (const auto* ver = root.get("version")) meta.version = ver->asString();
  if (const auto* sr = root.get("sample_rate");
      sr && sr->isNumber() && sr->numVal > 1000.0) {
    meta.sampleRate = sr->numVal;
    meta.hasSampleRate = true;
  }
  if (const auto* md = root.get("metadata"); md && md->isObject()) {
    if (const auto* inLvl = md->get("input_level_dbu");
        inLvl && inLvl->isNumber()) {
      meta.hasInputLevelDbu = true;
      meta.inputLevelDbu = inLvl->numVal;
    }
    if (const auto* outLvl = md->get("output_level_dbu");
        outLvl && outLvl->isNumber()) {
      meta.hasOutputLevelDbu = true;
      meta.outputLevelDbu = outLvl->numVal;
    }
    if (const auto* ld = md->get("loudness"); ld && ld->isNumber()) {
      meta.hasLoudness = true;
      meta.loudness = ld->numVal;
    }
  }

  const auto* cfg = root.get("config");
  if (!cfg || !cfg->isObject()) {
    if (errorOut) *errorOut = "NAM JSON missing config object";
    return nullptr;
  }

  const int clampedBlock = std::max(64, maxBlockSize);

  // NAM A2 SlimmableContainer wraps multiple submodels (top-level only, <= 16).
  if (meta.architecture == "SlimmableContainer" ||
      meta.architecture == "Container") {
    if (recursionDepth > 0) {
      if (errorOut) *errorOut = "Nested SlimmableContainer is not allowed";
      return nullptr;
    }
    const auto* subVal = cfg->get("submodels");
    if (!subVal || !subVal->isArray() || subVal->arrVal.empty() ||
        subVal->arrVal.size() > 16) {
      if (errorOut) *errorOut = "SlimmableContainer invalid submodels array";
      return nullptr;
    }
    std::vector<SlimmableContainerModel::Submodel> subs;
    subs.reserve(subVal->arrVal.size());
    for (const auto& entry : subVal->arrVal) {
      if (!entry.isObject()) continue;
      const auto* modelNode = entry.get("model");
      if (!modelNode || !modelNode->isObject()) continue;
      auto loaded = loadNamFromJsonValue(*modelNode, clampedBlock, errorOut,
                                         recursionDepth + 1);
      if (!loaded) return nullptr;
      SlimmableContainerModel::Submodel sm;
      sm.maxValue = static_cast<float>(
          entry.get("max_value") ? entry.get("max_value")->asDouble(1.0) : 1.0);
      sm.model = std::move(loaded);
      subs.push_back(std::move(sm));
    }
    auto container = std::make_unique<SlimmableContainerModel>();
    if (!container->init(std::move(subs), meta, errorOut)) return nullptr;
    return container;
  }

  const auto* wVal = root.get("weights");
  if (!wVal || !wVal->isArray()) {
    if (errorOut) *errorOut = "NAM JSON missing weights array";
    return nullptr;
  }

  std::vector<float> weights;
  weights.reserve(wVal->arrVal.size());
  for (const auto& e : wVal->arrVal) {
    weights.push_back(static_cast<float>(e.asDouble(0.0)));
  }
  meta.weightCount = static_cast<int>(weights.size());

  if (meta.architecture == "WaveNet") {
    auto model = std::make_unique<WaveNetModel>();
    if (!model->init(*cfg, weights, clampedBlock, meta, errorOut))
      return nullptr;
    return model;
  }
  if (meta.architecture == "LSTM") {
    auto model = std::make_unique<LstmModel>();
    if (!model->init(*cfg, weights, meta, errorOut)) return nullptr;
    return model;
  }
  if (meta.architecture == "Linear") {
    auto model = std::make_unique<LinearModel>();
    if (!model->init(*cfg, weights, clampedBlock, meta, errorOut))
      return nullptr;
    return model;
  }
  if (meta.architecture == "ConvNet") {
    auto model = std::make_unique<ConvNetModel>();
    if (!model->init(*cfg, weights, clampedBlock, meta, errorOut))
      return nullptr;
    return model;
  }

  if (errorOut)
    *errorOut = "Unsupported NAM architecture: " + meta.architecture;
  return nullptr;
}

}  // namespace

// MARK: - NamModel Factory

void NamModel::prewarm(int frames) {
  std::vector<float> zeros(256, 0.0f);
  std::vector<float> sink(256, 0.0f);
  int remaining = frames;
  while (remaining > 0) {
    const int n = std::min(remaining, 256);
    process(zeros.data(), sink.data(), n);
    remaining -= n;
  }
}

std::unique_ptr<NamModel> NamModel::loadFromJson(const std::string& jsonText,
                                                 int maxBlockSize,
                                                 std::string* errorOut) {
  JsonValue root;
  JsonParser parser(jsonText);
  if (!parser.parse(root, errorOut)) return nullptr;
  return loadNamFromJsonValue(root, maxBlockSize, errorOut);
}

std::unique_ptr<NamModel> NamModel::loadFromJsonBytes(const uint8_t* data,
                                                      size_t size,
                                                      int maxBlockSize,
                                                      std::string* errorOut) {
  static constexpr size_t kMaxNamBytes = 64u * 1024u * 1024u;
  if (data == nullptr || size == 0 || size > kMaxNamBytes) {
    if (errorOut) *errorOut = "NAM JSON bytes empty or exceed 64 MB limit";
    return nullptr;
  }
  std::string_view view(reinterpret_cast<const char*>(data), size);
  if (view.size() >= 3 && static_cast<uint8_t>(view[0]) == 0xEF &&
      static_cast<uint8_t>(view[1]) == 0xBB &&
      static_cast<uint8_t>(view[2]) == 0xBF) {
    view.remove_prefix(3);
  }
  JsonValue root;
  JsonParser parser(view);
  if (!parser.parse(root, errorOut)) return nullptr;
  return loadNamFromJsonValue(root, maxBlockSize, errorOut);
}

std::unique_ptr<NamModel> NamModel::loadFromFile(const std::string& filePath,
                                                 int maxBlockSize,
                                                 std::string* errorOut) {
  static constexpr std::streamoff kMaxNamFileBytes = 64 * 1024 * 1024;
  std::ifstream ifs(filePath, std::ios::binary | std::ios::ate);
  if (!ifs) {
    if (errorOut) *errorOut = "Unable to open NAM file: " + filePath;
    return nullptr;
  }
  const std::streamoff fileSize = ifs.tellg();
  if (fileSize <= 0 || fileSize > kMaxNamFileBytes) {
    if (errorOut) *errorOut = "NAM file empty or exceeds 64 MB limit";
    return nullptr;
  }
  ifs.seekg(0, std::ios::beg);
  std::string text(static_cast<size_t>(fileSize), '\0');
  if (!ifs.read(text.data(), fileSize)) {
    if (errorOut) *errorOut = "Failed reading NAM file";
    return nullptr;
  }
  return loadFromJson(text, maxBlockSize, errorOut);
}

// MARK: - SampleRateAdaptedNam

SampleRateAdaptedNam::SampleRateAdaptedNam(std::unique_ptr<NamModel> model,
                                           double hostSampleRate,
                                           int maxBlockSize,
                                           float stageCompensationDb,
                                           float loudnessNormDb)
    : model_(std::move(model)),
      hostSampleRate_(hostSampleRate > 1000.0 ? hostSampleRate : 48000.0),
      modelSampleRate_(model_->metadata().sampleRate > 1000.0
                           ? model_->metadata().sampleRate
                           : 48000.0),
      maxBlockSize_(std::max(64, maxBlockSize)),
      stageGainLinear_(std::pow(
          10.0f,
          ((std::isnan(stageCompensationDb)
                ? 0.0f
                : std::clamp(stageCompensationDb, -18.0f, 18.0f)) +
           (std::isnan(loudnessNormDb)
                ? 0.0f
                : std::clamp(loudnessNormDb, -18.0f, 12.0f))) *
              0.05f)) {
  needsResample_ = std::fabs(hostSampleRate_ - modelSampleRate_) > 1.0;
  ratio_ = modelSampleRate_ / hostSampleRate_;
  if (needsResample_) {
    const int cap = static_cast<int>(std::ceil(maxBlockSize_ * ratio_)) + 16;
    resampledIn_.assign(cap, 0.0f);
    resampledOut_.assign(cap, 0.0f);
    outFifo_.assign(cap * 3 + 32, 0.0f);
    outFifoCount_ = 2;
  }
}

void SampleRateAdaptedNam::reset() {
  model_->reset();
  inPhase_ = 0.0;
  outPhase_ = 0.0;
  lastIn_ = 0.0f;
  std::fill(outFifo_.begin(), outFifo_.end(), 0.0f);
  outFifoCount_ = needsResample_ ? 2 : 0;
}

void SampleRateAdaptedNam::setSlimRatio(float ratio) {
  model_->setSlimRatio(ratio);
}

void SampleRateAdaptedNam::process(const float* input, float* output,
                                   int numFrames) {
  if (numFrames <= 0 || !input || !output) return;
  const std::span<float> outSpan(output, static_cast<size_t>(numFrames));
  if (!needsResample_) {
    model_->process(input, output, numFrames);
    if (std::fabs(stageGainLinear_ - 1.0f) > 1e-5f) {
      for (float& s : outSpan) s *= stageGainLinear_;
    }
    return;
  }
  const std::span<const float> inSpan(input, static_cast<size_t>(numFrames));
  const double invRatio = hostSampleRate_ / modelSampleRate_;
  const int maxCap = static_cast<int>(resampledIn_.size());
  const int fifoCap = static_cast<int>(outFifo_.size());

  int offset = 0;
  while (offset < numFrames) {
    const int chunk = std::min(maxBlockSize_, numFrames - offset);
    const std::span<const float> inPtr = inSpan.subspan(offset, chunk);
    const std::span<float> outPtr = outSpan.subspan(offset, chunk);

    int mCount = 0;
    while (inPhase_ < static_cast<double>(chunk) && mCount < maxCap) {
      const int idx = static_cast<int>(std::floor(inPhase_));
      const float frac = static_cast<float>(inPhase_ - idx);
      const float s0 = (idx <= 0) ? lastIn_ : inPtr[idx - 1];
      const float s1 = inPtr[std::clamp(idx, 0, chunk - 1)];
      resampledIn_[mCount++] = s0 + (s1 - s0) * frac;
      inPhase_ += invRatio;
    }
    inPhase_ -= static_cast<double>(chunk);
    lastIn_ = inPtr[chunk - 1];

    if (mCount > 0) {
      model_->process(resampledIn_.data(), resampledOut_.data(), mCount);
      const int space = std::max(0, fifoCap - outFifoCount_);
      const int toCopy = std::min(mCount, space);
      if (toCopy > 0) {
        std::copy_n(resampledOut_.begin(), toCopy,
                    outFifo_.begin() + outFifoCount_);
        outFifoCount_ += toCopy;
      }
    }

    for (int i = 0; i < chunk; ++i) {
      const int idx = static_cast<int>(std::floor(outPhase_));
      const float frac = static_cast<float>(outPhase_ - idx);
      const int i0 = std::clamp(idx, 0, std::max(0, outFifoCount_ - 1));
      const int i1 = std::clamp(idx + 1, 0, std::max(0, outFifoCount_ - 1));
      outPtr[i] = outFifo_[i0] + (outFifo_[i1] - outFifo_[i0]) * frac;
      outPhase_ += ratio_;
    }

    const int consume =
        std::min(std::max(0, static_cast<int>(std::floor(outPhase_))),
                 std::max(0, outFifoCount_ - 2));
    if (consume > 0) {
      const int remaining = outFifoCount_ - consume;
      if (remaining > 0) {
        std::shift_left(outFifo_.begin(), outFifo_.begin() + outFifoCount_,
                        consume);
      }
      outFifoCount_ = remaining;
      outPhase_ -= static_cast<double>(consume);
    }

    offset += chunk;
  }
  if (std::fabs(stageGainLinear_ - 1.0f) > 1e-5f) {
    for (float& s : outSpan) s *= stageGainLinear_;
  }
}

}  // namespace miniplayer::amp
