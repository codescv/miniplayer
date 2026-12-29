// Practice workbench (Concept C Luminous Glass Hero Screen):
//   - WaveformLoopRuler: frosted glass card with 240-bar Canvas waveform, crisp section divider
//     lines, active section glow, bar ticks & bar numbers, playhead, and direct scrubbing
//   - PracticeSectionsRow: horizontal frosted section chips (shown when > 1 section) with 1-tap
//     jump/loop and context-menu tone picker, rename, and merge-delete
//   - PracticeDeckView: compact controls:
//       Row 1: 3-way Loop Mode switcher (Off / Track / Section when > 1 section) + Split Here
//       Row 2: [-5%][1.00x][+5%] + Pitch · Stems · 4拍 · BPM · Keep Screen On (+ Mirror for video)
//       Row 3: PracticeToneStrip + expandable inline panels (Pitch / Stems / BPM / Tone & Sections)

import SwiftUI

/// Which inline panel of the deck is expanded.
enum DeckPanel: Equatable {
  case none
  case pitch
  case stems
  case bpm
  case tone
}

/// `00:12.3` style timestamp formatter.
enum DeckFormat {
  static func ab(_ ms: Int64) -> String {
    let c = max(0, ms)
    return String(format: "%02d:%02d.%d", c / 60_000, (c / 1000) % 60, (c / 100) % 10)
  }
}

// MARK: - Ruler + sections (top half)

struct PracticeRulerSection: View {
  let track: Track
  let clock: PlaybackClock

  var body: some View {
    VStack(spacing: 8) {
      WaveformLoopRuler(track: track, clock: clock)
      PracticeSectionsRow(track: track)
    }
  }
}

struct WaveformLoopRuler: View {
  @EnvironmentObject var model: AppModel
  @EnvironmentObject var playback: PlaybackController
  @EnvironmentObject var guitar: GuitarRigController
  @Environment(\.colorScheme) private var scheme
  @Environment(\.appLanguage) private var lang
  let track: Track
  @ObservedObject var clock: PlaybackClock
  @State private var bars: [Float] = []
  @State private var scrubMs: Int64?

  private var preset: PracticePreset { playback.practiceState.preset }
  private var duration: Int64 { max(1, max(clock.durationMs, track.durationMs)) }
  private var position: Int64 { scrubMs ?? clock.positionMs }
  private var bpm: Double? { track.bpm.flatMap { $0 > 0 ? $0 : nil } }
  private var downbeat: Int64 { preset.downbeatOffsetMs ?? 0 }
  private var sections: [SongToneSection] { guitar.currentTrackArrangement?.sections ?? [] }
  private var hasMultipleSections: Bool { sections.count > 1 }
  private var loopMode: PracticeLoopMode { playback.effectivePracticeLoopMode }
  private var activeSection: SongToneSection? {
    SongToneArrangement.sectionForLooping(in: sections, atMs: position, durationMs: duration)
  }
  private var activeSectionRange: ClosedRange<Int64>? {
    guard let sec = activeSection else { return nil }
    return SongToneArrangement.resolvedRange(for: sec, in: sections, durationMs: duration)
  }

  var body: some View {
    VStack(spacing: 6) {
      readout
      waveform
    }
    .padding(.horizontal, 11)
    .padding(.vertical, 10)
    .luminousCard(cornerRadius: 18)
    .task(id: track.id) { await loadBars() }
  }

  private var readout: some View {
    HStack(spacing: 6) {
      Text(PracticeMath.formatTimestamp(position))
        .frame(minWidth: 46, alignment: .leading)
      Spacer(minLength: 2)
      Text(loopStatus)
        .fontWeight(.bold)
        .foregroundStyle(
          loopMode != .off
            ? LuminousPalette.accentText(scheme)
            : LuminousPalette.inkMuted(scheme)
        )
        .lineLimit(1)
        .minimumScaleFactor(0.72)
      Spacer(minLength: 2)
      Text(PracticeMath.formatTimestamp(max(clock.durationMs, track.durationMs)))
        .frame(minWidth: 46, alignment: .trailing)
    }
    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
    .foregroundStyle(LuminousPalette.inkMuted(scheme))
  }

  private var loopStatus: String {
    let state = playback.practiceState
    switch loopMode {
    case .section:
      if hasMultipleSections, let sec = activeSection, let r = activeSectionRange {
        let spanMs = r.upperBound - r.lowerBound
        let span =
          PracticeMath.barsLabel(spanMs: spanMs, bpm: bpm, language: lang)
          ?? String(format: "%.1fs", Double(spanMs) / 1000)
        var s =
          "\(sec.label) · \(DeckFormat.ab(r.lowerBound))–\(DeckFormat.ab(r.upperBound)) (\(span))"
        if state.completedLoops > 0 {
          s += L10n.f(.practiceLoopPassCount, language: lang, state.completedLoops + 1)
        }
        return s
      }
      return L10n.t(.practiceLoopModeSectionFull, language: lang)
    case .track:
      var s = L10n.t(.practiceLoopModeTrackFull, language: lang)
      if hasMultipleSections, let sec = activeSection {
        s += " · \(sec.label)"
      }
      if state.completedLoops > 0 {
        s += L10n.f(.practiceLoopPassCount, language: lang, state.completedLoops + 1)
      }
      return s
    case .off:
      if hasMultipleSections, let sec = activeSection, let r = activeSectionRange {
        return "\(sec.label) · \(DeckFormat.ab(r.lowerBound))–\(DeckFormat.ab(r.upperBound))"
      }
      return L10n.t(.practiceLoopModeOffFull, language: lang)
    }
  }

  private var waveform: some View {
    GeometryReader { geo in
      let w = geo.size.width
      let h = geo.size.height
      Canvas { ctx, size in
        drawWaveform(ctx: ctx, size: size)
      }
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 0)
          .onChanged { v in scrubMs = ms(atX: v.location.x, width: w) }
          .onEnded { v in
            playback.seek(toMs: ms(atX: v.location.x, width: w))
            scrubMs = nil
          }
      )
      .frame(width: w, height: h)
    }
    .frame(height: 58)
    .background {
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .fill(LuminousPalette.pillMuted(scheme))
    }
    .overlay {
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .strokeBorder(LuminousPalette.glassBorder(scheme), lineWidth: 1)
    }
    .clipShape(.rect(cornerRadius: 12, style: .continuous))
    .accessibilityElement()
    .accessibilityLabel(L10n.t(.practiceWaveformAccessibility, language: lang))
    .accessibilityValue(PracticeMath.formatDuration(position))
    .accessibilityAdjustableAction { dir in playback.skip(bySeconds: dir == .increment ? 5 : -5) }
  }

  private func drawWaveform(ctx: GraphicsContext, size: CGSize) {
    let w = size.width
    let h = size.height
    let d = CGFloat(duration)
    let isDark = scheme == .dark
    func x(_ ms: Int64) -> CGFloat { CGFloat(ms) / d * w }

    // Active section glowing window when the song is split into > 1 section.
    let activeXRange: (CGFloat, CGFloat)? = {
      guard hasMultipleSections, let r = activeSectionRange else { return nil }
      return (x(r.lowerBound), x(r.upperBound))
    }()
    if let (sx, ex) = activeXRange {
      let rect = CGRect(x: sx, y: 0, width: max(2, ex - sx), height: h)
      let fillOpacity: Double =
        loopMode == .section ? (isDark ? 0.24 : 0.18) : (isDark ? 0.11 : 0.08)
      ctx.fill(Path(rect), with: .color(LuminousPalette.coral.opacity(fillOpacity)))
    }

    // 240-bar high-res RMS waveform
    let values = bars.isEmpty ? Array(repeating: Float(0.14), count: 140) : bars
    let n = values.count
    let slot = w / CGFloat(n)
    let barW = max(1.1, slot * 0.62)
    let playX = x(position)
    let topReserve: CGFloat = bpm != nil ? 12 : 6
    let availH = h - topReserve - 6
    let centerY = topReserve + availH / 2

    for (i, v) in values.enumerated() {
      let bh = max(2.5, CGFloat(v) * availH)
      let bx = CGFloat(i) * slot + (slot - barW) / 2
      let rect = CGRect(x: bx, y: centerY - bh / 2, width: barW, height: bh)
      let inActiveSection: Bool = {
        guard loopMode == .section, let (sx, ex) = activeXRange else { return false }
        return bx >= sx && bx <= ex
      }()
      let played = bx <= playX
      let color: Color = {
        if inActiveSection { return LuminousPalette.coral.opacity(played ? 0.96 : 0.72) }
        if played { return LuminousPalette.coral.opacity(0.75) }
        return isDark
          ? Color.white.opacity(0.22) : Color(red: 0.39, green: 0.45, blue: 0.55).opacity(0.35)
      }()
      ctx.fill(Path(roundedRect: rect, cornerRadius: barW / 2), with: .color(color))
    }

    // Magnetic bar ticks & bar numbers
    if let bpm {
      let ticks = PracticeMath.barBoundaryTicks(
        bpm: bpm, downbeatOffsetMs: downbeat, durationMs: duration)
      if ticks.count < Int(w / 3) {
        let minLabelGap: CGFloat = 24
        var lastLabelX: CGFloat = -minLabelGap
        for (idx, t) in ticks.enumerated() {
          let tx = x(t)
          var p = Path()
          p.move(to: CGPoint(x: tx, y: 0))
          p.addLine(to: CGPoint(x: tx, y: 5))
          p.move(to: CGPoint(x: tx, y: h - 4))
          p.addLine(to: CGPoint(x: tx, y: h))
          ctx.stroke(
            p,
            with: .color((isDark ? Color.white : Color.black).opacity(0.24)),
            lineWidth: 0.9)
          if tx - lastLabelX >= minLabelGap && tx < w - 14 {
            lastLabelX = tx
            let text = Text("\(idx + 1)")
              .font(.system(size: 8, weight: .semibold, design: .monospaced))
              .foregroundStyle(isDark ? Color.white.opacity(0.45) : Color.black.opacity(0.42))
            ctx.draw(text, at: CGPoint(x: tx + 2, y: 5.5), anchor: .leading)
          }
        }
      }
    }

    // Crisp section divider lines & bottom cut notches for every internal split boundary
    if hasMultipleSections {
      let dividers = sections.map(\.startMs).filter { $0 > 0 && $0 < duration }
      for boundary in dividers {
        let bx = x(boundary)
        var line = Path()
        line.move(to: CGPoint(x: bx, y: 0))
        line.addLine(to: CGPoint(x: bx, y: h))
        ctx.stroke(line, with: .color(LuminousPalette.coral), lineWidth: 1.8)

        var notch = Path()
        notch.move(to: CGPoint(x: bx, y: h - 5))
        notch.addLine(to: CGPoint(x: bx - 3.5, y: h))
        notch.addLine(to: CGPoint(x: bx + 3.5, y: h))
        notch.closeSubpath()
        ctx.fill(notch, with: .color(LuminousPalette.coral))
      }
    }

    // Crisp playhead
    var ph = Path()
    ph.move(to: CGPoint(x: playX, y: 0))
    ph.addLine(to: CGPoint(x: playX, y: h))
    ctx.stroke(
      ph, with: .color(isDark ? Color.white : LuminousPalette.inkPrimary(scheme)), lineWidth: 2)
  }

  private func ms(atX x: CGFloat, width: CGFloat) -> Int64 {
    Int64(Double(max(0, min(1, x / max(1, width)))) * Double(duration))
  }

  private func loadBars() async {
    if let cached = WaveformExtractor.shared.cachedBars(trackID: track.id) {
      bars = cached
      return
    }
    bars = []
    let scanner = model.scanner
    let t = track
    let result: [Float]? = await Task.detached(priority: .utility) {
      scanner.withFileAccess(t) { url in
        try? WaveformExtractor.shared.extract(fileURL: url, trackID: t.id)
      } ?? nil
    }.value
    guard !Task.isCancelled else { return }
    if let result { bars = result }
  }
}

/// Horizontal section chips shown directly beneath the waveform whenever the track is split into
/// more than one section. Tap jumps to (and loops, when `.section` mode is active) the section;
/// long-press assigns a tone preset, renames, or merges & deletes the section.
struct PracticeSectionsRow: View {
  @EnvironmentObject var model: AppModel
  @EnvironmentObject var playback: PlaybackController
  @EnvironmentObject var guitar: GuitarRigController
  @EnvironmentObject var modals: LuminousModalPresenter
  @Environment(\.colorScheme) private var scheme
  @Environment(\.appLanguage) private var lang
  let track: Track

  @State private var pickingToneForSection: SongToneSection?

  private var sections: [SongToneSection] { guitar.currentTrackArrangement?.sections ?? [] }
  private var duration: Int64 { max(playback.durationMs, track.durationMs) }

  var body: some View {
    if sections.count > 1 {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 7) {
          ForEach(sections) { sec in
            let active = guitar.activeArrangementSectionID == sec.id
            Button {
              UIImpactFeedbackGenerator(style: .light).impactOccurred()
              guitar.jumpToArrangementSection(sec)
              playback.refreshPosition()
            } label: {
              HStack(spacing: 5) {
                Circle()
                  .fill(active ? Color.white : LuminousPalette.coral)
                  .frame(width: 5.5, height: 5.5)
                Text(sec.label)
                  .font(.caption.weight(.bold))
                  .lineLimit(1)
                Text(rangeLabel(sec))
                  .font(.system(size: 10, weight: .semibold, design: .monospaced))
                  .opacity(active ? 0.92 : 0.72)
              }
              .foregroundStyle(active ? Color.white : LuminousPalette.inkPrimary(scheme))
              .padding(.horizontal, 10)
              .padding(.vertical, 6)
              .background {
                if active {
                  Capsule().fill(LuminousPalette.playGradient)
                } else {
                  Capsule().fill(LuminousPalette.glassFill(scheme, strong: true))
                }
              }
              .overlay {
                Capsule().strokeBorder(
                  active ? Color.white.opacity(0.28) : LuminousPalette.glassBorder(scheme),
                  lineWidth: 0.75)
              }
            }
            .buttonStyle(.plain)
            .contextMenu {
              Button {
                pickingToneForSection = sec
              } label: {
                Label(
                  L10n.t(.practiceSectionPickToneAction, language: lang),
                  systemImage: "slider.horizontal.3")
              }
              Button {
                modals.presentInput(
                  LuminousInputConfig(
                    title: L10n.t(.practiceSectionRenameAction, language: lang),
                    placeholder: L10n.t(.practiceSectionRenamePlaceholder, language: lang),
                    initialText: sec.label,
                    confirmTitle: L10n.t(.save, language: lang)
                  ) { text, _ in
                    guitar.renameArrangementSection(id: sec.id, to: text)
                  }
                )
              } label: {
                Label(L10n.t(.practiceSectionRenameAction, language: lang), systemImage: "pencil")
              }
              Button(role: .destructive) {
                guitar.deleteArrangementSection(id: sec.id)
              } label: {
                Label(
                  L10n.t(.practiceSectionMergeDeleteAction, language: lang), systemImage: "trash")
              }
            }
          }
        }
        .padding(.horizontal, 2)
      }
      .sheet(item: $pickingToneForSection) { sec in
        let matched = sec.presetID.flatMap { id in guitar.presets.first { $0.id == id } }
        TonePresetPickerSheet(
          initialIsCustom: matched.map { !$0.isBuiltIn } ?? false,
          selectedPresetID: sec.presetID
        ) { preset in
          guitar.updateArrangementSectionPreset(id: sec.id, preset: preset)
        }
        .environmentObject(model)
        .environmentObject(guitar)
        .environment(\.appLanguage, lang)
      }
    }
  }

  private func rangeLabel(_ sec: SongToneSection) -> String {
    if let r = SongToneArrangement.resolvedRange(for: sec, in: sections, durationMs: duration) {
      return
        "\(PracticeMath.formatDuration(r.lowerBound))–\(PracticeMath.formatDuration(r.upperBound))"
    }
    return PracticeMath.formatDuration(sec.startMs)
  }
}

// MARK: - Controls (2 compact rows + Tone Strip + expanded inline frosted panel)

struct PracticeDeckView: View {
  @EnvironmentObject var model: AppModel
  @EnvironmentObject var playback: PlaybackController
  let track: Track
  @State private var panel: DeckPanel = .none

  var body: some View {
    VStack(spacing: 8) {
      PracticeLoopAndSplitStrip(track: track, clock: playback.clock)
      SpeedAndSecondaryStrip(track: track, panel: $panel)
      PracticeToneStrip(panel: $panel)
      switch panel {
      case .pitch:
        PitchShiftInlinePanel()
          .transition(.opacity.combined(with: .move(edge: .top)))
      case .stems:
        StemMixerInlinePanel(panel: $panel)
          .transition(.opacity.combined(with: .move(edge: .top)))
      case .bpm:
        BpmQuickBar(track: track)
          .transition(.opacity.combined(with: .move(edge: .top)))
      case .tone:
        ToneQuickInlinePanel(track: track, panel: $panel)
          .transition(.opacity.combined(with: .move(edge: .top)))
      case .none:
        EmptyView()
      }
    }
    .animation(.spring(response: 0.28, dampingFraction: 0.84), value: panel)
    .onChange(of: track.id) { _, _ in panel = .none }
  }
}

/// Row 1: 3-way Loop Mode toggle (`Off` / `Track` / `Section` when > 1 section) + Split Section
/// button.
struct PracticeLoopAndSplitStrip: View {
  @EnvironmentObject var playback: PlaybackController
  @EnvironmentObject var guitar: GuitarRigController
  @Environment(\.colorScheme) private var scheme
  @Environment(\.appLanguage) private var lang
  let track: Track
  let clock: PlaybackClock

  private var hasMultipleSections: Bool {
    (guitar.currentTrackArrangement?.sections.count ?? 0) > 1
  }
  private var activeMode: PracticeLoopMode { playback.effectivePracticeLoopMode }

  var body: some View {
    HStack(spacing: 6) {
      // 3-way Practice Loop Mode capsule: Off / Track / Section (> 1 section)
      HStack(spacing: 2) {
        loopSegment(.off, symbol: "arrow.right.to.line", enabled: true)
        loopSegment(.track, symbol: "repeat.1", enabled: true)
        loopSegment(.section, symbol: "repeat", enabled: hasMultipleSections)
      }
      .padding(3)
      .frame(height: 38)
      .background {
        Capsule().fill(LuminousPalette.glassFill(scheme, strong: true))
      }
      .overlay {
        Capsule().strokeBorder(LuminousPalette.glassBorder(scheme), lineWidth: 1)
      }

      // Isolated 10 Hz playhead observer so disabling at start/end never invalidates parent rows.
      SplitSectionButton(track: track, clock: clock, compact: true)
    }
  }

  private func loopSegment(_ mode: PracticeLoopMode, symbol: String, enabled: Bool) -> some View {
    let selected = activeMode == mode
    let highlightCoral = selected && mode != .off
    return Button {
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
      withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
        playback.setPracticeLoopMode(mode)
      }
    } label: {
      HStack(spacing: 3.5) {
        Image(systemName: symbol)
          .font(.system(size: 10.5, weight: .bold))
        Text(mode.shortLabel(in: lang))
          .font(.system(size: 11, weight: selected ? .bold : .semibold))
          .lineLimit(1)
          .minimumScaleFactor(0.75)
      }
      .foregroundStyle(
        highlightCoral
          ? Color.white
          : (selected ? LuminousPalette.inkPrimary(scheme) : LuminousPalette.inkSecondary(scheme))
      )
      .frame(maxWidth: .infinity)
      .frame(height: 32)
      .background {
        if highlightCoral {
          Capsule().fill(LuminousPalette.playGradient)
        } else if selected {
          Capsule().fill(LuminousPalette.pillMuted(scheme))
        }
      }
    }
    .buttonStyle(.plain)
    .disabled(!enabled)
    .opacity(enabled ? 1 : 0.36)
    .accessibilityLabel(mode.label(in: lang))
  }
}

/// Isolated button observing `PlaybackClock` to add a section divider at the current playhead
/// position (disabled at start, end, or too close to an existing divider).
struct SplitSectionButton: View {
  @EnvironmentObject var model: AppModel
  @EnvironmentObject var guitar: GuitarRigController
  @Environment(\.colorScheme) private var scheme
  @Environment(\.appLanguage) private var lang
  let track: Track
  @ObservedObject var clock: PlaybackClock
  let compact: Bool

  private var duration: Int64 { max(clock.durationMs, track.durationMs) }
  private var canSplit: Bool {
    guitar.canSplitSectionAt(positionMs: clock.positionMs, durationMs: duration)
  }

  var body: some View {
    Button {
      UIImpactFeedbackGenerator(style: .medium).impactOccurred()
      let splitAt = clock.positionMs
      if let created = guitar.splitArrangementSectionAtPlayhead() {
        model.banner = L10n.f(
          .practiceSplitAddedBanner, language: lang, DeckFormat.ab(splitAt), created.label)
      }
    } label: {
      HStack(spacing: 4) {
        Image(systemName: "scissors")
          .font(.system(size: compact ? 11.5 : 10, weight: .bold))
        Text(
          L10n.t(
            compact ? .practiceSplitSectionShort : .practiceSplitSectionHere, language: lang)
        )
        .font(compact ? .system(size: 11.5, weight: .bold) : .caption2.weight(.bold))
        .lineLimit(1)
      }
      .foregroundStyle(
        compact
          ? (canSplit ? LuminousPalette.accentText(scheme) : LuminousPalette.inkMuted(scheme))
          : Color.white
      )
      .padding(.horizontal, compact ? 12 : 10)
      .frame(height: compact ? 38 : 30)
      .background {
        if compact {
          Capsule().fill(
            canSplit
              ? LuminousPalette.coral.opacity(scheme == .dark ? 0.22 : 0.14)
              : LuminousPalette.glassFill(scheme, strong: true))
        } else {
          RoundedRectangle(cornerRadius: 9, style: .continuous)
            .fill(LuminousPalette.playGradient)
        }
      }
      .overlay {
        if compact {
          Capsule().strokeBorder(
            canSplit ? LuminousPalette.coral.opacity(0.42) : LuminousPalette.glassBorder(scheme),
            lineWidth: 1)
        }
      }
    }
    .buttonStyle(.plain)
    .disabled(!canSplit)
    .opacity(canSplit ? 1 : 0.38)
    .accessibilityLabel(L10n.t(.practiceSplitSectionHere, language: lang))
    .accessibilityHint(canSplit ? "" : L10n.t(.practiceSplitDisabledHint, language: lang))
  }
}

/// Row 2: `[-5% | speed | +5%]` + Pitch, Stems, Count-in, BPM, Keep Screen On (+ Mirror for video).
///
/// Videos get the full practice set (变调 / 分轨 / BPM run on the engine-played audio track) plus
/// Mirror: 6 secondary controls, so the row compacts (narrower speed capsule, spacing and toggle
/// minimum widths, like Android's `PracticeDeck.kt`) to sit on one row on 375–393 pt iPhones.
struct SpeedAndSecondaryStrip: View {
  @EnvironmentObject var model: AppModel
  @EnvironmentObject var playback: PlaybackController
  @Environment(\.colorScheme) private var scheme
  @Environment(\.appLanguage) private var lang
  let track: Track
  @Binding var panel: DeckPanel

  private var preset: PracticePreset { playback.practiceState.preset }

  /// Layout metrics: regular (5 controls) vs compact (videos: 6 controls).
  struct Metrics: Equatable {
    var spacing: CGFloat
    var stepWidth: CGFloat
    var speedWidth: CGFloat
    var toggleMinWidth: CGFloat
    var bpmMinWidth: CGFloat

    static let regular = Metrics(
      spacing: 5, stepWidth: 38, speedWidth: 52, toggleMinWidth: 34, bpmMinWidth: 38)
    static let compact = Metrics(
      spacing: 4, stepWidth: 32, speedWidth: 46, toggleMinWidth: 30, bpmMinWidth: 32)

    static func forKind(_ kind: MediaKind) -> Metrics { kind == .video ? .compact : .regular }

    /// Speed capsule width (two step buttons, the readout and two 1 pt dividers).
    var speedCapsuleWidth: CGFloat { stepWidth * 2 + speedWidth + 2 }

    /// Minimum row width for `secondaryControls` toggles (one of them the BPM chip) with the 2 pt
    /// spacer.
    func minimumRowWidth(secondaryControls: Int) -> CGFloat {
      let items = 2 + secondaryControls  // capsule + spacer + controls
      return speedCapsuleWidth + 2 + CGFloat(secondaryControls - 1) * toggleMinWidth
        + bpmMinWidth + CGFloat(items - 1) * spacing
    }
  }

  private var metrics: Metrics { .forKind(track.kind) }
  /// Pitch shift and stems need the audio to play through the practice engine.
  private var audioPractice: Bool { playback.currentTrackSupportsAudioPractice }

  var body: some View {
    HStack(spacing: metrics.spacing) {
      speedCapsule
      // Lowest priority: the flexible toggles get the spare width, the gap stays 2 pt.
      Spacer(minLength: 2).layoutPriority(-1)
      toggle(
        symbol: "music.note",
        caption: audioPractice && abs(preset.pitchSemitones) > 0.001
          ? PitchFormat.short(preset.pitchSemitones) : nil,
        active: audioPractice && (panel == .pitch || abs(preset.pitchSemitones) > 0.001),
        label: audioPractice
          ? L10n.t(.practicePitchAccessibility, language: lang)
          : L10n.t(.practiceVideoAudioUnavailable, language: lang)
      ) { flip(.pitch) }
      .disabled(!audioPractice)
      .opacity(audioPractice ? 1 : 0.42)

      // Stays tappable without audio so the panel can explain why stems are unavailable.
      toggle(
        symbol: "slider.horizontal.3",
        caption: nil,
        active: audioPractice
          && (panel == .stems || !playback.stemMix.isUnity || playback.stemsReady),
        label: L10n.t(.practiceStemsAccessibility, language: lang)
      ) { flip(.stems) }
      .opacity(audioPractice ? 1 : 0.42)

      toggle(
        symbol: "timer",
        caption: playback.countInMode == .beat4
          ? L10n.t(.practiceCountInShort, language: lang) : nil,
        active: playback.countInMode == .beat4,
        label: L10n.t(.practiceCountInAccessibility, language: lang)
      ) {
        playback.setCountInMode(playback.countInMode == .beat4 ? .off : .beat4)
      }

      bpmChip

      toggle(
        symbol: "sun.max",
        caption: nil,
        active: playback.keepScreenOn,
        label: L10n.t(.practiceKeepScreenOnAccessibility, language: lang)
      ) {
        playback.keepScreenOn.toggle()
      }

      if track.kind == .video {
        toggle(
          symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right",
          caption: nil,
          active: playback.videoMirror,
          label: L10n.t(.practiceVideoMirrorAccessibility, language: lang)
        ) {
          playback.videoMirror.toggle()
        }
      }
    }
    .onChange(of: audioPractice) { _, supported in
      if !supported, panel == .pitch { panel = .none }
    }
  }

  private func flip(_ p: DeckPanel) { panel = panel == p ? .none : p }

  private var speedCapsule: some View {
    HStack(spacing: 0) {
      Button {
        playback.practice.stepSpeed(by: -PracticeMath.speedStep)
      } label: {
        Text("-5%")
          .fontWeight(.semibold)
          .foregroundStyle(LuminousPalette.inkSecondary(scheme))
          .lineLimit(1)
          .minimumScaleFactor(0.8)
          .frame(width: metrics.stepWidth, height: 38)
          .contentShape(Rectangle())
      }
      .accessibilityLabel(L10n.t(.practiceSpeedDownAccessibility, language: lang))

      Rectangle()
        .fill(LuminousPalette.glassBorder(scheme))
        .frame(width: 1, height: 18)

      Button {
        playback.practice.resetSpeed()
      } label: {
        Text(String(format: "%.2fx", preset.speed))
          .fontWeight(.bold)
          .foregroundStyle(
            abs(preset.speed - 1) > 0.001
              ? LuminousPalette.accentText(scheme)
              : LuminousPalette.inkPrimary(scheme)
          )
          .lineLimit(1)
          .minimumScaleFactor(0.8)
          .frame(width: metrics.speedWidth, height: 38)
          .contentShape(Rectangle())
      }
      .accessibilityLabel(L10n.f(.practiceSpeedResetAccessibility, language: lang, preset.speed))

      Rectangle()
        .fill(LuminousPalette.glassBorder(scheme))
        .frame(width: 1, height: 18)

      Button {
        playback.practice.stepSpeed(by: PracticeMath.speedStep)
      } label: {
        Text("+5%")
          .fontWeight(.semibold)
          .foregroundStyle(LuminousPalette.inkSecondary(scheme))
          .lineLimit(1)
          .minimumScaleFactor(0.8)
          .frame(width: metrics.stepWidth, height: 38)
          .contentShape(Rectangle())
      }
      .accessibilityLabel(L10n.t(.practiceSpeedUpAccessibility, language: lang))
    }
    .font(.system(size: 11.5, design: .monospaced))
    .buttonStyle(.plain)
    .background {
      Capsule().fill(LuminousPalette.glassFill(scheme, strong: true))
    }
    .overlay {
      Capsule().strokeBorder(LuminousPalette.glassBorder(scheme), lineWidth: 1)
    }
  }

  private var bpmChip: some View {
    let active = panel == .bpm
    return Button {
      flip(.bpm)
    } label: {
      VStack(spacing: 0) {
        Text("BPM").font(.system(size: 7.5, weight: .bold))
        Text(track.bpm.map { "\(Int($0.rounded()))" } ?? "--")
          .font(.system(size: 11, weight: .bold, design: .monospaced))
      }
      .frame(minWidth: metrics.bpmMinWidth, maxWidth: .infinity)
      .frame(height: 38)
      .background {
        RoundedRectangle(cornerRadius: 11, style: .continuous).fill(
          active
            ? LuminousPalette.coral.opacity(scheme == .dark ? 0.24 : 0.16)
            : LuminousPalette.glassFill(scheme, strong: true))
      }
      .overlay {
        RoundedRectangle(cornerRadius: 11, style: .continuous)
          .strokeBorder(
            active ? LuminousPalette.coral.opacity(0.42) : LuminousPalette.glassBorder(scheme),
            lineWidth: 1)
      }
      .foregroundStyle(
        active ? LuminousPalette.accentText(scheme) : LuminousPalette.inkSecondary(scheme))
    }
    .buttonStyle(.plain)
    .accessibilityLabel(
      L10n.f(
        .practiceBpmAccessibility, language: lang,
        track.bpm.map { "\(Int($0.rounded()))" } ?? L10n.t(.unknown, language: lang)))
  }

  private func toggle(
    symbol: String, caption: String?, active: Bool, label: String, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      VStack(spacing: 1) {
        Image(systemName: symbol)
          .font(.system(size: caption == nil ? 14 : 11, weight: .semibold))
        if let caption {
          Text(caption)
            .font(.system(size: 9, weight: .bold, design: .monospaced))
            .lineLimit(1)
            .minimumScaleFactor(0.65)
        }
      }
      .frame(minWidth: metrics.toggleMinWidth, maxWidth: .infinity)
      .frame(height: 38)
      .background {
        RoundedRectangle(cornerRadius: 11, style: .continuous).fill(
          active
            ? LuminousPalette.coral.opacity(scheme == .dark ? 0.24 : 0.16)
            : LuminousPalette.glassFill(scheme, strong: true))
      }
      .overlay {
        RoundedRectangle(cornerRadius: 11, style: .continuous)
          .strokeBorder(
            active ? LuminousPalette.coral.opacity(0.42) : LuminousPalette.glassBorder(scheme),
            lineWidth: 1)
      }
      .foregroundStyle(
        active ? LuminousPalette.accentText(scheme) : LuminousPalette.inkSecondary(scheme))
    }
    .buttonStyle(.plain)
    .accessibilityLabel(label)
  }
}

// MARK: - Inline Frosted Glass Panels

private struct InlinePanelCard<Content: View>: View {
  @ViewBuilder var content: Content

  var body: some View {
    VStack(alignment: .leading, spacing: 10) { content }
      .padding(13)
      .frame(maxWidth: .infinity, alignment: .leading)
      .luminousCard(cornerRadius: 20)
  }
}

/// Custom scroll-safe fluid glowing gradient slider used across Tone Studio, Pitch, Stems, and Mix.
/// Requires a horizontal-dominant pan (`|vx| > |vy| * 1.4`) so vertical `ScrollView` scrolling
/// never accidentally touches or jumps any slider value.
struct LuminousGradientSlider: View {
  @Environment(\.colorScheme) private var scheme
  let value: Double
  let range: ClosedRange<Double>
  var dimmed = false
  let onChanged: (Double) -> Void
  let onEnded: () -> Void

  @State private var isDragging = false
  @State private var continuousValue: Double = 0
  @State private var lastTranslationX: CGFloat = 0

  private var fraction: CGFloat {
    let span = range.upperBound - range.lowerBound
    guard span > 0 else { return 0 }
    return CGFloat(min(1, max(0, (value - range.lowerBound) / span)))
  }

  private func applyIncrementalDrag(dx: CGFloat, trackWidth: CGFloat) {
    let deltaX = dx - lastTranslationX
    lastTranslationX = dx
    let next = SliderGestureMath.relativeValue(
      startValue: continuousValue, translationX: deltaX, trackWidth: trackWidth, range: range)
    continuousValue = next
    onChanged(next)
  }

  var body: some View {
    GeometryReader { geo in
      let w = max(1, geo.size.width)
      let thumbDiameter: CGFloat = isDragging ? 18 : 14
      let thumbX = min(max(0, w * fraction - thumbDiameter * 0.5), max(0, w - thumbDiameter))
      let trackContent = ZStack(alignment: .leading) {
        Capsule()
          .fill(LuminousPalette.pillMuted(scheme))
          .frame(height: 6)

        Capsule()
          .fill(
            dimmed
              ? AnyShapeStyle(LuminousPalette.inkMuted(scheme).opacity(0.4))
              : AnyShapeStyle(LuminousPalette.playGradient)
          )
          .frame(width: max(6, w * fraction), height: 6)
          .shadow(
            color: dimmed ? .clear : LuminousPalette.coral.opacity(isDragging ? 0.65 : 0.42),
            radius: isDragging ? 8 : 6, y: 0)

        Circle()
          .fill(Color.white)
          .overlay {
            Circle()
              .strokeBorder(
                dimmed ? LuminousPalette.inkMuted(scheme) : LuminousPalette.coral,
                lineWidth: isDragging ? 2.6 : 2.2)
          }
          .frame(width: thumbDiameter, height: thumbDiameter)
          .shadow(
            color: (isDragging ? LuminousPalette.coral : Color.black).opacity(
              isDragging ? 0.35 : 0.22),
            radius: isDragging ? 6 : 4, y: 1
          )
          .offset(x: thumbX)
          .animation(.spring(response: 0.18, dampingFraction: 0.78), value: isDragging)
      }
      .frame(height: 28)
      .contentShape(Rectangle())

      if #available(iOS 18.0, *) {
        trackContent
          .gesture(
            HorizontalSliderPanGesture(
              onBegan: {
                continuousValue = value
                lastTranslationX = 0
                isDragging = true
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
              },
              onChanged: { dx in
                applyIncrementalDrag(dx: dx, trackWidth: w)
              },
              onEnded: {
                isDragging = false
                onEnded()
              }
            )
          )
      } else {
        trackContent
          .simultaneousGesture(
            DragGesture(minimumDistance: 10)
              .onChanged { v in
                let dx = v.translation.width
                let dy = v.translation.height
                if !isDragging {
                  guard SliderGestureMath.isHorizontalDominant(dx: dx, dy: dy) else { return }
                  continuousValue = value
                  lastTranslationX = dx
                  isDragging = true
                }
                applyIncrementalDrag(dx: dx, trackWidth: w)
              }
              .onEnded { _ in
                guard isDragging else { return }
                isDragging = false
                onEnded()
              }
          )
      }
    }
    .frame(height: 28)
    .onDisappear { isDragging = false }
    .accessibilityRepresentation {
      Slider(
        value: Binding(
          get: { value },
          set: {
            onChanged($0)
            onEnded()
          }),
        in: range)
    }
  }
}

/// Semitone (-6…+6) + fine cents (-50…+50) pitch shift.
struct PitchShiftInlinePanel: View {
  @EnvironmentObject var playback: PlaybackController
  @Environment(\.colorScheme) private var scheme
  @Environment(\.appLanguage) private var lang

  private var pitch: Double { playback.practiceState.preset.pitchSemitones }
  private var split: (st: Int, cents: Int) { PitchFormat.split(pitch) }

  var body: some View {
    InlinePanelCard {
      HStack {
        Text(L10n.t(.practicePitchTitle, language: lang))
          .font(.caption.weight(.bold))
          .foregroundStyle(LuminousPalette.inkSecondary(scheme))
        Spacer()
        Text(L10n.f(.practicePitchReadout, language: lang, split.st, split.cents))
          .font(.caption.weight(.semibold).monospacedDigit())
          .foregroundStyle(LuminousPalette.accentText(scheme))
      }

      HStack(spacing: 8) {
        deckPillButton(L10n.t(.practicePitchDown1, language: lang), disabled: split.st <= -6) {
          set(st: split.st - 1, cents: split.cents)
        }
        deckPillButton(
          L10n.t(
            abs(pitch) < 0.001 ? .practicePitchOriginal : .practicePitchResetOriginal,
            language: lang),
          active: abs(pitch) > 0.001,
          expand: true
        ) {
          playback.practice.resetPitch()
        }
        deckPillButton(L10n.t(.practicePitchUp1, language: lang), disabled: split.st >= 6) {
          set(st: split.st + 1, cents: split.cents)
        }
      }

      HStack(spacing: 8) {
        deckPillButton("-5c", compact: true) { set(st: split.st, cents: split.cents - 5) }
        LuminousGradientSlider(
          value: Double(split.cents),
          range: -50...50,
          onChanged: { set(st: split.st, cents: Int($0.rounded())) },
          onEnded: {})
        deckPillButton("+5c", compact: true) { set(st: split.st, cents: split.cents + 5) }
      }
    }
  }

  private func deckPillButton(
    _ title: String, active: Bool = false, expand: Bool = false, compact: Bool = false,
    disabled: Bool = false, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Text(title)
        .font((compact ? Font.caption2 : Font.caption).weight(.semibold).monospacedDigit())
        .foregroundStyle(
          active ? LuminousPalette.accentText(scheme) : LuminousPalette.inkPrimary(scheme)
        )
        .padding(.horizontal, compact ? 9 : 12)
        .frame(maxWidth: expand ? .infinity : nil)
        .frame(height: compact ? 30 : 34)
        .background {
          RoundedRectangle(cornerRadius: 11, style: .continuous)
            .fill(
              active
                ? LuminousPalette.coral.opacity(scheme == .dark ? 0.22 : 0.14)
                : LuminousPalette.pillMuted(scheme))
        }
        .overlay {
          RoundedRectangle(cornerRadius: 11, style: .continuous)
            .strokeBorder(
              active ? LuminousPalette.coral.opacity(0.36) : LuminousPalette.glassBorder(scheme),
              lineWidth: 0.75)
        }
    }
    .buttonStyle(.plain)
    .disabled(disabled)
    .opacity(disabled ? 0.42 : 1)
  }

  private func set(st: Int, cents: Int) {
    let s = min(max(st, -6), 6)
    let c = min(max(cents, -50), 50)
    playback.practice.setPitch(Double(s) + Double(c) / 100)
  }
}

/// AI 5-stem separation (HTDemucs 6s) and live mixer.
struct StemMixerInlinePanel: View {
  @EnvironmentObject var playback: PlaybackController
  @Environment(\.colorScheme) private var scheme
  @Environment(\.appLanguage) private var lang
  @Binding var panel: DeckPanel

  var body: some View {
    InlinePanelCard {
      HStack(spacing: 8) {
        HStack(spacing: 6) {
          Circle()
            .fill(LuminousPalette.coral)
            .frame(width: 7, height: 7)
            .shadow(color: LuminousPalette.coral.opacity(0.65), radius: 4)
          Text(L10n.t(.practiceStemsTitle, language: lang))
            .font(.caption.weight(.bold))
            .foregroundStyle(LuminousPalette.inkSecondary(scheme))
            .lineLimit(1)
        }
        Spacer(minLength: 4)
        if !playback.stemMix.isUnity {
          Button(L10n.t(.reset, language: lang)) { playback.resetStemMix() }
            .font(.caption2.weight(.bold))
            .foregroundStyle(LuminousPalette.accentText(scheme))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Capsule().fill(LuminousPalette.coral.opacity(0.16)))
            .buttonStyle(.plain)
        }
        Button(L10n.t(.close, language: lang)) { panel = .none }
          .font(.caption2.weight(.semibold))
          .foregroundStyle(LuminousPalette.inkSecondary(scheme))
          .padding(.horizontal, 10)
          .padding(.vertical, 4)
          .background(Capsule().fill(LuminousPalette.pillMuted(scheme)))
          .buttonStyle(.plain)
      }
      content
    }
  }

  @ViewBuilder
  private var content: some View {
    if playback.currentTrackSupportsAudioPractice {
      stemContent
    } else {
      // Silent video (or an audio track the engine cannot open): explain instead of offering a
      // separation that cannot be mixed.
      Label(L10n.t(.practiceVideoAudioUnavailable, language: lang), systemImage: "speaker.slash")
        .font(.caption)
        .foregroundStyle(LuminousPalette.inkSecondary(scheme))
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  @ViewBuilder
  private var stemContent: some View {
    switch playback.stemStatus {
    case .downloadingModel(let p):
      progressBlock(
        label: L10n.f(.practiceStemsDownloading, language: lang, Int(p * 100)), value: Double(p))
    case .checkingModel:
      progressBlock(label: L10n.t(.practiceStemsCheckingModel, language: lang), value: nil)
    case .decodingAudio:
      progressBlock(label: L10n.t(.practiceStemsDecodingAudio, language: lang), value: nil)
    case .runningInference(let i, let n, let p):
      progressBlock(
        label: L10n.f(.practiceStemsRunningInference, language: lang, i, n), value: Double(p))
    case .failed(let message):
      VStack(alignment: .leading, spacing: 8) {
        Label(message, systemImage: "exclamationmark.triangle")
          .font(.caption).foregroundStyle(LuminousPalette.crimson)
        Button {
          if playback.isStemModelReady {
            playback.startStemSeparation()
          } else {
            playback.downloadStemModel(thenSeparate: true)
          }
        } label: {
          Label(L10n.t(.practiceStemsRetry, language: lang), systemImage: "arrow.clockwise")
            .font(.caption.weight(.bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Capsule().fill(LuminousPalette.playGradient))
        }
        .buttonStyle(.plain)
      }
    case .idle, .ready:
      if playback.stemsReady {
        mixer
      } else if !playback.isStemModelReady {
        VStack(alignment: .leading, spacing: 8) {
          Text(L10n.t(.practiceStemsNeedModelTitle, language: lang))
            .font(.caption.weight(.semibold))
            .foregroundStyle(LuminousPalette.inkPrimary(scheme))
          Text(L10n.t(.practiceStemsNeedModelBody, language: lang))
            .font(.caption2)
            .foregroundStyle(LuminousPalette.inkMuted(scheme))
          HStack(spacing: 8) {
            Button {
              playback.downloadStemModel(thenSeparate: true)
            } label: {
              Text(L10n.t(.practiceStemsDownloadAndSeparate, language: lang))
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Capsule().fill(LuminousPalette.playGradient))
            }
            .buttonStyle(.plain)

            Button {
              playback.downloadStemModel(thenSeparate: false)
            } label: {
              Text(L10n.t(.practiceStemsDownloadOnly, language: lang))
                .font(.caption.weight(.semibold))
                .foregroundStyle(LuminousPalette.inkPrimary(scheme))
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Capsule().fill(LuminousPalette.pillMuted(scheme)))
            }
            .buttonStyle(.plain)
          }
        }
      } else {
        VStack(alignment: .leading, spacing: 8) {
          Label(
            L10n.t(.practiceStemsModelReadyTitle, language: lang),
            systemImage: "checkmark.seal.fill"
          )
            .font(.caption.weight(.bold))
            .foregroundStyle(LuminousPalette.accentText(scheme))
          Text(L10n.t(.practiceStemsModelReadyBody, language: lang))
            .font(.caption2)
            .foregroundStyle(LuminousPalette.inkMuted(scheme))
          Button {
            playback.startStemSeparation()
          } label: {
            Label(L10n.t(.practiceStemsStart, language: lang), systemImage: "wand.and.stars")
              .font(.caption.weight(.bold))
              .foregroundStyle(.white)
              .padding(.horizontal, 14)
              .padding(.vertical, 8)
              .background(Capsule().fill(LuminousPalette.playGradient))
          }
          .buttonStyle(.plain)
        }
      }
    }
  }

  private func progressBlock(label: String, value: Double?) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        ProgressView().controlSize(.small).tint(LuminousPalette.coral)
        Text(label)
          .font(.caption.monospacedDigit())
          .foregroundStyle(LuminousPalette.inkPrimary(scheme))
        Spacer()
        Button(L10n.t(.cancel, language: lang)) { playback.cancelStemSeparation() }
          .font(.caption2.weight(.semibold))
          .foregroundStyle(LuminousPalette.inkSecondary(scheme))
          .padding(.horizontal, 10)
          .padding(.vertical, 4)
          .background(Capsule().fill(LuminousPalette.pillMuted(scheme)))
          .buttonStyle(.plain)
      }
      if let value {
        ProgressView(value: min(max(value, 0), 1))
          .tint(LuminousPalette.coral)
      } else {
        ProgressView().progressViewStyle(.linear).tint(LuminousPalette.coral)
      }
    }
  }

  private var mixer: some View {
    VStack(spacing: 5) {
      ForEach(StemType.allCases, id: \.self) { stem in
        StemRow(stem: stem)
      }
    }
  }
}

/// One stem row: label · custom fluid glowing 0–150% slider · monospaced % · M (crimson) · S
/// (amber).
private struct StemRow: View {
  @EnvironmentObject var playback: PlaybackController
  @Environment(\.colorScheme) private var scheme
  @Environment(\.appLanguage) private var lang
  let stem: StemType

  private var mix: StemMixConfig { playback.stemMix }
  private var muted: Bool { mix.mutedStems.contains(stem) }
  private var soloed: Bool { mix.soloStem == stem }
  private var silent: Bool { mix.effectiveGain(for: stem) == 0 }

  var body: some View {
    let stemLabel = stem.label(in: lang)
    HStack(spacing: 7) {
      Text(stemLabel)
        .font(.caption.weight(.bold))
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .frame(width: 52, alignment: .leading)
        .foregroundStyle(LuminousPalette.inkPrimary(scheme))

      LuminousGradientSlider(
        value: Double(mix.gain(for: stem)),
        range: 0...1.5,
        dimmed: silent,
        onChanged: { v in
          var m = playback.stemMix
          m.setGain(Float(v), for: stem)
          playback.updateStemMix(m, immediate: false)
        },
        onEnded: {
          playback.updateStemMix(playback.stemMix, immediate: true)
        }
      )

      Text("\(Int((mix.gain(for: stem) * 100).rounded()))%")
        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
        .foregroundStyle(LuminousPalette.inkSecondary(scheme))
        .frame(width: 36, alignment: .trailing)

      msPill("M", active: muted, color: LuminousPalette.crimson) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        var m = playback.stemMix
        m.toggleMute(stem)
        playback.updateStemMix(m)
      }
      .accessibilityLabel(
        L10n.f(muted ? .stemUnmuteAccessibility : .stemMuteAccessibility, language: lang, stemLabel)
      )

      msPill("S", active: soloed, color: LuminousPalette.gold) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        var m = playback.stemMix
        m.toggleSolo(stem)
        playback.updateStemMix(m)
      }
      .accessibilityLabel(
        L10n.f(
          soloed ? .stemUnsoloAccessibility : .stemSoloAccessibility, language: lang, stemLabel)
      )
    }
    .opacity(silent ? 0.44 : 1.0)
    .animation(.easeOut(duration: 0.16), value: silent)
  }

  private func msPill(_ t: String, active: Bool, color: Color, action: @escaping () -> Void)
    -> some View
  {
    Button(action: action) {
      Text(t)
        .font(.system(size: 10.5, weight: .heavy))
        .frame(width: 26, height: 24)
        .background {
          RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(active ? color : LuminousPalette.pillMuted(scheme))
        }
        .foregroundStyle(active ? Color.white : LuminousPalette.inkMuted(scheme))
        .shadow(color: active ? color.opacity(0.38) : .clear, radius: 6, y: 2)
    }
    .buttonStyle(.plain)
  }
}

/// BPM: -, +, Tap, Auto, Bar Snap, Align Beat 1 + downbeat fix row.
struct BpmQuickBar: View {
  @EnvironmentObject var model: AppModel
  @EnvironmentObject var playback: PlaybackController
  @Environment(\.colorScheme) private var scheme
  @Environment(\.appLanguage) private var lang
  let track: Track
  @State private var tap = TapTempo()
  @State private var tapTick = 0

  private var preset: PracticePreset { playback.practiceState.preset }
  private var downbeat: Int64 { preset.downbeatOffsetMs ?? 0 }

  var body: some View {
    InlinePanelCard {
      HStack {
        Text(header)
          .font(.caption.weight(.bold).monospacedDigit())
          .foregroundStyle(LuminousPalette.inkSecondary(scheme))
        Spacer()
        if model.bpmInProgress.contains(track.id) {
          ProgressView().controlSize(.small).tint(LuminousPalette.coral)
        }
      }

      HStack(spacing: 6) {
        bpmPill(
          systemImage: "minus", disabled: track.bpm == nil,
          label: L10n.t(.practiceBpmMinus1Accessibility, language: lang)
        ) { adjust(-1) }
        bpmPill(
          systemImage: "plus", disabled: track.bpm == nil,
          label: L10n.t(.practiceBpmPlus1Accessibility, language: lang)
        ) { adjust(1) }
        bpmPill(
          title: tap.bpm.map { L10n.f(.practiceBpmTapValue, language: lang, $0) }
            ?? L10n.t(.practiceBpmTap, language: lang)
        ) {
          tapTick += 1
          if let bpm = tap.tap(at: ProcessInfo.processInfo.systemUptime), tap.taps.count >= 4 {
            model.setBPM(track, bpm: bpm, source: .tapped)
          }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: tapTick)

        bpmPill(
          title: L10n.t(.practiceBpmAuto, language: lang),
          disabled: model.bpmInProgress.contains(track.id)
        ) {
          Task { await model.detectBPM(track) }
        }
      }

      HStack(spacing: 8) {
        Button {
          guard let bpm = track.bpm else { return }
          playback.setDownbeatOffset(
            PracticeMath.alignDownbeat(toMs: playback.positionMs, bpm: bpm))
        } label: {
          Text(L10n.t(.practiceBpmAlignDownbeat, language: lang))
            .font(.caption.weight(.bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Capsule().fill(LuminousPalette.playGradient))
        }
        .buttonStyle(.plain)
        .disabled(track.bpm == nil)
        .opacity(track.bpm == nil ? 0.42 : 1)

        Text(L10n.t(.practiceBpmAlignHint, language: lang))
          .font(.caption2)
          .foregroundStyle(LuminousPalette.inkMuted(scheme))
          .lineLimit(2)
      }

      DownbeatFixRow(track: track)
    }
  }

  private func bpmPill(
    title: String? = nil,
    systemImage: String? = nil,
    active: Bool = false,
    disabled: Bool = false,
    label: String? = nil,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Group {
        if let systemImage {
          Image(systemName: systemImage).font(.caption.weight(.bold))
        } else if let title {
          Text(title)
            .font(.caption.weight(.semibold).monospacedDigit())
            .lineLimit(1)
            .minimumScaleFactor(0.75)
        }
      }
      .foregroundStyle(
        active ? LuminousPalette.accentText(scheme) : LuminousPalette.inkPrimary(scheme)
      )
      .padding(.horizontal, systemImage != nil ? 10 : 10)
      .frame(height: 32)
      .background {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .fill(
            active
              ? LuminousPalette.coral.opacity(scheme == .dark ? 0.22 : 0.16)
              : LuminousPalette.pillMuted(scheme))
      }
      .overlay {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .strokeBorder(
            active ? LuminousPalette.coral.opacity(0.38) : LuminousPalette.glassBorder(scheme),
            lineWidth: 0.75)
      }
    }
    .buttonStyle(.plain)
    .disabled(disabled)
    .opacity(disabled ? 0.42 : 1)
    .accessibilityLabel(label ?? title ?? "")
  }

  private var header: String {
    guard let bpm = track.bpm else { return L10n.t(.practiceBpmUnknownHeader, language: lang) }
    var s = String(format: "%.1f BPM", bpm)
    if abs(preset.speed - 1) > 0.001 { s += String(format: " → %.0f", bpm * preset.speed) }
    s += L10n.f(.practiceBpmDownbeatSuffix, language: lang, DeckFormat.ab(downbeat))
    return s
  }

  private func adjust(_ d: Double) {
    guard let bpm = track.bpm else { return }
    model.setBPM(track, bpm: (bpm + d).rounded(), source: .manual)
  }
}

/// Downbeat nudge controls: -1 beat / +1 beat / ±2 beats / -10ms / +10ms.
struct DownbeatFixRow: View {
  @EnvironmentObject var playback: PlaybackController
  @Environment(\.colorScheme) private var scheme
  @Environment(\.appLanguage) private var lang
  let track: Track

  private var downbeat: Int64 { playback.practiceState.preset.downbeatOffsetMs ?? 0 }

  var body: some View {
    HStack(spacing: 5) {
      Text(L10n.t(.practiceDownbeatLabel, language: lang))
        .font(.caption2.weight(.semibold))
        .foregroundStyle(LuminousPalette.inkMuted(scheme))
      fix(L10n.t(.practiceDownbeatMinus1Beat, language: lang)) { beats(-1) }
      fix(L10n.t(.practiceDownbeatPlus1Beat, language: lang)) { beats(1) }
      fix(L10n.t(.practiceDownbeatHalfBar, language: lang)) { beats(2) }
      fix("-10ms") { millis(-10) }
      fix("+10ms") { millis(10) }
    }
    .disabled(track.bpm == nil)
    .opacity(track.bpm == nil ? 0.42 : 1)
  }

  private func fix(_ t: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Text(t)
        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .foregroundStyle(LuminousPalette.inkPrimary(scheme))
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background {
          RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(LuminousPalette.pillMuted(scheme))
        }
    }
    .buttonStyle(.plain)
  }

  private func beats(_ n: Int) {
    guard let bpm = track.bpm else { return }
    playback.setDownbeatOffset(PracticeMath.nudgeDownbeat(offsetMs: downbeat, beats: n, bpm: bpm))
  }

  private func millis(_ d: Int64) {
    guard let bpm = track.bpm else { return }
    playback.setDownbeatOffset(PracticeMath.nudgeDownbeat(offsetMs: downbeat, deltaMs: d, bpm: bpm))
  }
}

// MARK: - Live Guitar Preset Strip & Quick Inline Panel in Practice Mode

/// Compact 40pt live guitar strip inside Practice Mode: `[● 吉他]  [Active Preset Name ▾]  [5.4ms]`
struct PracticeToneStrip: View {
  @EnvironmentObject var guitar: GuitarRigController
  @Environment(\.colorScheme) private var scheme
  @Environment(\.appLanguage) private var lang
  @Binding var panel: DeckPanel

  var body: some View {
    let activePanel = panel == .tone
    HStack(spacing: 7) {
      // 1-tap Live Guitar Monitoring toggle
      Button {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        guitar.toggleLiveMonitor()
      } label: {
        HStack(spacing: 5) {
          Circle()
            .fill(
              guitar.liveMonitorEnabled
                ? Color.white
                : (guitar.feedbackSafetyBlocked
                  ? LuminousPalette.crimson : LuminousPalette.inkMuted(scheme))
            )
            .frame(width: 6.5, height: 6.5)
          AmpCabinetVectorIcon(size: 13.5, lineWidth: 1.75)
          Text(
            L10n.t(
              guitar.liveMonitorEnabled ? .tonePracticeGuitarOn : .tonePracticeGuitarOff,
              language: lang)
          )
          .font(.system(size: 11, weight: .bold))
          .lineLimit(1)
        }
        .foregroundStyle(
          guitar.liveMonitorEnabled ? Color.white : LuminousPalette.inkPrimary(scheme)
        )
        .padding(.horizontal, 10)
        .frame(height: 36)
        .background {
          if guitar.liveMonitorEnabled {
            Capsule().fill(
              LinearGradient(
                colors: [
                  LuminousPalette.emerald,
                  Color(red: 0.02, green: 0.59, blue: 0.41),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing))
          } else {
            Capsule().fill(LuminousPalette.glassFill(scheme, strong: true))
          }
        }
        .overlay {
          Capsule().strokeBorder(
            guitar.liveMonitorEnabled
              ? Color.white.opacity(0.28) : LuminousPalette.glassBorder(scheme),
            lineWidth: 1)
        }
      }
      .buttonStyle(.plain)

      // Preset picker / inline panel toggle
      Button {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        panel = activePanel ? .none : .tone
      } label: {
        HStack(spacing: 6) {
          if let sec = guitar.activeArrangementSection {
            Text(sec.label)
              .font(.system(size: 9.5, weight: .bold))
              .foregroundStyle(Color.white)
              .padding(.horizontal, 6)
              .padding(.vertical, 2)
              .background(Capsule().fill(LuminousPalette.coral))
              .lineLimit(1)
          } else if guitar.isActivePresetBoundToCurrentTrack {
            Image(systemName: "pin.fill")
              .font(.system(size: 9.5, weight: .bold))
              .foregroundStyle(LuminousPalette.accentText(scheme))
          }
          Text(guitar.editingPreset.name)
            .font(.system(size: 11.5, weight: .bold))
            .foregroundStyle(
              activePanel ? LuminousPalette.accentText(scheme) : LuminousPalette.inkPrimary(scheme)
            )
            .lineLimit(1)
          Spacer(minLength: 2)
          if guitar.liveMonitorEnabled && guitar.routeSummary.roundTripLatencyMs > 0.1 {
            Text(String(format: "%.1fms", guitar.routeSummary.roundTripLatencyMs))
              .font(.system(size: 9.5, weight: .bold, design: .monospaced))
              .foregroundStyle(LuminousPalette.emerald)
          }
          Image(systemName: activePanel ? "chevron.up" : "chevron.down")
            .font(.system(size: 10.5, weight: .bold))
            .foregroundStyle(LuminousPalette.inkMuted(scheme))
        }
        .padding(.horizontal, 11)
        .frame(maxWidth: .infinity)
        .frame(height: 36)
        .background {
          Capsule().fill(
            activePanel
              ? LuminousPalette.coral.opacity(scheme == .dark ? 0.22 : 0.14)
              : LuminousPalette.glassFill(scheme, strong: true))
        }
        .overlay {
          Capsule().strokeBorder(
            activePanel ? LuminousPalette.coral.opacity(0.45) : LuminousPalette.glassBorder(scheme),
            lineWidth: 1)
        }
      }
      .buttonStyle(.plain)
    }
  }
}

/// Expandable inline guitar preset selector (tap name to pick), song section timeline & mix card.
struct ToneQuickInlinePanel: View {
  @EnvironmentObject var model: AppModel
  @EnvironmentObject var guitar: GuitarRigController
  @EnvironmentObject var modals: LuminousModalPresenter
  @Environment(\.colorScheme) private var scheme
  @Environment(\.appLanguage) private var lang
  let track: Track
  @Binding var panel: DeckPanel

  @State private var showPresetPicker = false
  @State private var pickingToneForSection: SongToneSection?
  @State private var showArrangementImporter = false
  @State private var shareFileItem: ShareFileItem?

  var body: some View {
    let isBuiltIn = guitar.editingPreset.isBuiltIn
    InlinePanelCard {
      HStack(spacing: 8) {
        Button {
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          showPresetPicker = true
        } label: {
          HStack(spacing: 5) {
            Circle()
              .fill(guitar.liveMonitorEnabled ? LuminousPalette.emerald : LuminousPalette.coral)
              .frame(width: 7, height: 7)
            Text(guitar.editingPreset.name)
              .font(.caption.weight(.bold))
              .foregroundStyle(LuminousPalette.inkPrimary(scheme))
              .lineLimit(1)
            Text(
              L10n.t(
                isBuiltIn ? .tonePresetBuiltInBadge : .tonePresetCustomBadge,
                language: lang)
            )
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(
              isBuiltIn ? LuminousPalette.inkSecondary(scheme) : LuminousPalette.violet
            )
            .padding(.horizontal, 5.5)
            .padding(.vertical, 1.5)
            .background {
              Capsule().fill(
                isBuiltIn
                  ? LuminousPalette.glassBorder(scheme).opacity(0.65)
                  : LuminousPalette.violet.opacity(scheme == .dark ? 0.22 : 0.14))
            }
            Image(systemName: "chevron.down")
              .font(.system(size: 9, weight: .bold))
              .foregroundStyle(LuminousPalette.inkMuted(scheme))
          }
          .padding(.horizontal, 9)
          .padding(.vertical, 5)
          .background(Capsule().fill(LuminousPalette.pillMuted(scheme)))
          .overlay {
            Capsule().strokeBorder(LuminousPalette.glassBorder(scheme), lineWidth: 0.75)
          }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.t(.tonePresetPickerTitle, language: lang))

        Spacer()
        Button {
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          model.openToneTabRequest += 1
        } label: {
          HStack(spacing: 4) {
            Text(L10n.t(.tonePracticeOpenStudio, language: lang))
            Image(systemName: "arrow.right")
              .font(.system(size: 9.5, weight: .bold))
          }
          .font(.caption2.weight(.bold))
          .foregroundStyle(LuminousPalette.accentText(scheme))
          .padding(.horizontal, 10)
          .padding(.vertical, 5)
          .background(Capsule().fill(LuminousPalette.coral.opacity(0.16)))
        }
        .buttonStyle(.plain)
      }

      if guitar.hasUnsavedChanges {
        let isBuiltIn = guitar.editingPreset.isBuiltIn
        HStack(spacing: 6) {
          Circle()
            .fill(LuminousPalette.coral)
            .frame(width: 6, height: 6)
          Text(
            L10n.t(
              isBuiltIn ? .tonePresetBuiltInUnsaved : .tonePresetUnsaved,
              language: lang)
          )
          .font(.caption2.weight(.semibold))
          .foregroundStyle(LuminousPalette.accentText(scheme))
          .lineLimit(1)
          Spacer(minLength: 4)
          Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            if guitar.revertUnsavedChanges() {
              model.banner = L10n.f(
                .tonePresetRevertedBanner, language: lang, guitar.editingPreset.name)
            }
          } label: {
            HStack(spacing: 3) {
              Image(systemName: "arrow.uturn.backward")
                .font(.system(size: 9.5, weight: .bold))
              Text(L10n.t(.tonePresetRevertShort, language: lang))
                .font(.caption2.weight(.bold))
            }
            .foregroundStyle(LuminousPalette.accentText(scheme))
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(
              Capsule().fill(LuminousPalette.coral.opacity(scheme == .dark ? 0.22 : 0.14)))
          }
          .buttonStyle(.plain)
          .accessibilityLabel(L10n.t(.tonePresetRevert, language: lang))

          if isBuiltIn {
            Button {
              UIImpactFeedbackGenerator(style: .medium).impactOccurred()
              let currentName = guitar.editingPreset.name
              modals.presentInput(
                LuminousInputConfig(
                  title: L10n.t(.tonePresetSaveAs, language: lang),
                  placeholder: L10n.t(.tonePresetSaveAsPlaceholder, language: lang),
                  initialText: currentName + " Custom",
                  confirmTitle: L10n.t(.save, language: lang)
                ) { name, _ in
                  let created = guitar.saveAsNewPreset(name: name)
                  model.banner = L10n.f(.tonePresetSavedBanner, language: lang, created.name)
                })
            } label: {
              Text(L10n.t(.tonePresetSaveAsShort, language: lang))
                .font(.caption2.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(Capsule().fill(LuminousPalette.playGradient))
            }
            .buttonStyle(.plain)
          } else {
            Button {
              UIImpactFeedbackGenerator(style: .medium).impactOccurred()
              if guitar.saveCurrentPreset() {
                model.banner = L10n.f(
                  .tonePresetSavedBanner, language: lang, guitar.editingPreset.name)
              }
            } label: {
              Text(L10n.t(.save, language: lang))
                .font(.caption2.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(Capsule().fill(LuminousPalette.playGradient))
            }
            .buttonStyle(.plain)
          }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background {
          RoundedRectangle(cornerRadius: 11, style: .continuous)
            .fill(LuminousPalette.coral.opacity(scheme == .dark ? 0.13 : 0.08))
        }
      }

      if guitar.feedbackSafetyBlocked {
        HStack(spacing: 7) {
          Image(systemName: "exclamationmark.triangle.fill")
            .foregroundStyle(LuminousPalette.crimson)
          Text(L10n.t(.toneFeedbackGuardMessage, language: lang))
            .font(.caption2)
            .foregroundStyle(LuminousPalette.crimson)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
          RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(LuminousPalette.crimson.opacity(0.12))
        }
      }

      let desc = guitar.editingPreset.description(in: lang)
      if !desc.isEmpty {
        Text(desc)
          .font(.caption2)
          .foregroundStyle(LuminousPalette.inkMuted(scheme))
          .lineLimit(2)
      }

      Divider().overlay(LuminousPalette.glassBorder(scheme))

      // Guitar vs Backing Balance
      VStack(spacing: 6) {
        mixRow(
          label: L10n.t(.tonePracticeGuitarLevel, language: lang),
          value: guitar.ioSettings.guitarMixLevel
        ) { v in
          guitar.updateIOSettings { $0.guitarMixLevel = Float(v) }
        }
        mixRow(
          label: L10n.t(.tonePracticeBackingLevel, language: lang),
          value: guitar.ioSettings.backingMixLevel
        ) { v in
          guitar.updateIOSettings { $0.backingMixLevel = Float(v) }
        }
      }

      // Bind active tone preset to this track
      Button {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let wasBound = guitar.isActivePresetBoundToCurrentTrack
        guitar.toggleBindPresetToCurrentTrack()
        model.banner =
          wasBound
          ? L10n.t(.tonePracticeUnboundBanner, language: lang)
          : L10n.f(.tonePracticeBoundBanner, language: lang, guitar.editingPreset.name)
      } label: {
        HStack(spacing: 8) {
          Image(systemName: guitar.isActivePresetBoundToCurrentTrack ? "pin.fill" : "pin")
            .font(.caption.weight(.bold))
            .foregroundStyle(
              guitar.isActivePresetBoundToCurrentTrack
                ? LuminousPalette.accentText(scheme) : LuminousPalette.inkMuted(scheme))
          Text(L10n.t(.tonePracticeBindTrack, language: lang))
            .font(.caption.weight(.semibold))
            .foregroundStyle(LuminousPalette.inkPrimary(scheme))
          Spacer()
          LuminousTogglePill(isOn: guitar.isActivePresetBoundToCurrentTrack)
        }
      }
      .buttonStyle(.plain)

      Divider().overlay(LuminousPalette.glassBorder(scheme))

      // Decoupled Song Tone Arrangement (section timeline referencing pure presets)
      songArrangementSection
    }
    .sheet(isPresented: $showPresetPicker) {
      TonePresetPickerSheet(initialIsCustom: !guitar.editingPreset.isBuiltIn)
        .environmentObject(model)
        .environmentObject(guitar)
        .environment(\.appLanguage, lang)
    }
    .sheet(item: $pickingToneForSection) { sec in
      let matched = sec.presetID.flatMap { id in guitar.presets.first { $0.id == id } }
      TonePresetPickerSheet(
        initialIsCustom: matched.map { !$0.isBuiltIn } ?? false,
        selectedPresetID: sec.presetID
      ) { preset in
        guitar.updateArrangementSectionPreset(id: sec.id, preset: preset)
      }
      .environmentObject(model)
      .environmentObject(guitar)
      .environment(\.appLanguage, lang)
    }
    .sheet(isPresented: $showArrangementImporter) {
      PlayToneInterchangePicker { url in
        Task {
          if let res = await guitar.importInterchangeFile(
            url: url, tracks: model.tracks, targetTrackID: track.id, forceTargetTrack: true,
            language: lang)
          {
            model.banner = res.banner
          }
        }
      }
    }
    .sheet(item: $shareFileItem) { item in
      ActivityShareSheet(items: [item.url])
    }
  }

  private var songArrangementSection: some View {
    let arr = guitar.currentTrackArrangement
    let sections = arr?.sections ?? []
    let autoOn = arr?.autoSwitchEnabled ?? false

    return VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 6) {
        Image(systemName: "timeline.selection")
          .font(.caption.weight(.bold))
          .foregroundStyle(LuminousPalette.accentText(scheme))
        Text(L10n.t(.toneArrangementTitle, language: lang))
          .font(.caption.weight(.bold))
          .foregroundStyle(LuminousPalette.inkSecondary(scheme))
        Spacer()
        Button {
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          guitar.toggleArrangementAutoSwitch()
        } label: {
          HStack(spacing: 4) {
            Text(L10n.t(.toneArrangementAutoSwitch, language: lang))
              .font(.caption2.weight(.bold))
              .foregroundStyle(
                autoOn ? LuminousPalette.accentText(scheme) : LuminousPalette.inkMuted(scheme))
            LuminousTogglePill(isOn: autoOn)
              .scaleEffect(0.82)
          }
        }
        .buttonStyle(.plain)
      }

      if sections.isEmpty {
        Text(L10n.t(.toneArrangementEmptyHint, language: lang))
          .font(.caption2)
          .foregroundStyle(LuminousPalette.inkMuted(scheme))
          .fixedSize(horizontal: false, vertical: true)
      } else {
        VStack(spacing: 5) {
          ForEach(sections) { sec in
            let isCurrent = guitar.activeArrangementSectionID == sec.id
            HStack(spacing: 6) {
              Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                guitar.jumpToArrangementSection(sec)
              } label: {
                HStack(spacing: 6) {
                  Circle()
                    .fill(isCurrent ? Color.white : LuminousPalette.coral)
                    .frame(width: 6, height: 6)
                  Text(sec.label)
                    .font(.caption.weight(.bold))
                    .lineLimit(1)
                  Text(
                    "\(DeckFormat.ab(sec.startMs))–\(sec.endMs > sec.startMs ? DeckFormat.ab(sec.endMs) : "∞")"
                  )
                  .font(.system(size: 10, weight: .semibold, design: .monospaced))
                  .opacity(isCurrent ? 0.92 : 0.72)
                  Spacer(minLength: 2)
                }
                .foregroundStyle(isCurrent ? Color.white : LuminousPalette.inkPrimary(scheme))
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background {
                  RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                      isCurrent
                        ? AnyShapeStyle(LuminousPalette.playGradient)
                        : AnyShapeStyle(LuminousPalette.pillMuted(scheme)))
                }
              }
              .buttonStyle(.plain)

              Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                pickingToneForSection = sec
              } label: {
                HStack(spacing: 3) {
                  Text(sec.presetName)
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
                  Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
                    .opacity(0.75)
                }
                .foregroundStyle(LuminousPalette.inkPrimary(scheme))
                .padding(.horizontal, 8)
                .frame(height: 30)
                .background {
                  RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(LuminousPalette.pillMuted(scheme))
                }
                .overlay {
                  RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(LuminousPalette.glassBorder(scheme), lineWidth: 0.75)
                }
              }
              .buttonStyle(.plain)
              .accessibilityLabel(L10n.t(.practiceSectionPickToneAction, language: lang))

              Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                guitar.deleteArrangementSection(id: sec.id)
              } label: {
                Image(systemName: "xmark")
                  .font(.system(size: 10, weight: .bold))
                  .foregroundStyle(LuminousPalette.inkMuted(scheme))
                  .frame(width: 26, height: 30)
                  .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                      .fill(LuminousPalette.pillMuted(scheme)))
              }
              .buttonStyle(.plain)
              .accessibilityLabel(L10n.t(.practiceSectionMergeDeleteAction, language: lang))
            }
            .contextMenu {
              Button {
                pickingToneForSection = sec
              } label: {
                Label(
                  L10n.t(.practiceSectionPickToneAction, language: lang),
                  systemImage: "slider.horizontal.3")
              }
              Button {
                modals.presentInput(
                  LuminousInputConfig(
                    title: L10n.t(.practiceSectionRenameAction, language: lang),
                    placeholder: L10n.t(.practiceSectionRenamePlaceholder, language: lang),
                    initialText: sec.label,
                    confirmTitle: L10n.t(.save, language: lang)
                  ) { text, _ in
                    guitar.renameArrangementSection(id: sec.id, to: text)
                  }
                )
              } label: {
                Label(L10n.t(.practiceSectionRenameAction, language: lang), systemImage: "pencil")
              }
              Button(role: .destructive) {
                guitar.deleteArrangementSection(id: sec.id)
              } label: {
                Label(
                  L10n.t(.practiceSectionMergeDeleteAction, language: lang), systemImage: "trash")
              }
            }
          }
        }
      }

      HStack(spacing: 6) {
        SplitSectionButton(track: track, clock: model.playback.clock, compact: false)

        Spacer(minLength: 2)

        Button {
          showArrangementImporter = true
        } label: {
          HStack(spacing: 4) {
            Image(systemName: "square.and.arrow.down")
              .font(.system(size: 10, weight: .semibold))
            Text(L10n.t(.toneArrangementImport, language: lang))
              .font(.caption2.weight(.semibold))
          }
          .foregroundStyle(LuminousPalette.inkPrimary(scheme))
          .padding(.horizontal, 9)
          .frame(height: 30)
          .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
              .fill(LuminousPalette.pillMuted(scheme)))
        }
        .buttonStyle(.plain)

        Button {
          if let url = guitar.exportCurrentArrangementFile() {
            shareFileItem = ShareFileItem(url: url)
          }
        } label: {
          HStack(spacing: 4) {
            Image(systemName: "square.and.arrow.up")
              .font(.system(size: 10, weight: .semibold))
            Text(L10n.t(.toneArrangementExport, language: lang))
              .font(.caption2.weight(.semibold))
          }
          .foregroundStyle(LuminousPalette.inkPrimary(scheme))
          .padding(.horizontal, 9)
          .frame(height: 30)
          .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
              .fill(LuminousPalette.pillMuted(scheme)))
        }
        .buttonStyle(.plain)
        .disabled(sections.isEmpty)
        .opacity(sections.isEmpty ? 0.42 : 1)
      }
    }
  }

  private func mixRow(label: String, value: Float, onChanged: @escaping (Double) -> Void)
    -> some View
  {
    HStack(spacing: 7) {
      Text(label)
        .font(.caption.weight(.bold))
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .frame(width: 58, alignment: .leading)
        .foregroundStyle(LuminousPalette.inkPrimary(scheme))

      LuminousGradientSlider(
        value: Double(value),
        range: 0.0...1.5,
        onChanged: onChanged,
        onEnded: {})

      Text("\(Int((value * 100).rounded()))%")
        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
        .foregroundStyle(LuminousPalette.inkSecondary(scheme))
        .frame(width: 36, alignment: .trailing)
    }
  }
}
