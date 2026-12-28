import AppKit
import MacGuardCore

/// Lightweight, deduplicated state pushed from `GuardViewModel` to `StatusBarController`.
/// Only changes when the visible menu bar health LED or formatted text actually changes.
public struct MenuBarDisplayState: Equatable, Sendable {
    public let health: GuardHealth
    public let summaryText: String

    public init(health: GuardHealth, summaryText: String) {
        self.health = health
        self.summaryText = summaryText
    }
}

/// Pure formatter for the menu bar telemetry string (`CPU 12% RAM 48% ↑1.2K ↓4.5K`).
enum MenuBarSummaryFormatter {
    static func format(
        metrics: SystemMetrics,
        showCPU: Bool,
        showMemory: Bool,
        showNetwork: Bool
    ) -> String {
        var segments: [String] = []
        segments.reserveCapacity(3)

        if showCPU {
            let cpu = Int(metrics.cpuPercent.rounded())
            segments.append("CPU \(cpu)%")
        }

        if showMemory {
            let mem = Int(metrics.memoryPercent.rounded())
            segments.append("RAM \(mem)%")
        }

        if showNetwork {
            let up = ByteFormatting.formatSpeed(metrics.uploadBytesPerSec, compact: true)
            let down = ByteFormatting.formatSpeed(metrics.downloadBytesPerSec, compact: true)
            segments.append("↑\(up) ↓\(down)")
        }

        return segments.joined(separator: " ")
    }
}

/// Pre-renders and caches crisp `@2x` bitmap `NSImage`s for the Braun-style `24` micro frame
/// across all `(GuardHealth × Light/Dark)` combinations.
///
/// Unlike `NSImage(size:flipped:drawingHandler:)`, these cached `NSBitmapImageRep`-backed
/// images perform ZERO CoreText/NSBezierPath redrawing on telemetry ticks; `StatusBarController`
/// simply selects a cached bitmap when `health` or `effectiveAppearance` changes.
@MainActor
enum MenuBarBadgeRenderer {
    private struct CacheKey: Hashable {
        let health: GuardHealth
        let isDark: Bool
    }

    private static var cache: [CacheKey: NSImage] = [:]

    static func image(for health: GuardHealth, isDark: Bool) -> NSImage {
        let key = CacheKey(health: health, isDark: isDark)
        if let cached = self.cache[key] {
            return cached
        }
        let rendered = Self.renderBitmapBadge(health: health, isDark: isDark)
        self.cache[key] = rendered
        return rendered
    }

    private static func renderBitmapBadge(health: GuardHealth, isDark: Bool) -> NSImage {
        let pointSize = NSSize(width: 22, height: 14)
        let scale: CGFloat = 2.0
        let pixelWidth = Int(pointSize.width * scale)
        let pixelHeight = Int(pointSize.height * scale)

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelWidth,
            pixelsHigh: pixelHeight,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .calibratedRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            let fallback = NSImage(size: pointSize)
            fallback.accessibilityDescription = "MacGuard 24/7"
            return fallback
        }
        rep.size = pointSize

        let appearance = NSAppearance(named: isDark ? .darkAqua : .aqua) ?? NSAppearance.currentDrawing()
        appearance.performAsCurrentDrawingAppearance {
            NSGraphicsContext.saveGraphicsState()
            if let context = NSGraphicsContext(bitmapImageRep: rep) {
                NSGraphicsContext.current = context
                context.shouldAntialias = true
                context.imageInterpolation = .high

                let rect = NSRect(origin: .zero, size: pointSize)
                let strokeColor: NSColor = isDark
                    ? NSColor(white: 1.0, alpha: 0.92)
                    : NSColor(white: 0.08, alpha: 0.90)
                let ledColor: NSColor = {
                    switch health {
                    case .healthy:
                        return NSColor(calibratedRed: 0.14, green: 0.78, blue: 0.52, alpha: 1.0)
                    case .warning:
                        return .systemOrange
                    case .critical:
                        return .systemRed
                    }
                }()

                let insetRect = rect.insetBy(dx: 0.75, dy: 0.75)
                let framePath = NSBezierPath(roundedRect: insetRect, xRadius: 3.2, yRadius: 3.2)
                framePath.lineWidth = 1.25
                strokeColor.setStroke()
                framePath.stroke()

                let font = NSFont.monospacedSystemFont(ofSize: 8.6, weight: .bold)
                let text = NSAttributedString(
                    string: "24",
                    attributes: [
                        .font: font,
                        .foregroundColor: strokeColor
                    ]
                )
                let textSize = text.size()
                let textOrigin = NSPoint(
                    x: rect.minX + 2.6,
                    y: rect.midY - textSize.height / 2.0 + 0.3
                )
                text.draw(at: textOrigin)

                let dotDiameter: CGFloat = 3.4
                let dotRect = NSRect(
                    x: rect.maxX - dotDiameter - 2.3,
                    y: rect.maxY - dotDiameter - 2.4,
                    width: dotDiameter,
                    height: dotDiameter
                )
                let dotPath = NSBezierPath(ovalIn: dotRect)
                ledColor.setFill()
                dotPath.fill()
            }
            NSGraphicsContext.restoreGraphicsState()
        }

        let image = NSImage(size: pointSize)
        image.addRepresentation(rep)
        image.isTemplate = false
        image.accessibilityDescription = "MacGuard 24/7"
        return image
    }
}
