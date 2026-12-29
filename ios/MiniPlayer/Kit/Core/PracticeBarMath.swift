// Bar-grid math for the Practice Deck (BpmQuickBar / DownbeatFixRow on
// Android): beat & bar lengths, bar-start ticks across the track, snapping
// loop markers to the nearest bar, downbeat nudges (±1/±2 beats, ±10 ms) and
// "对齐第1拍" alignment, plus the "N小节" span label.

import Foundation

extension PracticeMath {
  /// Duration of one beat in ms (0 for invalid tempos).
  public static func beatMs(bpm: Double) -> Double {
    guard bpm.isFinite, bpm > 0 else { return 0 }
    return 60_000.0 / bpm
  }

  /// Duration of one bar in ms (0 for invalid tempos / meters).
  public static func barMs(bpm: Double, beatsPerBar: Int = 4) -> Double {
    beatMs(bpm: bpm) * Double(max(1, beatsPerBar))
  }

  /// Normalizes a downbeat offset into `[0, barMs)` (ms, fractional).
  static func normalizedOffset(_ offsetMs: Double, bar: Double) -> Double {
    guard bar > 0, offsetMs.isFinite else { return 0 }
    var r = offsetMs.truncatingRemainder(dividingBy: bar)
    if r < 0 { r += bar }
    if r >= bar { r -= bar }
    return r
  }

  /// All bar starts within `[0, durationMs]`. The offset may be negative or
  /// larger than one bar; it is normalized into the first bar.
  public static func barBoundaryTicks(
    bpm: Double, downbeatOffsetMs: Int64, durationMs: Int64, beatsPerBar: Int = 4
  ) -> [Int64] {
    let bar = barMs(bpm: bpm, beatsPerBar: beatsPerBar)
    guard bar > 0, durationMs >= 0 else { return [] }
    // Guard against absurdly dense grids.
    guard Double(durationMs) / bar < 100_000 else { return [] }
    let first = normalizedOffset(Double(downbeatOffsetMs), bar: bar)
    var ticks: [Int64] = []
    var k = 0.0
    while true {
      let t = (first + k * bar).rounded()
      if t > Double(durationMs) { break }
      ticks.append(Int64(t))
      k += 1
    }
    return ticks
  }

  /// Snaps `ms` to the nearest bar start, clamped to `[0, durationMs]`
  /// (durationMs <= 0 means unknown → only clamped at 0). Invalid tempos
  /// return `ms` unchanged.
  public static func snapToNearestBar(
    _ ms: Int64, bpm: Double, downbeatOffsetMs: Int64, durationMs: Int64, beatsPerBar: Int = 4
  ) -> Int64 {
    let bar = barMs(bpm: bpm, beatsPerBar: beatsPerBar)
    guard bar > 0 else { return ms }
    let first = normalizedOffset(Double(downbeatOffsetMs), bar: bar)
    let k = ((Double(ms) - first) / bar).rounded()
    var t = first + k * bar
    if durationMs > 0 {
      // Keep the snapped point on a real bar inside the track when possible.
      while t > Double(durationMs) + 0.5, t - bar >= 0 { t -= bar }
    }
    while t < 0 { t += bar }
    var out = Int64(t.rounded())
    if durationMs > 0 { out = min(out, durationMs) }
    return max(0, out)
  }

  /// Shifts the downbeat by whole beats (±1拍 / ±2拍); result in `[0, barMs)`.
  public static func nudgeDownbeat(offsetMs: Int64, beats: Int, bpm: Double, beatsPerBar: Int = 4)
    -> Int64
  {
    let bar = barMs(bpm: bpm, beatsPerBar: beatsPerBar)
    guard bar > 0 else { return offsetMs }
    let shifted = Double(offsetMs) + Double(beats) * beatMs(bpm: bpm)
    return roundedInBar(normalizedOffset(shifted, bar: bar), bar: bar)
  }

  /// Shifts the downbeat by `deltaMs` (±10 ms fine fix); result in `[0, barMs)`.
  public static func nudgeDownbeat(
    offsetMs: Int64, deltaMs: Int64, bpm: Double, beatsPerBar: Int = 4
  ) -> Int64 {
    let bar = barMs(bpm: bpm, beatsPerBar: beatsPerBar)
    guard bar > 0 else { return offsetMs + deltaMs }
    return roundedInBar(normalizedOffset(Double(offsetMs + deltaMs), bar: bar), bar: bar)
  }

  /// "对齐第1拍": the downbeat offset (in `[0, barMs)`) that makes `toMs` a bar start.
  public static func alignDownbeat(toMs: Int64, bpm: Double, beatsPerBar: Int = 4) -> Int64 {
    let bar = barMs(bpm: bpm, beatsPerBar: beatsPerBar)
    guard bar > 0 else { return max(0, toMs) }
    return roundedInBar(normalizedOffset(Double(toMs), bar: bar), bar: bar)
  }

  /// Bar count label for a loop span, e.g. "4小节" / "4 bars" / "4小節". Values within 0.05 of an
  /// integer are rounded; otherwise one decimal is shown.
  public static func barsLabel(
    spanMs: Int64, bpm: Double?, beatsPerBar: Int = 4, language: ResolvedLanguage? = nil
  ) -> String? {
    guard let bpm, spanMs > 0 else { return nil }
    let bar = barMs(bpm: bpm, beatsPerBar: beatsPerBar)
    guard bar > 0 else { return nil }
    let lang = language ?? L10n.resolvedLanguage
    let bars = Double(spanMs) / bar
    let nearest = bars.rounded()
    if abs(bars - nearest) <= 0.05 {
      guard nearest >= 1 else { return nil }
      let n = Int(nearest)
      return n == 1
        ? L10n.t(.practiceBarsSingular, language: lang)
        : L10n.f(.practiceBarsInteger, language: lang, n)
    }
    let oneDecimal = (bars * 10).rounded() / 10
    if oneDecimal == oneDecimal.rounded() {
      let n = Int(oneDecimal)
      return n == 1
        ? L10n.t(.practiceBarsSingular, language: lang)
        : L10n.f(.practiceBarsInteger, language: lang, n)
    }
    return L10n.f(.practiceBarsDecimal, language: lang, oneDecimal)
  }

  /// Rounds a normalized offset to ms, wrapping a rounded `barMs` back to 0.
  private static func roundedInBar(_ v: Double, bar: Double) -> Int64 {
    let r = Int64(v.rounded())
    return Double(r) >= bar.rounded() ? 0 : r
  }
}
