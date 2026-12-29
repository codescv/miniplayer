// Concept C: Luminous Glass / Editorial Fluid design system for MiniPlayer ("Play").
//
// Provides adaptive Light (Soft Cloud Mist #F2F4F8) & Dark (Deep Obsidian Slate #0E1117)
// palettes, #available(iOS 18.0, *) MeshGradient ambient backdrops, custom Fender 351 pick
// & minimalist guitar vector icons (strictly zero emojis), floating frosted-glass surfaces,
// bespoke LuminousSwipeRow + SwipeRowCoordinator, and animated Luminous Glass overlays
// replacing all stock system alerts and confirmationDialogs.

import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import UIKit

// MARK: - Palette & Tokens

public enum LuminousPalette {
  // Brand Accents — Warm Vermilion / Amber-Coral Pick
  public static let coral = Color(red: 0.984, green: 0.443, blue: 0.188)  // #FB7130
  public static let amber = Color(red: 0.976, green: 0.451, blue: 0.086)  // #F97316
  public static let warmPeachDark = Color(red: 0.992, green: 0.729, blue: 0.455)  // #FDBA74
  public static let gold = Color(red: 0.961, green: 0.620, blue: 0.043)  // #F59E0B
  public static let crimson = Color(red: 0.957, green: 0.247, blue: 0.369)  // #F43F5E
  public static let emerald = Color(red: 0.063, green: 0.725, blue: 0.506)  // #10B981
  public static let indigo = Color(red: 0.388, green: 0.400, blue: 0.945)  // #6366F1
  public static let violet = Color(red: 0.545, green: 0.361, blue: 0.965)  // #8B5CF6

  public static var playGradient: LinearGradient {
    LinearGradient(
      colors: [coral, amber],
      startPoint: .topLeading,
      endPoint: .bottomTrailing)
  }

  public static var crimsonGradient: LinearGradient {
    LinearGradient(
      colors: [
        Color(red: 0.98, green: 0.30, blue: 0.42), Color(red: 0.88, green: 0.14, blue: 0.28),
      ],
      startPoint: .topLeading,
      endPoint: .bottomTrailing)
  }

  public static func canvas(_ scheme: ColorScheme) -> Color {
    scheme == .dark
      ? Color(red: 0.055, green: 0.067, blue: 0.090)  // #0E1117
      : Color(red: 0.949, green: 0.957, blue: 0.973)  // #F2F4F8
  }

  public static func accentText(_ scheme: ColorScheme) -> Color {
    scheme == .dark ? warmPeachDark : coral
  }

  public static func inkPrimary(_ scheme: ColorScheme) -> Color {
    scheme == .dark
      ? Color(red: 0.973, green: 0.980, blue: 0.988)  // #F8FAFC
      : Color(red: 0.059, green: 0.090, blue: 0.165)  // #0F172A
  }

  public static func inkSecondary(_ scheme: ColorScheme) -> Color {
    scheme == .dark
      ? Color(red: 0.796, green: 0.835, blue: 0.882)  // #CBD5E1
      : Color(red: 0.278, green: 0.333, blue: 0.412)  // #475569
  }

  public static func inkMuted(_ scheme: ColorScheme) -> Color {
    scheme == .dark
      ? Color(red: 0.580, green: 0.639, blue: 0.722)  // #94A3B8
      : Color(red: 0.392, green: 0.455, blue: 0.545)  // #64748B
  }

  public static func glassFill(_ scheme: ColorScheme, strong: Bool = false) -> Color {
    if scheme == .dark {
      return Color(red: 0.110, green: 0.125, blue: 0.165).opacity(strong ? 0.84 : 0.66)
    }
    return Color.white.opacity(strong ? 0.86 : 0.74)
  }

  public static func dockFill(_ scheme: ColorScheme) -> Color {
    if scheme == .dark {
      return Color(red: 0.094, green: 0.110, blue: 0.149).opacity(0.82)
    }
    return Color.white.opacity(0.84)
  }

  public static func pillMuted(_ scheme: ColorScheme) -> Color {
    scheme == .dark
      ? Color.white.opacity(0.08)
      : Color(red: 0.059, green: 0.090, blue: 0.165).opacity(0.055)
  }

  public static func glassBorder(_ scheme: ColorScheme) -> Color {
    scheme == .dark
      ? Color.white.opacity(0.10)
      : Color(red: 0.059, green: 0.090, blue: 0.165).opacity(0.075)
  }

  public static func topSpecular(_ scheme: ColorScheme) -> Color {
    scheme == .dark ? Color.white.opacity(0.14) : Color.white.opacity(0.92)
  }

  public static func cardShadow(_ scheme: ColorScheme) -> Color {
    scheme == .dark
      ? Color.black.opacity(0.36)
      : Color(red: 0.059, green: 0.090, blue: 0.165).opacity(0.06)
  }
}

// MARK: - Ambient Chromatic Backdrop

public enum LuminousBackdropStyle: Equatable {
  case library
  case nowPlaying(Color?)
  case practice(Color?)
}

public struct LuminousBackdrop: View {
  @Environment(\.colorScheme) private var scheme
  public let style: LuminousBackdropStyle

  public init(style: LuminousBackdropStyle = .library) {
    self.style = style
  }

  public var body: some View {
    ZStack {
      LuminousPalette.canvas(scheme)
      if #available(iOS 18.0, *) {
        meshLayer
      } else {
        radialFallbackLayer
      }
    }
    // Flatten static ambient gradient into a single cached Metal texture so scrolling glass
    // surfaces never force per-frame MeshGradient + blendMode re-evaluation.
    .drawingGroup()
    .ignoresSafeArea()
  }

  @available(iOS 18.0, *)
  private var meshLayer: some View {
    let base = LuminousPalette.canvas(scheme)
    let isDark = scheme == .dark
    let (primaryGlow, secondaryGlow, bottomGlow) = glowColors
    return MeshGradient(
      width: 3,
      height: 3,
      points: [
        [0.0, 0.0], [0.5, 0.0], [1.0, 0.0],
        [0.0, 0.45], [0.52, 0.34], [1.0, 0.42],
        [0.0, 1.0], [0.5, 1.0], [1.0, 1.0],
      ],
      colors: [
        primaryGlow.opacity(isDark ? 0.34 : 0.18),
        primaryGlow.opacity(isDark ? 0.22 : 0.12),
        secondaryGlow.opacity(isDark ? 0.28 : 0.14),
        base,
        primaryGlow.opacity(isDark ? 0.16 : 0.09),
        base,
        base,
        bottomGlow.opacity(isDark ? 0.18 : 0.09),
        base,
      ]
    )
    .blendMode(isDark ? .screen : .normal)
    .opacity(isDark ? 0.92 : 0.88)
  }

  private var radialFallbackLayer: some View {
    let isDark = scheme == .dark
    let (primaryGlow, secondaryGlow, bottomGlow) = glowColors
    return GeometryReader { geo in
      ZStack {
        RadialGradient(
          colors: [primaryGlow.opacity(isDark ? 0.30 : 0.17), .clear],
          center: UnitPoint(x: 0.20, y: 0.06),
          startRadius: 10,
          endRadius: geo.size.width * 0.95)
        RadialGradient(
          colors: [secondaryGlow.opacity(isDark ? 0.24 : 0.13), .clear],
          center: UnitPoint(x: 0.88, y: 0.16),
          startRadius: 10,
          endRadius: geo.size.width * 0.85)
        RadialGradient(
          colors: [bottomGlow.opacity(isDark ? 0.16 : 0.09), .clear],
          center: UnitPoint(x: 0.50, y: 0.95),
          startRadius: 10,
          endRadius: geo.size.width * 0.85)
      }
    }
  }

  private var glowColors: (Color, Color, Color) {
    switch style {
    case .library:
      return (LuminousPalette.coral, LuminousPalette.violet, LuminousPalette.amber)
    case .nowPlaying(let tint):
      return (tint ?? LuminousPalette.coral, LuminousPalette.violet, LuminousPalette.indigo)
    case .practice(let tint):
      return (tint ?? LuminousPalette.coral, LuminousPalette.indigo, LuminousPalette.amber)
    }
  }
}

/// Extracts a soft chromatic accent color from album artwork off the main thread.
public enum ArtworkColorExtractor {
  public static func dominantColor(from image: UIImage) -> Color? {
    guard let cgImage = image.cgImage else { return nil }
    let w = 8
    let h = 8
    var pixels = [UInt8](repeating: 0, count: w * h * 4)
    let space = CGColorSpaceCreateDeviceRGB()
    let ok = pixels.withUnsafeMutableBytes { raw -> Bool in
      guard
        let ctx = CGContext(
          data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return false }
      ctx.interpolationQuality = .low
      ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
      return true
    }
    guard ok else { return nil }
    var bestR = 0.0
    var bestG = 0.0
    var bestB = 0.0
    var bestWeight = 0.0
    for i in 0..<(w * h) {
      let r = Double(pixels[i * 4]) / 255.0
      let g = Double(pixels[i * 4 + 1]) / 255.0
      let b = Double(pixels[i * 4 + 2]) / 255.0
      let maxC = max(r, max(g, b))
      let minC = min(r, min(g, b))
      let sat = maxC > 0 ? (maxC - minC) / maxC : 0
      let weight = 0.25 + sat * 2.0 + (maxC > 0.2 && maxC < 0.92 ? 0.5 : 0)
      bestR += r * weight
      bestG += g * weight
      bestB += b * weight
      bestWeight += weight
    }
    guard bestWeight > 0 else { return nil }
    return Color(red: bestR / bestWeight, green: bestG / bestWeight, blue: bestB / bestWeight)
  }
}

// MARK: - Custom Vector Icons (STRICT ZERO EMOJIS)

/// Authentic wide-shoulder Fender 351 guitar pick silhouette.
public struct FenderPickShape: Shape {
  public init() {}

  public func path(in rect: CGRect) -> Path {
    let sx = rect.width / 28.0
    let sy = rect.height / 28.0
    func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
      CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy)
    }
    var p = Path()
    p.move(to: pt(14.0, 2.5))
    p.addCurve(to: pt(4.2, 10.2), control1: pt(8.2, 2.5), control2: pt(4.2, 5.4))
    p.addCurve(to: pt(14.0, 25.5), control1: pt(4.2, 15.8), control2: pt(10.1, 24.5))
    p.addCurve(to: pt(23.8, 10.2), control1: pt(17.9, 24.5), control2: pt(23.8, 15.8))
    p.addCurve(to: pt(14.0, 2.5), control1: pt(23.8, 5.4), control2: pt(19.8, 2.5))
    p.closeSubpath()
    return p
  }
}

/// Crisp inner play triangle aligned optically inside the Fender 351 guitar pick.
public struct PickPlayTriangleShape: Shape {
  public init() {}

  public func path(in rect: CGRect) -> Path {
    let sx = rect.width / 28.0
    let sy = rect.height / 28.0
    var p = Path()
    p.move(to: CGPoint(x: rect.minX + 11.4 * sx, y: rect.minY + 9.4 * sy))
    p.addLine(to: CGPoint(x: rect.minX + 18.0 * sx, y: rect.minY + 13.4 * sy))
    p.addLine(to: CGPoint(x: rect.minX + 11.4 * sx, y: rect.minY + 17.4 * sy))
    p.closeSubpath()
    return p
  }
}

/// Brand mark: warm vermilion-amber Fender 351 pick with white play triangle.
public struct PlayBrandPickMark: View {
  public var size: CGFloat = 24
  public var showTriangle: Bool = true

  public init(size: CGFloat = 24, showTriangle: Bool = true) {
    self.size = size
    self.showTriangle = showTriangle
  }

  public var body: some View {
    ZStack {
      FenderPickShape()
        .fill(LuminousPalette.playGradient)
        .shadow(color: LuminousPalette.coral.opacity(0.32), radius: size * 0.25, y: size * 0.1)
      if showTriangle {
        PickPlayTriangleShape()
          .fill(Color.white)
      }
    }
    .frame(width: size, height: size)
    .accessibilityHidden(true)
  }
}

/// Custom minimalist acoustic guitar vector icon (zero emojis, matches Concept C SVG).
public struct GuitarVectorIcon: View {
  public var size: CGFloat = 18
  public var lineWidth: CGFloat = 1.85

  public init(size: CGFloat = 18, lineWidth: CGFloat = 1.85) {
    self.size = size
    self.lineWidth = lineWidth
  }

  public var body: some View {
    Canvas { ctx, canvasSize in
      let s = min(canvasSize.width, canvasSize.height) / 24.0
      let ox = (canvasSize.width - 24.0 * s) / 2.0
      let oy = (canvasSize.height - 24.0 * s) / 2.0
      func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: ox + x * s, y: oy + y * s)
      }
      let strokeStyle = StrokeStyle(
        lineWidth: max(1.1, lineWidth * s), lineCap: .round, lineJoin: .round)

      // Neck
      var neck = Path()
      neck.move(to: pt(19.5, 4.5))
      neck.addLine(to: pt(13.6, 10.4))
      ctx.stroke(neck, with: .foreground, style: strokeStyle)

      // Headstock diamond
      var head = Path()
      head.move(to: pt(18.2, 3.0))
      head.addLine(to: pt(21.0, 5.8))
      head.addLine(to: pt(19.4, 7.4))
      head.addLine(to: pt(16.6, 4.6))
      head.closeSubpath()
      ctx.stroke(head, with: .foreground, style: strokeStyle)

      // Acoustic body (organic guitar silhouette)
      var body = Path()
      body.move(to: pt(13.2, 10.8))
      body.addCurve(to: pt(12.8, 17.6), control1: pt(15.2, 12.8), control2: pt(14.8, 15.6))
      body.addCurve(to: pt(5.4, 18.6), control1: pt(10.8, 19.6), control2: pt(7.4, 20.6))
      body.addCurve(to: pt(6.4, 11.2), control1: pt(3.4, 16.6), control2: pt(4.4, 13.2))
      body.addCurve(to: pt(13.2, 10.8), control1: pt(8.4, 9.2), control2: pt(11.2, 8.8))
      ctx.stroke(body, with: .foreground, style: strokeStyle)

      // Soundhole dot
      let holeRect = CGRect(
        x: ox + (9.6 - 1.35) * s, y: oy + (14.4 - 1.35) * s, width: 2.7 * s, height: 2.7 * s)
      ctx.fill(Path(ellipseIn: holeRect), with: .foreground)
    }
    .frame(width: size, height: size)
    .accessibilityHidden(true)
  }
}

/// Custom minimalist guitar amp head & cabinet vector icon (zero emojis, matches Concept C SVG).
public struct AmpCabinetVectorIcon: View {
  public var size: CGFloat = 18
  public var lineWidth: CGFloat = 1.8

  public init(size: CGFloat = 18, lineWidth: CGFloat = 1.8) {
    self.size = size
    self.lineWidth = lineWidth
  }

  public var body: some View {
    Canvas { ctx, canvasSize in
      let s = min(canvasSize.width, canvasSize.height) / 24.0
      let ox = (canvasSize.width - 24.0 * s) / 2.0
      let oy = (canvasSize.height - 24.0 * s) / 2.0
      func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: ox + x * s, y: oy + y * s)
      }
      let stroke = StrokeStyle(
        lineWidth: max(1.1, lineWidth * s), lineCap: .round, lineJoin: .round)

      let frame = CGRect(x: ox + 3 * s, y: oy + 4.5 * s, width: 18 * s, height: 15 * s)
      ctx.stroke(Path(roundedRect: frame, cornerRadius: 3.2 * s), with: .foreground, style: stroke)

      var divider = Path()
      divider.move(to: pt(3.2, 9.8))
      divider.addLine(to: pt(20.8, 9.8))
      ctx.stroke(divider, with: .foreground, style: stroke)

      for kx in [7.2, 11.0, 14.8] as [CGFloat] {
        let r = CGRect(
          x: ox + (kx - 0.9) * s, y: oy + (7.2 - 0.9) * s, width: 1.8 * s, height: 1.8 * s)
        ctx.fill(Path(ellipseIn: r), with: .foreground)
      }

      let speaker = CGRect(x: ox + 9.2 * s, y: oy + 11.8 * s, width: 5.6 * s, height: 5.6 * s)
      ctx.stroke(Path(ellipseIn: speaker), with: .foreground, style: stroke)
    }
    .frame(width: size, height: size)
    .accessibilityHidden(true)
  }
}

/// Bespoke geometric editorial fallback artwork (concentric acoustic rings + warm harmonics).
public struct EditorialFallbackArtwork: View {
  public let seed: String
  public var size: CGFloat = 44
  public var isVideo: Bool = false

  public init(seed: String, size: CGFloat = 44, isVideo: Bool = false) {
    self.seed = seed
    self.size = size
    self.isVideo = isVideo
  }

  public static func paletteIndex(for seed: String) -> Int {
    var h: UInt64 = 14_695_981_039_346_656_037
    for b in seed.utf8 {
      h ^= UInt64(b)
      h = h &* 1_099_511_628_211
    }
    return Int(h % 5)
  }

  private var colors: [Color] {
    switch Self.paletteIndex(for: seed) {
    case 0:
      return [
        Color(red: 0.14, green: 0.08, blue: 0.22),
        Color(red: 0.44, green: 0.13, blue: 0.34),
        LuminousPalette.coral,
      ]
    case 1:
      return [
        Color(red: 0.10, green: 0.14, blue: 0.30),
        Color(red: 0.24, green: 0.24, blue: 0.62),
        Color(red: 0.38, green: 0.56, blue: 0.96),
      ]
    case 2:
      return [
        Color(red: 0.07, green: 0.22, blue: 0.24),
        Color(red: 0.09, green: 0.44, blue: 0.42),
        Color(red: 0.95, green: 0.55, blue: 0.22),
      ]
    case 3:
      return [
        Color(red: 0.26, green: 0.10, blue: 0.20),
        Color(red: 0.62, green: 0.14, blue: 0.34),
        Color(red: 0.96, green: 0.45, blue: 0.28),
      ]
    default:
      return [
        Color(red: 0.16, green: 0.11, blue: 0.18),
        Color(red: 0.48, green: 0.24, blue: 0.12),
        LuminousPalette.amber,
      ]
    }
  }

  public var body: some View {
    ZStack {
      LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
      RadialGradient(
        colors: [Color(red: 1.0, green: 0.94, blue: 0.56).opacity(0.65), .clear],
        center: UnitPoint(x: 0.66, y: 0.34),
        startRadius: 2,
        endRadius: size * 0.55)
      if size >= 80 {
        Canvas { ctx, s in
          let c = CGPoint(x: s.width / 2, y: s.height / 2)
          for (ratio, opacity) in [(0.37, 0.16), (0.28, 0.22), (0.17, 0.34)] {
            let r = s.width * ratio
            let rect = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
            ctx.stroke(Path(ellipseIn: rect), with: .color(.white.opacity(opacity)), lineWidth: 1.1)
          }
          for idx in 0..<3 {
            let dy = CGFloat(idx) * s.height * 0.045
            var line = Path()
            line.move(to: CGPoint(x: s.width * 0.08, y: s.height * 0.74 + dy))
            line.addLine(to: CGPoint(x: s.width * 0.92, y: s.height * 0.30 + dy))
            ctx.stroke(
              line, with: .color(.white.opacity(0.28 - Double(idx) * 0.06)), lineWidth: 0.9)
          }
        }
      } else {
        Circle()
          .stroke(Color.white.opacity(0.32), lineWidth: 1.2)
          .frame(width: size * 0.52, height: size * 0.52)
        if isVideo {
          Image(systemName: "play.fill")
            .font(.system(size: size * 0.26, weight: .semibold))
            .foregroundStyle(.white.opacity(0.92))
        } else {
          Circle()
            .fill(Color(red: 0.99, green: 0.90, blue: 0.54))
            .frame(width: max(5, size * 0.18), height: max(5, size * 0.18))
        }
      }
    }
    .frame(width: size, height: size)
  }
}

// MARK: - Frosted Glass Card & Surface Modifiers

public struct LuminousGlassCardModifier: ViewModifier {
  @Environment(\.colorScheme) private var scheme
  let cornerRadius: CGFloat
  let strong: Bool

  public func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    content
      .clipShape(shape)
      .background {
        ZStack {
          shape.fill(.ultraThinMaterial)
          // Attach shadow to the analytic solid-color rounded-rect shape rather than outside
          // `.clipShape` or on the Material layer so CoreAnimation never offscreen-renders the
          // card's entire child subtree during scrolling.
          shape
            .fill(LuminousPalette.glassFill(scheme, strong: strong))
            .shadow(
              color: LuminousPalette.cardShadow(scheme),
              radius: scheme == .dark ? 14 : 12,
              y: scheme == .dark ? 6 : 4)
        }
      }
      .overlay {
        shape
          .strokeBorder(
            LinearGradient(
              colors: [
                LuminousPalette.topSpecular(scheme),
                LuminousPalette.glassBorder(scheme),
                LuminousPalette.glassBorder(scheme).opacity(0.5),
              ],
              startPoint: .top,
              endPoint: .bottom),
            lineWidth: 1)
      }
  }
}

extension View {
  public func luminousCard(cornerRadius: CGFloat = 20, strong: Bool = false) -> some View {
    modifier(LuminousGlassCardModifier(cornerRadius: cornerRadius, strong: strong))
  }
}

/// Circular frosted glass icon button (Settings gear, Now Playing top bar, Tree/Flat toggle).
public struct LuminousGlassIconButton: View {
  @Environment(\.colorScheme) private var scheme
  let systemImage: String
  var size: CGFloat = 38
  var iconSize: CGFloat = 16
  var tint: Color? = nil
  var badgeText: String? = nil
  var accessibilityLabelText: String
  let action: () -> Void

  public init(
    systemImage: String,
    size: CGFloat = 38,
    iconSize: CGFloat = 16,
    tint: Color? = nil,
    badgeText: String? = nil,
    accessibilityLabel: String,
    action: @escaping () -> Void
  ) {
    self.systemImage = systemImage
    self.size = size
    self.iconSize = iconSize
    self.tint = tint
    self.badgeText = badgeText
    self.accessibilityLabelText = accessibilityLabel
    self.action = action
  }

  public var body: some View {
    Button(action: action) {
      HStack(spacing: 3) {
        Image(systemName: systemImage)
          .font(.system(size: iconSize, weight: .semibold))
        if let badgeText {
          Text(badgeText)
            .font(.caption2.weight(.bold).monospacedDigit())
        }
      }
      .foregroundStyle(tint ?? LuminousPalette.inkPrimary(scheme))
      .padding(.horizontal, badgeText == nil ? 0 : 8)
      .frame(minWidth: size, minHeight: size)
      .background {
        ZStack {
          Capsule().fill(.ultraThinMaterial)
          Capsule().fill(LuminousPalette.glassFill(scheme, strong: true))
        }
      }
      .overlay {
        Capsule()
          .strokeBorder(
            LinearGradient(
              colors: [LuminousPalette.topSpecular(scheme), LuminousPalette.glassBorder(scheme)],
              startPoint: .top, endPoint: .bottom),
            lineWidth: 1)
      }
      .shadow(color: LuminousPalette.cardShadow(scheme), radius: 8, y: 3)
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(accessibilityLabelText)
  }
}

// MARK: - Custom Editorial Top Bar (Never clips "Play" to "P..." on iOS 26)

public struct LuminousTopBar<Trailing: View>: View {
  @Environment(\.colorScheme) private var scheme
  let title: String
  let showBrandPick: Bool
  @ViewBuilder let trailing: Trailing

  public init(
    title: String,
    showBrandPick: Bool = false,
    @ViewBuilder trailing: () -> Trailing = { EmptyView() }
  ) {
    self.title = title
    self.showBrandPick = showBrandPick
    self.trailing = trailing()
  }

  public var body: some View {
    HStack(spacing: 10) {
      HStack(spacing: 9) {
        if showBrandPick {
          PlayBrandPickMark(size: 26)
        }
        Text(title)
          .font(.system(size: 30, weight: .bold, design: .rounded))
          .tracking(-0.6)
          .foregroundStyle(LuminousPalette.inkPrimary(scheme))
          .lineLimit(1)
          .fixedSize(horizontal: true, vertical: false)
      }
      Spacer(minLength: 8)
      trailing
    }
    .padding(.horizontal, 18)
    .padding(.top, 8)
    .padding(.bottom, 8)
  }
}

// MARK: - Floating Orange-Glass FAB

public struct LuminousFloatingFAB: View {
  let systemImage: String
  let accessibilityLabelText: String
  let action: () -> Void

  public init(
    systemImage: String,
    accessibilityLabel: String,
    action: @escaping () -> Void
  ) {
    self.systemImage = systemImage
    self.accessibilityLabelText = accessibilityLabel
    self.action = action
  }

  public var body: some View {
    Button(action: action) {
      Image(systemName: systemImage)
        .font(.system(size: 21, weight: .semibold))
        .foregroundStyle(.white)
        .frame(width: 54, height: 54)
        .background(Circle().fill(LuminousPalette.playGradient))
        .overlay {
          Circle()
            .strokeBorder(
              LinearGradient(
                colors: [Color.white.opacity(0.55), Color.white.opacity(0.08)],
                startPoint: .top, endPoint: .bottom),
              lineWidth: 1)
        }
        .shadow(color: LuminousPalette.coral.opacity(0.42), radius: 14, y: 6)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(accessibilityLabelText)
  }
}

// MARK: - Luminous Swipe Row & Coordinator (Zero ugly red List rectangles)

/// Pure gesture & offset math for `LuminousSwipeRow` (unit-tested in `LuminousInteractionTests`).
public enum SwipeGestureMath {
  /// Horizontal drag must decisively exceed vertical drag so vertical ScrollViews and horizontal
  /// TabView paging are never hijacked.
  public static let horizontalDominanceRatio: CGFloat = 1.3

  public static func isHorizontalDominant(dx: CGFloat, dy: CGFloat) -> Bool {
    abs(dx) > abs(dy) * horizontalDominanceRatio
  }

  /// Trailing-only offset calculation: returns a value in `[-actionWidth * 1.18, 0]`. Rightward
  /// swipes when already closed stay clamped to `0` so swipe-back and sub-tab paging remain silky.
  public static func clampedOffset(
    wasOpen: Bool,
    translationX: CGFloat,
    actionWidth: CGFloat
  ) -> CGFloat {
    let width = max(0, actionWidth)
    guard width > 0 else { return 0 }
    let base: CGFloat = wasOpen ? -width : 0
    let raw = base + translationX
    if raw >= 0 { return 0 }
    if raw < -width {
      let over = -raw - width
      return -width - min(over * 0.25, width * 0.18)
    }
    return raw
  }

  /// Decides whether releasing a drag snaps the action pills open or closed.
  public static func shouldSnapOpen(
    currentOffset: CGFloat,
    predictedEndTranslationX: CGFloat,
    wasOpen: Bool,
    actionWidth: CGFloat
  ) -> Bool {
    let width = max(0, actionWidth)
    guard width > 0 else { return false }
    let projected = (wasOpen ? -width : 0) + predictedEndTranslationX
    if projected < -width * 0.55 { return true }
    if projected > -width * 0.25 { return false }
    return currentOffset < -width * 0.45
  }
}

/// Pure scroll-safe horizontal slider math (unit-tested in `LuminousInteractionTests`). Guarantees
/// vertical `ScrollView` swipes never accidentally move any slider.
public enum SliderGestureMath {
  /// Horizontal velocity/translation must exceed vertical by 1.4x before slider engages.
  public static let horizontalDominanceRatio: CGFloat = 1.4

  public static func isHorizontalDominant(dx: CGFloat, dy: CGFloat) -> Bool {
    abs(dx) > abs(dy) * horizontalDominanceRatio && abs(dx) > 1.0
  }

  public static func shouldBeginHorizontalPan(
    vx: CGFloat, vy: CGFloat, dx: CGFloat, dy: CGFloat
  ) -> Bool {
    if abs(vx) > 2.0 || abs(vy) > 2.0 {
      return abs(vx) > abs(vy) * horizontalDominanceRatio
    }
    return isHorizontalDominant(dx: dx, dy: dy)
  }

  /// Relative drag value mapping: moves smoothly from `startValue` by `translationX / trackWidth`
  /// with zero abrupt touch-down jump (critical for live guitar amp gain sliders).
  public static func relativeValue(
    startValue: Double,
    translationX: CGFloat,
    trackWidth: CGFloat,
    range: ClosedRange<Double>
  ) -> Double {
    let span = range.upperBound - range.lowerBound
    guard span > 0, trackWidth > 1 else {
      return min(range.upperBound, max(range.lowerBound, startValue))
    }
    let delta = Double(translationX / trackWidth) * span
    return min(range.upperBound, max(range.lowerBound, startValue + delta))
  }
}

/// Ensures at most one `LuminousSwipeRow` is open at any moment across a screen.
@MainActor
public final class SwipeRowCoordinator: ObservableObject {
  @Published public private(set) var openRowID: String?

  public init() {}

  public func isOpen(_ id: String) -> Bool { openRowID == id }

  public func open(_ id: String) {
    if openRowID != id { openRowID = id }
  }

  public func close(_ id: String) {
    if openRowID == id { openRowID = nil }
  }

  public func closeAll() {
    if openRowID != nil { openRowID = nil }
  }
}

public enum LuminousSwipeActionStyle: Equatable {
  case amber
  case indigo
  case crimson
}

public struct LuminousSwipeAction: Identifiable {
  public let id: String
  public let title: String
  public let systemImage: String
  public let style: LuminousSwipeActionStyle
  public let action: () -> Void

  public init(
    id: String,
    title: String,
    systemImage: String,
    style: LuminousSwipeActionStyle,
    action: @escaping () -> Void
  ) {
    self.id = id
    self.title = title
    self.systemImage = systemImage
    self.style = style
    self.action = action
  }
}

/// Bespoke trailing-swipe container revealing floating frosted rounded pill/circle buttons beside a
/// rounded glass card. Uses `UIGestureRecognizerRepresentable` (`UIPanGestureRecognizer` with
/// horizontal velocity gating) on iOS 18+ so horizontal swipes reliably win over `ScrollView` and
/// child `Button`s without hindering vertical scrolling.
public struct LuminousSwipeRow<Content: View>: View {
  @Environment(\.colorScheme) private var scheme
  @ObservedObject var coordinator: SwipeRowCoordinator
  let rowID: String
  let actions: [LuminousSwipeAction]
  @ViewBuilder let content: () -> Content

  @State private var dragOffset: CGFloat = 0
  @State private var isDraggingHorizontally = false
  @State private var didTriggerDetent = false

  private let buttonSize: CGFloat = 50
  private let buttonSpacing: CGFloat = 8
  private let trailingPad: CGFloat = 6

  private var actionWidth: CGFloat {
    guard !actions.isEmpty else { return 0 }
    return CGFloat(actions.count) * buttonSize
      + CGFloat(max(0, actions.count - 1)) * buttonSpacing + trailingPad + 10
  }

  private var isOpen: Bool { coordinator.isOpen(rowID) }

  private var effectiveOffset: CGFloat {
    if isDraggingHorizontally { return dragOffset }
    return isOpen ? -actionWidth : 0
  }

  private var revealProgress: CGFloat {
    guard actionWidth > 0 else { return 0 }
    return min(1, max(0, -effectiveOffset / actionWidth))
  }

  public init(
    coordinator: SwipeRowCoordinator,
    rowID: String,
    actions: [LuminousSwipeAction],
    @ViewBuilder content: @escaping () -> Content
  ) {
    self.coordinator = coordinator
    self.rowID = rowID
    self.actions = actions
    self.content = content
  }

  public var body: some View {
    ZStack(alignment: .trailing) {
      cardLayer
        .offset(x: effectiveOffset)
        .overlay {
          if isOpen {
            Color.clear
              .contentShape(Rectangle())
              .onTapGesture {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                  coordinator.close(rowID)
                }
              }
          }
        }
        .zIndex(1)

      if !actions.isEmpty && revealProgress > 0.02 {
        HStack(spacing: buttonSpacing) {
          ForEach(actions) { item in
            swipeActionButton(item)
          }
        }
        .padding(.trailing, trailingPad)
        .opacity(Double(revealProgress))
        .scaleEffect(0.84 + 0.16 * revealProgress, anchor: .trailing)
        .allowsHitTesting(isOpen)
        .zIndex(2)
      }
    }
    .animation(.spring(response: 0.30, dampingFraction: 0.82), value: isOpen)
  }

  @ViewBuilder
  private var cardLayer: some View {
    if #available(iOS 18.0, *) {
      content()
        .gesture(
          HorizontalSwipePanGesture(
            isEnabled: !actions.isEmpty,
            isOpen: { isOpen },
            onBegan: {
              if !isOpen { coordinator.closeAll() }
              isDraggingHorizontally = true
              didTriggerDetent = false
            },
            onChanged: { dx in
              let next = SwipeGestureMath.clampedOffset(
                wasOpen: isOpen, translationX: dx, actionWidth: actionWidth)
              dragOffset = next
              if !didTriggerDetent && next <= -actionWidth * 0.72 {
                didTriggerDetent = true
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
              }
            },
            onEnded: { dx, vx in
              let predicted = dx + vx * 0.18
              let shouldOpen = SwipeGestureMath.shouldSnapOpen(
                currentOffset: dragOffset,
                predictedEndTranslationX: predicted,
                wasOpen: isOpen,
                actionWidth: actionWidth)
              withAnimation(.spring(response: 0.30, dampingFraction: 0.80)) {
                isDraggingHorizontally = false
                didTriggerDetent = false
                if shouldOpen {
                  coordinator.open(rowID)
                } else {
                  coordinator.close(rowID)
                }
              }
            }
          )
        )
    } else {
      content()
        .simultaneousGesture(
          DragGesture(minimumDistance: 12)
            .onChanged { value in
              guard !actions.isEmpty else { return }
              let dx = value.translation.width
              let dy = value.translation.height
              if !isDraggingHorizontally {
                guard SwipeGestureMath.isHorizontalDominant(dx: dx, dy: dy) else { return }
                guard isOpen || dx < 0 else { return }
                isDraggingHorizontally = true
                if !isOpen { coordinator.closeAll() }
              }
              let next = SwipeGestureMath.clampedOffset(
                wasOpen: isOpen, translationX: dx, actionWidth: actionWidth)
              dragOffset = next
              if !didTriggerDetent && next <= -actionWidth * 0.72 {
                didTriggerDetent = true
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
              }
            }
            .onEnded { value in
              guard isDraggingHorizontally else { return }
              let shouldOpen = SwipeGestureMath.shouldSnapOpen(
                currentOffset: dragOffset,
                predictedEndTranslationX: value.predictedEndTranslation.width,
                wasOpen: isOpen,
                actionWidth: actionWidth)
              withAnimation(.spring(response: 0.30, dampingFraction: 0.80)) {
                isDraggingHorizontally = false
                didTriggerDetent = false
                if shouldOpen {
                  coordinator.open(rowID)
                } else {
                  coordinator.close(rowID)
                }
              }
            }
        )
    }
  }

  private func swipeActionButton(_ item: LuminousSwipeAction) -> some View {
    let (bgColor, fgColor, borderColor): (Color, Color, Color) = {
      switch item.style {
      case .amber:
        return (
          LuminousPalette.coral.opacity(scheme == .dark ? 0.28 : 0.16),
          LuminousPalette.accentText(scheme),
          LuminousPalette.coral.opacity(0.40)
        )
      case .indigo:
        return (
          LuminousPalette.indigo.opacity(scheme == .dark ? 0.28 : 0.15),
          scheme == .dark ? Color(red: 0.65, green: 0.71, blue: 0.99) : LuminousPalette.indigo,
          LuminousPalette.indigo.opacity(0.38)
        )
      case .crimson:
        return (
          LuminousPalette.crimson.opacity(scheme == .dark ? 0.88 : 0.90),
          Color.white,
          Color.white.opacity(0.32)
        )
      }
    }()

    return Button {
      UIImpactFeedbackGenerator(style: .medium).impactOccurred()
      withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
        coordinator.close(rowID)
      }
      item.action()
    } label: {
      VStack(spacing: 3) {
        Image(systemName: item.systemImage)
          .font(.system(size: 15, weight: .semibold))
        Text(item.title)
          .font(.system(size: 10, weight: .semibold))
          .lineLimit(1)
      }
      .foregroundStyle(fgColor)
      .frame(width: buttonSize, height: buttonSize)
      .background {
        ZStack {
          RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.ultraThinMaterial)
          RoundedRectangle(cornerRadius: 16, style: .continuous).fill(bgColor)
        }
      }
      .overlay {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
          .strokeBorder(borderColor, lineWidth: 1)
      }
      .shadow(
        color: (item.style == .crimson ? LuminousPalette.crimson : LuminousPalette.coral).opacity(
          0.22),
        radius: 8, y: 3)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(item.title)
  }
}

@available(iOS 18.0, *)
private struct HorizontalSwipePanGesture: UIGestureRecognizerRepresentable {
  let isEnabled: Bool
  let isOpen: () -> Bool
  let onBegan: () -> Void
  let onChanged: (CGFloat) -> Void
  let onEnded: (CGFloat, CGFloat) -> Void

  func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
    Coordinator(isEnabled: isEnabled, isOpen: isOpen)
  }

  func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
    let pan = UIPanGestureRecognizer()
    pan.cancelsTouchesInView = true
    pan.delegate = context.coordinator
    return pan
  }

  func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
    context.coordinator.isEnabled = isEnabled
    context.coordinator.isOpen = isOpen
    recognizer.isEnabled = isEnabled
  }

  func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
    let dx = recognizer.translation(in: recognizer.view).x
    let vx = recognizer.velocity(in: recognizer.view).x
    switch recognizer.state {
    case .began:
      onBegan()
      onChanged(dx)
    case .changed:
      onChanged(dx)
    case .ended, .cancelled, .failed:
      onEnded(dx, vx)
    default:
      break
    }
  }

  final class Coordinator: NSObject, UIGestureRecognizerDelegate {
    var isEnabled: Bool
    var isOpen: () -> Bool

    init(isEnabled: Bool, isOpen: @escaping () -> Bool) {
      self.isEnabled = isEnabled
      self.isOpen = isOpen
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
      guard isEnabled, let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
      let v = pan.velocity(in: pan.view)
      guard SwipeGestureMath.isHorizontalDominant(dx: v.x, dy: v.y) else { return false }
      return isOpen() || v.x < 0
    }

    func gestureRecognizer(
      _ gestureRecognizer: UIGestureRecognizer,
      shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
      false
    }

    func gestureRecognizer(
      _ gestureRecognizer: UIGestureRecognizer,
      shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
      // Never pause an already-scrolling or decelerating ScrollView when a flick touches a slider.
      if let scrollView = otherGestureRecognizer.view as? UIScrollView,
        scrollView.isDragging || scrollView.isDecelerating
      {
        return false
      }
      return otherGestureRecognizer is UIPanGestureRecognizer
    }
  }
}

@available(iOS 18.0, *)
struct HorizontalSliderPanGesture: UIGestureRecognizerRepresentable {
  let onBegan: () -> Void
  let onChanged: (CGFloat) -> Void
  let onEnded: () -> Void

  func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
    Coordinator()
  }

  func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
    let pan = UIPanGestureRecognizer()
    pan.cancelsTouchesInView = true
    pan.maximumNumberOfTouches = 1
    pan.delegate = context.coordinator
    return pan
  }

  func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {}

  func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
    let dx = recognizer.translation(in: recognizer.view).x
    switch recognizer.state {
    case .began:
      onBegan()
      onChanged(dx)
    case .changed:
      onChanged(dx)
    case .ended, .cancelled, .failed:
      onEnded()
    default:
      break
    }
  }

  final class Coordinator: NSObject, UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
      guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
      let v = pan.velocity(in: pan.view)
      let t = pan.translation(in: pan.view)
      return SliderGestureMath.shouldBeginHorizontalPan(vx: v.x, vy: v.y, dx: t.x, dy: t.y)
    }

    func gestureRecognizer(
      _ gestureRecognizer: UIGestureRecognizer,
      shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
      false
    }

    func gestureRecognizer(
      _ gestureRecognizer: UIGestureRecognizer,
      shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
      // Never pause an already-scrolling or decelerating ScrollView when a flick touches a slider.
      if let scrollView = otherGestureRecognizer.view as? UIScrollView,
        scrollView.isDragging || scrollView.isDecelerating
      {
        return false
      }
      return otherGestureRecognizer is UIPanGestureRecognizer
    }
  }
}

// MARK: - Bespoke Luminous Glass Modals (Replaces ALL system .alert & .confirmationDialog)

public struct LuminousModalItemPreview: Equatable {
  public let title: String
  public let subtitle: String?
  public let systemImage: String
  public let isPractice: Bool
  public let badgeText: String?

  public init(
    title: String,
    subtitle: String? = nil,
    systemImage: String = "music.note.list",
    isPractice: Bool = false,
    badgeText: String? = nil
  ) {
    self.title = title
    self.subtitle = subtitle
    self.systemImage = systemImage
    self.isPractice = isPractice
    self.badgeText = badgeText
  }
}

public struct LuminousConfirmConfig: Identifiable {
  public let id = UUID()
  public let title: String
  public let message: String
  public let preview: LuminousModalItemPreview?
  public let confirmTitle: String
  public let cancelTitle: String
  public let isDestructive: Bool
  public let onConfirm: () -> Void

  public init(
    title: String,
    message: String,
    preview: LuminousModalItemPreview? = nil,
    confirmTitle: String,
    cancelTitle: String = L10n.t(.cancel),
    isDestructive: Bool = true,
    onConfirm: @escaping () -> Void
  ) {
    self.title = title
    self.message = message
    self.preview = preview
    self.confirmTitle = confirmTitle
    self.cancelTitle = cancelTitle
    self.isDestructive = isDestructive
    self.onConfirm = onConfirm
  }
}

public struct LuminousInputConfig: Identifiable {
  public let id = UUID()
  public let title: String
  public let subtitle: String?
  public let placeholder: String
  public let initialText: String
  public let confirmTitle: String
  public let toggleTitle: String?
  public let toggleSubtitle: String?
  public let initialToggle: Bool
  public let onConfirm: (String, Bool) -> Void

  public init(
    title: String,
    subtitle: String? = nil,
    placeholder: String,
    initialText: String = "",
    confirmTitle: String = L10n.t(.save),
    toggleTitle: String? = nil,
    toggleSubtitle: String? = nil,
    initialToggle: Bool = false,
    onConfirm: @escaping (String, Bool) -> Void
  ) {
    self.title = title
    self.subtitle = subtitle
    self.placeholder = placeholder
    self.initialText = initialText
    self.confirmTitle = confirmTitle
    self.toggleTitle = toggleTitle
    self.toggleSubtitle = toggleSubtitle
    self.initialToggle = initialToggle
    self.onConfirm = onConfirm
  }
}

public struct LuminousActionSheetItem: Identifiable {
  public let id = UUID()
  public let title: String
  public let subtitle: String?
  public let systemImage: String
  public let useGuitarIcon: Bool
  public let isDestructive: Bool
  public let isDisabled: Bool
  public let action: () -> Void

  public init(
    title: String,
    subtitle: String? = nil,
    systemImage: String = "circle",
    useGuitarIcon: Bool = false,
    isDestructive: Bool = false,
    isDisabled: Bool = false,
    action: @escaping () -> Void
  ) {
    self.title = title
    self.subtitle = subtitle
    self.systemImage = systemImage
    self.useGuitarIcon = useGuitarIcon
    self.isDestructive = isDestructive
    self.isDisabled = isDisabled
    self.action = action
  }
}

public struct LuminousActionSheetConfig: Identifiable {
  public let id = UUID()
  public let title: String
  public let subtitle: String?
  public let preview: LuminousModalItemPreview?
  public let items: [LuminousActionSheetItem]

  public init(
    title: String,
    subtitle: String? = nil,
    preview: LuminousModalItemPreview? = nil,
    items: [LuminousActionSheetItem]
  ) {
    self.title = title
    self.subtitle = subtitle
    self.preview = preview
    self.items = items
  }
}

public struct LuminousNoticeConfig: Identifiable, Equatable {
  public let id = UUID()
  public let title: String
  public let message: String
  public let buttonTitle: String

  public init(title: String, message: String, buttonTitle: String = L10n.t(.ok)) {
    self.title = title
    self.message = message
    self.buttonTitle = buttonTitle
  }
}

@MainActor
public final class LuminousModalPresenter: ObservableObject {
  @Published public var confirm: LuminousConfirmConfig?
  @Published public var input: LuminousInputConfig?
  @Published public var actionSheet: LuminousActionSheetConfig?
  @Published public var notice: LuminousNoticeConfig?

  public init() {}

  public var isPresenting: Bool {
    confirm != nil || input != nil || actionSheet != nil || notice != nil
  }

  public func presentConfirm(_ config: LuminousConfirmConfig) {
    actionSheet = nil
    confirm = config
  }

  public func presentInput(_ config: LuminousInputConfig) {
    actionSheet = nil
    input = config
  }

  public func presentActionSheet(_ config: LuminousActionSheetConfig) {
    actionSheet = config
  }

  public func presentNotice(title: String, message: String, buttonTitle: String = L10n.t(.ok)) {
    notice = LuminousNoticeConfig(title: title, message: message, buttonTitle: buttonTitle)
  }

  public func dismissAll() {
    confirm = nil
    input = nil
    actionSheet = nil
    notice = nil
  }
}

/// Standalone overlay stack for Luminous Glass modals (can sit as a sibling of keyboard-ignoring
/// base content so floating docks stay pinned behind the keyboard while input modals float above).
public struct LuminousModalOverlayStack: View {
  @ObservedObject var presenter: LuminousModalPresenter

  public init(presenter: LuminousModalPresenter) {
    self.presenter = presenter
  }

  public var body: some View {
    ZStack {
      if let config = presenter.actionSheet {
        LuminousActionSheetOverlay(config: config) {
          withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
            presenter.actionSheet = nil
          }
        }
        .zIndex(10)
      }
      if let config = presenter.input {
        LuminousInputOverlay(config: config) {
          withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
            presenter.input = nil
          }
        }
        .zIndex(20)
      }
      if let config = presenter.confirm {
        LuminousConfirmOverlay(config: config) {
          withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
            presenter.confirm = nil
          }
        }
        .zIndex(30)
      }
      if let config = presenter.notice {
        LuminousNoticeOverlay(config: config) {
          withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
            presenter.notice = nil
          }
        }
        .zIndex(40)
      }
    }
    .animation(.spring(response: 0.30, dampingFraction: 0.84), value: presenter.isPresenting)
  }
}

/// Hosts all Luminous Glass modal overlays smoothly above the current view hierarchy.
public struct LuminousModalHostModifier: ViewModifier {
  @ObservedObject var presenter: LuminousModalPresenter

  public func body(content: Content) -> some View {
    content
      .overlay {
        LuminousModalOverlayStack(presenter: presenter)
      }
  }
}

extension View {
  public func luminousModalHost(_ presenter: LuminousModalPresenter) -> some View {
    modifier(LuminousModalHostModifier(presenter: presenter))
  }
}

// MARK: Preview Chip inside Modals

private struct ModalItemPreviewChip: View {
  @Environment(\.colorScheme) private var scheme
  let preview: LuminousModalItemPreview

  var body: some View {
    HStack(spacing: 12) {
      ZStack {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .fill(
            preview.isPractice
              ? LuminousPalette.coral.opacity(scheme == .dark ? 0.22 : 0.14)
              : LuminousPalette.indigo.opacity(scheme == .dark ? 0.22 : 0.12))
        if preview.isPractice {
          GuitarVectorIcon(size: 19)
            .foregroundStyle(LuminousPalette.accentText(scheme))
        } else {
          Image(systemName: preview.systemImage)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(
              scheme == .dark ? Color(red: 0.65, green: 0.71, blue: 0.99) : LuminousPalette.indigo)
        }
      }
      .frame(width: 40, height: 40)

      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 6) {
          Text(preview.title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(LuminousPalette.inkPrimary(scheme))
            .lineLimit(1)
          if let badge = preview.badgeText {
            Text(badge)
              .font(.caption2.weight(.semibold))
              .padding(.horizontal, 6).padding(.vertical, 2)
              .background(Capsule().fill(LuminousPalette.coral.opacity(0.18)))
              .foregroundStyle(LuminousPalette.accentText(scheme))
          }
        }
        if let sub = preview.subtitle, !sub.isEmpty {
          Text(sub)
            .font(.caption.monospacedDigit())
            .foregroundStyle(LuminousPalette.inkMuted(scheme))
            .lineLimit(1)
        }
      }
      Spacer(minLength: 0)
    }
    .padding(10)
    .background {
      RoundedRectangle(cornerRadius: 16, style: .continuous)
        .fill(LuminousPalette.pillMuted(scheme))
    }
    .overlay {
      RoundedRectangle(cornerRadius: 16, style: .continuous)
        .strokeBorder(LuminousPalette.glassBorder(scheme), lineWidth: 1)
    }
  }
}

// MARK: Confirm Overlay (Delete / Destructive / Confirm)

public struct LuminousConfirmOverlay: View {
  @Environment(\.colorScheme) private var scheme
  let config: LuminousConfirmConfig
  let dismiss: () -> Void

  public var body: some View {
    ZStack {
      Color.black.opacity(scheme == .dark ? 0.56 : 0.34)
        .ignoresSafeArea()
        .onTapGesture { dismiss() }

      VStack(spacing: 16) {
        if let preview = config.preview {
          ModalItemPreviewChip(preview: preview)
        }

        VStack(spacing: 6) {
          Text(config.title)
            .font(.headline.weight(.bold))
            .foregroundStyle(LuminousPalette.inkPrimary(scheme))
            .multilineTextAlignment(.center)
          Text(config.message)
            .font(.footnote)
            .foregroundStyle(LuminousPalette.inkSecondary(scheme))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 4)

        VStack(spacing: 10) {
          Button {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            let cb = config.onConfirm
            dismiss()
            cb()
          } label: {
            Text(config.confirmTitle)
              .font(.subheadline.weight(.bold))
              .foregroundStyle(.white)
              .frame(maxWidth: .infinity)
              .frame(height: 48)
              .background {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                  .fill(
                    config.isDestructive
                      ? LuminousPalette.crimsonGradient : LuminousPalette.playGradient)
              }
              .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                  .strokeBorder(Color.white.opacity(0.28), lineWidth: 1)
              }
              .shadow(
                color: (config.isDestructive ? LuminousPalette.crimson : LuminousPalette.coral)
                  .opacity(0.32),
                radius: 12, y: 5)
          }
          .buttonStyle(.plain)

          Button {
            dismiss()
          } label: {
            Text(config.cancelTitle)
              .font(.subheadline.weight(.semibold))
              .foregroundStyle(LuminousPalette.inkPrimary(scheme))
              .frame(maxWidth: .infinity)
              .frame(height: 46)
              .background {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                  .fill(LuminousPalette.pillMuted(scheme))
              }
              .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                  .strokeBorder(LuminousPalette.glassBorder(scheme), lineWidth: 1)
              }
          }
          .buttonStyle(.plain)
        }
      }
      .padding(20)
      .luminousCard(cornerRadius: 26, strong: true)
      .padding(.horizontal, 28)
      .transition(.scale(scale: 0.92).combined(with: .opacity))
    }
  }
}

// MARK: Input Overlay (New Playlist / Rename / Bookmark)

public struct LuminousInputOverlay: View {
  @Environment(\.colorScheme) private var scheme
  @Environment(\.appLanguage) private var lang
  let config: LuminousInputConfig
  let dismiss: () -> Void

  @State private var text: String
  @State private var toggleOn: Bool
  @FocusState private var isFocused: Bool

  public init(config: LuminousInputConfig, dismiss: @escaping () -> Void) {
    self.config = config
    self.dismiss = dismiss
    _text = State(initialValue: config.initialText)
    _toggleOn = State(initialValue: config.initialToggle)
  }

  private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

  public var body: some View {
    ZStack {
      Color.black.opacity(scheme == .dark ? 0.56 : 0.34)
        .ignoresSafeArea()
        .onTapGesture { dismiss() }

      VStack(alignment: .leading, spacing: 14) {
        VStack(alignment: .leading, spacing: 4) {
          Text(config.title)
            .font(.headline.weight(.bold))
            .foregroundStyle(LuminousPalette.inkPrimary(scheme))
          if let sub = config.subtitle, !sub.isEmpty {
            Text(sub)
              .font(.caption)
              .foregroundStyle(LuminousPalette.inkMuted(scheme))
          }
        }

        TextField(config.placeholder, text: $text)
          .font(.body)
          .focused($isFocused)
          .submitLabel(.done)
          .onSubmit { submit() }
          .padding(.horizontal, 14)
          .frame(height: 46)
          .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
              .fill(LuminousPalette.pillMuted(scheme))
          }
          .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
              .strokeBorder(
                isFocused
                  ? LuminousPalette.coral.opacity(0.65) : LuminousPalette.glassBorder(scheme),
                lineWidth: isFocused ? 1.5 : 1)
          }

        if let toggleTitle = config.toggleTitle {
          Button {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.8)) {
              toggleOn.toggle()
            }
          } label: {
            HStack(spacing: 12) {
              ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                  .fill(
                    toggleOn
                      ? LuminousPalette.coral.opacity(0.20) : LuminousPalette.pillMuted(scheme))
                GuitarVectorIcon(size: 16)
                  .foregroundStyle(
                    toggleOn
                      ? LuminousPalette.accentText(scheme) : LuminousPalette.inkMuted(scheme))
              }
              .frame(width: 34, height: 34)

              VStack(alignment: .leading, spacing: 2) {
                Text(toggleTitle)
                  .font(.subheadline.weight(.semibold))
                  .foregroundStyle(LuminousPalette.inkPrimary(scheme))
                if let sub = config.toggleSubtitle {
                  Text(sub)
                    .font(.caption2)
                    .foregroundStyle(LuminousPalette.inkMuted(scheme))
                }
              }
              Spacer()
              LuminousTogglePill(isOn: toggleOn)
            }
            .padding(10)
            .background {
              RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(LuminousPalette.pillMuted(scheme))
            }
          }
          .buttonStyle(.plain)
        }

        HStack(spacing: 10) {
          Button {
            dismiss()
          } label: {
            Text(L10n.t(.cancel, language: lang))
              .font(.subheadline.weight(.semibold))
              .foregroundStyle(LuminousPalette.inkPrimary(scheme))
              .frame(maxWidth: .infinity)
              .frame(height: 46)
              .background {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                  .fill(LuminousPalette.pillMuted(scheme))
              }
              .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                  .strokeBorder(LuminousPalette.glassBorder(scheme), lineWidth: 1)
              }
          }
          .buttonStyle(.plain)

          Button {
            submit()
          } label: {
            Text(config.confirmTitle)
              .font(.subheadline.weight(.bold))
              .foregroundStyle(.white)
              .frame(maxWidth: .infinity)
              .frame(height: 46)
              .background {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                  .fill(LuminousPalette.playGradient)
                  .opacity(trimmed.isEmpty ? 0.42 : 1.0)
              }
              .shadow(
                color: LuminousPalette.coral.opacity(trimmed.isEmpty ? 0 : 0.34),
                radius: 10, y: 4)
          }
          .buttonStyle(.plain)
          .disabled(trimmed.isEmpty)
        }
      }
      .padding(20)
      .luminousCard(cornerRadius: 26, strong: true)
      .padding(.horizontal, 24)
      .transition(.scale(scale: 0.93).combined(with: .opacity))
      .onAppear {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
          isFocused = true
        }
      }
    }
  }

  private func submit() {
    guard !trimmed.isEmpty else { return }
    let cb = config.onConfirm
    let value = trimmed
    let flag = toggleOn
    dismiss()
    cb(value, flag)
  }
}

// MARK: Notice Overlay (Playback Error / Info)

public struct LuminousNoticeOverlay: View {
  @Environment(\.colorScheme) private var scheme
  let config: LuminousNoticeConfig
  let dismiss: () -> Void

  public var body: some View {
    ZStack {
      Color.black.opacity(scheme == .dark ? 0.56 : 0.32)
        .ignoresSafeArea()
        .onTapGesture { dismiss() }

      VStack(spacing: 14) {
        ZStack {
          Circle().fill(LuminousPalette.coral.opacity(0.16))
          Image(systemName: "waveform.badge.exclamationmark")
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(LuminousPalette.accentText(scheme))
        }
        .frame(width: 48, height: 48)

        Text(config.title)
          .font(.headline.weight(.bold))
          .foregroundStyle(LuminousPalette.inkPrimary(scheme))

        Text(config.message)
          .font(.footnote)
          .foregroundStyle(LuminousPalette.inkSecondary(scheme))
          .multilineTextAlignment(.center)

        Button {
          dismiss()
        } label: {
          Text(config.buttonTitle)
            .font(.subheadline.weight(.bold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 46)
            .background {
              RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(LuminousPalette.playGradient)
            }
        }
        .buttonStyle(.plain)
      }
      .padding(20)
      .luminousCard(cornerRadius: 26, strong: true)
      .padding(.horizontal, 32)
      .transition(.scale(scale: 0.93).combined(with: .opacity))
    }
  }
}

// MARK: Action Sheet Overlay (Folder / Playlist / Track ⋯ menus)

public struct LuminousActionSheetOverlay: View {
  @Environment(\.colorScheme) private var scheme
  @Environment(\.appLanguage) private var lang
  let config: LuminousActionSheetConfig
  let dismiss: () -> Void

  public var body: some View {
    ZStack(alignment: .bottom) {
      Color.black.opacity(scheme == .dark ? 0.56 : 0.30)
        .ignoresSafeArea()
        .onTapGesture { dismiss() }

      VStack(spacing: 10) {
        VStack(spacing: 0) {
          // Header
          VStack(spacing: 10) {
            Capsule()
              .fill(LuminousPalette.inkMuted(scheme).opacity(0.35))
              .frame(width: 36, height: 4)
              .padding(.top, 8)
            if let preview = config.preview {
              ModalItemPreviewChip(preview: preview)
                .padding(.horizontal, 14)
            } else {
              VStack(spacing: 2) {
                Text(config.title)
                  .font(.subheadline.weight(.bold))
                  .foregroundStyle(LuminousPalette.inkPrimary(scheme))
                if let sub = config.subtitle {
                  Text(sub)
                    .font(.caption)
                    .foregroundStyle(LuminousPalette.inkMuted(scheme))
                }
              }
              .padding(.horizontal, 16)
            }
          }
          .padding(.bottom, 10)

          Divider().overlay(LuminousPalette.glassBorder(scheme))

          ViewThatFits(in: .vertical) {
            actionItemsList
            ScrollView {
              actionItemsList
            }
            .frame(maxHeight: 360)
          }
        }
        .luminousCard(cornerRadius: 26, strong: true)

        Button {
          dismiss()
        } label: {
          Text(L10n.t(.cancel, language: lang))
            .font(.subheadline.weight(.bold))
            .foregroundStyle(LuminousPalette.inkPrimary(scheme))
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .luminousCard(cornerRadius: 20, strong: true)
        }
        .buttonStyle(.plain)
      }
      .padding(.horizontal, 14)
      .padding(.bottom, 12)
      .transition(.move(edge: .bottom).combined(with: .opacity))
    }
  }

  private var actionItemsList: some View {
    VStack(spacing: 2) {
      ForEach(config.items) { item in
        Button {
          guard !item.isDisabled else { return }
          let cb = item.action
          dismiss()
          cb()
        } label: {
          HStack(spacing: 13) {
            ZStack {
              RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(
                  item.isDestructive
                    ? LuminousPalette.crimson.opacity(0.14)
                    : LuminousPalette.pillMuted(scheme))
              if item.useGuitarIcon {
                GuitarVectorIcon(size: 16)
                  .foregroundStyle(LuminousPalette.accentText(scheme))
              } else {
                Image(systemName: item.systemImage)
                  .font(.system(size: 15, weight: .semibold))
                  .foregroundStyle(
                    item.isDestructive
                      ? LuminousPalette.crimson
                      : LuminousPalette.inkPrimary(scheme))
              }
            }
            .frame(width: 34, height: 34)

            VStack(alignment: .leading, spacing: 2) {
              Text(item.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(
                  item.isDestructive
                    ? LuminousPalette.crimson
                    : LuminousPalette.inkPrimary(scheme))
              if let sub = item.subtitle {
                Text(sub)
                  .font(.caption2)
                  .foregroundStyle(LuminousPalette.inkMuted(scheme))
              }
            }
            Spacer()
          }
          .padding(.horizontal, 14)
          .padding(.vertical, 10)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(item.isDisabled ? 0.42 : 1)
        .disabled(item.isDisabled)
      }
    }
    .padding(.vertical, 6)
  }
}

// MARK: - Tactile Luminous Glass Toggle Pill

public struct LuminousTogglePill: View {
  @Environment(\.colorScheme) private var scheme
  public let isOn: Bool

  public init(isOn: Bool) {
    self.isOn = isOn
  }

  public var body: some View {
    ZStack(alignment: isOn ? .trailing : .leading) {
      Capsule()
        .fill(
          isOn
            ? AnyShapeStyle(LuminousPalette.playGradient)
            : AnyShapeStyle(LuminousPalette.pillMuted(scheme))
        )
        .overlay {
          Capsule().strokeBorder(LuminousPalette.glassBorder(scheme), lineWidth: 1)
        }
        .shadow(
          color: isOn ? LuminousPalette.coral.opacity(0.32) : .clear,
          radius: 8, y: 2)
      Circle()
        .fill(Color.white)
        .frame(width: 20, height: 20)
        .shadow(color: Color.black.opacity(0.18), radius: 3, y: 1)
        .padding(3)
    }
    .frame(width: 46, height: 26)
    .animation(.spring(response: 0.24, dampingFraction: 0.78), value: isOn)
  }
}

// MARK: - Tone Hardware Gear Photo & Vector Faceplate Emblem

final class ToneAssetImageMemoryCache: @unchecked Sendable {
  static let shared = ToneAssetImageMemoryCache()
  private let cache = NSCache<NSString, UIImage>()

  init() {
    cache.countLimit = 64
    cache.totalCostLimit = 16 * 1024 * 1024  // 16 MB pixel-byte cap
  }

  func cachedImage(forKey key: String) -> UIImage? {
    cache.object(forKey: key as NSString)
  }

  func invalidate(url: URL) {
    cache.removeAllObjects()
    _ = url
  }

  /// Downsamples local image off-main-thread via ImageIO to exact thumbnail pixel size.
  func loadThumbnail(at url: URL, maxPixelSize: Int) async -> UIImage? {
    let cacheKey = "\(url.path)#\(maxPixelSize)"
    if let hit = cache.object(forKey: cacheKey as NSString) { return hit }
    return await Task.detached(priority: .utility) { [weak self] () -> UIImage? in
      guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
      let opts: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceThumbnailMaxPixelSize: max(32, maxPixelSize),
      ]
      guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else {
        return nil
      }
      let img = UIImage(cgImage: cg)
      let cost = cg.bytesPerRow * cg.height
      self?.cache.setObject(img, forKey: cacheKey as NSString, cost: cost)
      return img
    }.value
  }
}

/// Renders a real TONE3000 hardware gear photo (downsampled local cache or HTTPS remote) or a
/// bespoke brand-themed miniature amp/pedal/cab faceplate vector badge for built-in TonePack items.
struct ToneAssetArtworkView: View {
  @Environment(\.colorScheme) private var scheme
  @Environment(\.displayScale) private var displayScale
  let asset: ToneAssetDescriptor?
  let localImageURL: URL?
  var remoteImageURL: URL? = nil
  var size: CGFloat = 46

  @State private var loadedLocalImage: UIImage?

  var body: some View {
    let corner = max(9, size * 0.22)
    ZStack {
      if let uiImg = loadedLocalImage {
        Image(uiImage: uiImg)
          .resizable()
          .scaledToFill()
      } else if let remote = effectiveRemoteURL {
        AsyncImage(url: remote) { phase in
          switch phase {
          case .success(let image):
            image.resizable().scaledToFill()
          default:
            hardwareFaceplate
          }
        }
      } else {
        hardwareFaceplate
      }
    }
    .frame(width: size, height: size)
    .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: corner, style: .continuous)
        .strokeBorder(LuminousPalette.glassBorder(scheme), lineWidth: 1)
    }
    .task(id: localImageURL?.path) {
      guard let url = localImageURL else {
        loadedLocalImage = nil
        return
      }
      let px = Int(ceil(size * max(2.0, displayScale)))
      let key = "\(url.path)#\(px)"
      if let cached = ToneAssetImageMemoryCache.shared.cachedImage(forKey: key) {
        loadedLocalImage = cached
      } else {
        loadedLocalImage = await ToneAssetImageMemoryCache.shared.loadThumbnail(
          at: url, maxPixelSize: px)
      }
    }
  }

  private var effectiveRemoteURL: URL? {
    if let remoteImageURL, Tone3000Client.isAllowedHttpsURL(remoteImageURL) {
      return remoteImageURL
    }
    if let s = asset?.remoteImageURL, let u = URL(string: s), Tone3000Client.isAllowedHttpsURL(u) {
      return u
    }
    return nil
  }

  @ViewBuilder
  private var hardwareFaceplate: some View {
    let style = HardwareFaceplateStyle.resolve(for: asset)
    ZStack {
      LinearGradient(
        colors: [style.topColor, style.bottomColor],
        startPoint: .topLeading, endPoint: .bottomTrailing)

      if style.kind == .pedal {
        // Stompbox pedal face: 3 tiny knobs + LED + footswitch ring
        VStack(spacing: size * 0.08) {
          HStack(spacing: size * 0.08) {
            Circle().fill(Color.black.opacity(0.65)).frame(width: size * 0.14, height: size * 0.14)
            Circle().fill(style.ledColor).frame(width: size * 0.09, height: size * 0.09)
              .shadow(color: style.ledColor.opacity(0.8), radius: 2)
            Circle().fill(Color.black.opacity(0.65)).frame(width: size * 0.14, height: size * 0.14)
          }
          Text(style.monogram)
            .font(.system(size: max(8.5, size * 0.21), weight: .black, design: .rounded))
            .foregroundStyle(style.textColor)
            .lineLimit(1)
            .minimumScaleFactor(0.65)
          Circle()
            .strokeBorder(Color.white.opacity(0.55), lineWidth: 1.3)
            .frame(width: size * 0.18, height: size * 0.18)
        }
        .padding(3)
      } else if style.kind == .ir {
        // Cabinet speaker cone + grille outline
        ZStack {
          Circle()
            .strokeBorder(style.accentColor.opacity(0.45), lineWidth: 1.5)
            .frame(width: size * 0.68, height: size * 0.68)
          Circle()
            .fill(style.accentColor.opacity(0.22))
            .frame(width: size * 0.34, height: size * 0.34)
          Text(style.monogram)
            .font(.system(size: max(8, size * 0.19), weight: .heavy, design: .monospaced))
            .foregroundStyle(style.textColor)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
        }
      } else {
        // Amp Head faceplate: metallic control strip + pilot jewel lamp + monogram
        VStack(spacing: 0) {
          // Upper grille / chassis
          ZStack {
            Color.black.opacity(0.26)
            Text(style.monogram)
              .font(.system(size: max(8.5, size * 0.22), weight: .black, design: .rounded))
              .foregroundStyle(style.textColor)
              .lineLimit(1)
              .minimumScaleFactor(0.6)
              .padding(.horizontal, 3)
          }
          .frame(height: size * 0.56)

          // Lower control faceplate with knobs & jewel lamp
          ZStack {
            style.accentColor.opacity(0.92)
            HStack(spacing: size * 0.07) {
              Circle().fill(style.ledColor).frame(width: size * 0.11, height: size * 0.11)
                .shadow(color: style.ledColor, radius: 2)
              ForEach(0..<3, id: \.self) { _ in
                Circle().fill(Color.black.opacity(0.75))
                  .frame(width: size * 0.10, height: size * 0.10)
              }
            }
          }
          .frame(height: size * 0.44)
        }
      }
    }
  }
}

private struct HardwareFaceplateStyle {
  let kind: ToneAssetKind
  let monogram: String
  let topColor: Color
  let bottomColor: Color
  let accentColor: Color
  let textColor: Color
  let ledColor: Color

  static func resolve(for asset: ToneAssetDescriptor?) -> HardwareFaceplateStyle {
    let kind = asset?.kind ?? .amp
    let key = ((asset?.id ?? "") + " " + (asset?.name ?? "")).lowercased()

    if kind == .pedal {
      if key.contains("klon_bb") || key.contains("bluesbreaker") {
        return .init(
          kind: .pedal, monogram: "K+BB",
          topColor: Color(red: 0.78, green: 0.59, blue: 0.24),
          bottomColor: Color(red: 0.14, green: 0.22, blue: 0.44),
          accentColor: Color.white, textColor: .white, ledColor: LuminousPalette.gold)
      }
      if key.contains("ts9") || key.contains("ts808") || key.contains("ts_")
        || key.contains("screamer")
      {
        return .init(
          kind: .pedal, monogram: "TS9",
          topColor: Color(red: 0.12, green: 0.62, blue: 0.36),
          bottomColor: Color(red: 0.07, green: 0.42, blue: 0.24),
          accentColor: Color.white, textColor: .white, ledColor: LuminousPalette.crimson)
      }
      if key.contains("klon") {
        return .init(
          kind: .pedal, monogram: "KLON",
          topColor: Color(red: 0.85, green: 0.68, blue: 0.35),
          bottomColor: Color(red: 0.65, green: 0.48, blue: 0.20),
          accentColor: Color.black, textColor: Color(red: 0.18, green: 0.11, blue: 0.04),
          ledColor: LuminousPalette.crimson)
      }
      if key.contains("ds1") || key.contains("ds-1") {
        return .init(
          kind: .pedal, monogram: "DS-1",
          topColor: Color(red: 0.96, green: 0.45, blue: 0.10),
          bottomColor: Color(red: 0.78, green: 0.28, blue: 0.04),
          accentColor: Color.black, textColor: .white, ledColor: LuminousPalette.crimson)
      }
      if key.contains("sd1") || key.contains("sd-1") || key.contains("boss") {
        return .init(
          kind: .pedal, monogram: "SD-1",
          topColor: Color(red: 0.96, green: 0.78, blue: 0.16),
          bottomColor: Color(red: 0.80, green: 0.58, blue: 0.08),
          accentColor: Color.black, textColor: Color(red: 0.12, green: 0.10, blue: 0.04),
          ledColor: LuminousPalette.crimson)
      }
      if key.contains("ep") {
        return .init(
          kind: .pedal, monogram: "EP",
          topColor: Color(red: 0.20, green: 0.22, blue: 0.26),
          bottomColor: Color(red: 0.10, green: 0.11, blue: 0.14),
          accentColor: Color.white, textColor: .white, ledColor: Color.cyan)
      }
      return .init(
        kind: .pedal, monogram: "OD",
        topColor: LuminousPalette.coral, bottomColor: LuminousPalette.amber,
        accentColor: .white, textColor: .white, ledColor: .white)
    }

    if kind == .ir {
      let label: String = {
        if key.contains("greenback") { return "GB25" }
        if key.contains("v30") { return "V30" }
        if key.contains("mesa") { return "MESA" }
        if key.contains("p12n") { return "1×12" }
        if key.contains("p10n") { return "1×10" }
        if key.contains("vox") || key.contains("ac30") { return "2×12" }
        if key.contains("tv_mix") { return "TV7" }
        if key.contains("bogren") { return "4×12" }
        return "CAB"
      }()
      let tint: Color =
        key.contains("greenback")
        ? LuminousPalette.emerald
        : (key.contains("fender") || key.contains("p12n") || key.contains("p10n")
          ? LuminousPalette.gold : LuminousPalette.coral)
      return .init(
        kind: .ir, monogram: label,
        topColor: Color(red: 0.18, green: 0.19, blue: 0.23),
        bottomColor: Color(red: 0.09, green: 0.10, blue: 0.13),
        accentColor: tint, textColor: .white, ledColor: tint)
    }

    // Amp Heads
    if key.contains("jcm900") {
      return .init(
        kind: .amp, monogram: "900",
        topColor: Color(red: 0.15, green: 0.14, blue: 0.14),
        bottomColor: Color(red: 0.08, green: 0.08, blue: 0.09),
        accentColor: Color(red: 0.86, green: 0.68, blue: 0.30),
        textColor: Color(red: 0.98, green: 0.88, blue: 0.58), ledColor: LuminousPalette.coral)
    }
    if key.contains("jcm800") {
      return .init(
        kind: .amp, monogram: "800",
        topColor: Color(red: 0.15, green: 0.14, blue: 0.14),
        bottomColor: Color(red: 0.08, green: 0.08, blue: 0.09),
        accentColor: Color(red: 0.84, green: 0.67, blue: 0.30),
        textColor: Color(red: 0.96, green: 0.85, blue: 0.56), ledColor: LuminousPalette.crimson)
    }
    if key.contains("marshall") || key.contains("jvm") || key.contains("jcm") {
      return .init(
        kind: .amp, monogram: key.contains("jvm") ? "JVM" : "DSL",
        topColor: Color(red: 0.16, green: 0.15, blue: 0.15),
        bottomColor: Color(red: 0.09, green: 0.09, blue: 0.10),
        accentColor: Color(red: 0.78, green: 0.62, blue: 0.28),
        textColor: .white, ledColor: LuminousPalette.coral)
    }
    if key.contains("jc120") || key.contains("roland") {
      return .init(
        kind: .amp, monogram: "JC",
        topColor: Color(red: 0.22, green: 0.25, blue: 0.30),
        bottomColor: Color(red: 0.12, green: 0.14, blue: 0.18),
        accentColor: Color(red: 0.72, green: 0.76, blue: 0.82),
        textColor: Color(red: 0.88, green: 0.94, blue: 1.0),
        ledColor: Color(red: 0.24, green: 0.68, blue: 1.0))
    }
    if key.contains("fender") || key.contains("twin") || key.contains("deluxe") {
      return .init(
        kind: .amp, monogram: key.contains("deluxe") ? "DLX" : "TWIN",
        topColor: Color(red: 0.24, green: 0.26, blue: 0.30),
        bottomColor: Color(red: 0.14, green: 0.15, blue: 0.18),
        accentColor: Color(red: 0.80, green: 0.83, blue: 0.87),
        textColor: .white, ledColor: LuminousPalette.crimson)
    }
    if key.contains("dumble") || key.contains("ods") {
      return .init(
        kind: .amp, monogram: "ODS",
        topColor: Color(red: 0.36, green: 0.26, blue: 0.18),
        bottomColor: Color(red: 0.20, green: 0.14, blue: 0.09),
        accentColor: Color(red: 0.88, green: 0.78, blue: 0.60),
        textColor: Color(red: 0.98, green: 0.92, blue: 0.80), ledColor: LuminousPalette.amber)
    }
    if key.contains("vox") || key.contains("ac15") || key.contains("ac10") {
      return .init(
        kind: .amp, monogram: "VOX",
        topColor: Color(red: 0.44, green: 0.15, blue: 0.18),
        bottomColor: Color(red: 0.26, green: 0.09, blue: 0.11),
        accentColor: Color(red: 0.78, green: 0.64, blue: 0.36),
        textColor: Color(red: 0.98, green: 0.90, blue: 0.72), ledColor: LuminousPalette.crimson)
    }
    if key.contains("5150") || key.contains("evh") {
      return .init(
        kind: .amp, monogram: "5150",
        topColor: Color(red: 0.18, green: 0.20, blue: 0.26),
        bottomColor: Color(red: 0.09, green: 0.10, blue: 0.14),
        accentColor: Color(red: 0.56, green: 0.60, blue: 0.68),
        textColor: .white, ledColor: key.contains("evh") ? Color.blue : LuminousPalette.crimson)
    }
    if key.contains("shirley") || key.contains("friedman") {
      return .init(
        kind: .amp, monogram: "DS",
        topColor: Color(red: 0.14, green: 0.13, blue: 0.14),
        bottomColor: Color(red: 0.07, green: 0.07, blue: 0.08),
        accentColor: Color(red: 0.88, green: 0.66, blue: 0.28),
        textColor: Color(red: 0.98, green: 0.88, blue: 0.64), ledColor: LuminousPalette.coral)
    }
    return .init(
      kind: .amp, monogram: "AMP",
      topColor: Color(red: 0.20, green: 0.19, blue: 0.22),
      bottomColor: Color(red: 0.11, green: 0.11, blue: 0.14),
      accentColor: LuminousPalette.coral, textColor: .white, ledColor: LuminousPalette.emerald)
  }
}

// MARK: - Floating Top Glass Toast

public struct LuminousToast: View {
  @Environment(\.colorScheme) private var scheme
  @Binding var text: String?

  public init(text: Binding<String?>) {
    _text = text
  }

  public var body: some View {
    if let t = text {
      HStack(spacing: 8) {
        Circle()
          .fill(LuminousPalette.coral)
          .frame(width: 7, height: 7)
          .shadow(color: LuminousPalette.coral.opacity(0.6), radius: 4)
        Text(t)
          .font(.footnote.weight(.semibold))
          .foregroundStyle(LuminousPalette.inkPrimary(scheme))
          .lineLimit(2)
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 10)
      .luminousCard(cornerRadius: 999, strong: true)
      .padding(.horizontal, 20)
      .padding(.top, 8)
      .transition(.move(edge: .top).combined(with: .opacity))
      .task(id: t) {
        try? await Task.sleep(nanoseconds: 2_400_000_000)
        withAnimation(.snappy) { text = nil }
      }
    }
  }
}
