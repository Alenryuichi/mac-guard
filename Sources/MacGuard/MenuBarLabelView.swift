import AppKit
import MacGuardCore
import SwiftUI

struct MenuBarLabelView: View {
    @ObservedObject var viewModel: GuardViewModel

    var body: some View {
        HStack(spacing: 4) {
            self.statusBadgeIcon
            if !self.summaryText.isEmpty {
                Text(self.summaryText)
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
            }
        }
    }

    private static let healthyBadgeImage: NSImage = makeMenuBar24BadgeImage(ledColor: NSColor(calibratedRed: 0.14, green: 0.78, blue: 0.52, alpha: 1.0))
    private static let warningBadgeImage: NSImage = makeMenuBar24BadgeImage(ledColor: .systemOrange)
    private static let criticalBadgeImage: NSImage = makeMenuBar24BadgeImage(ledColor: .systemRed)

    @ViewBuilder
    private var statusBadgeIcon: some View {
        switch self.viewModel.overallHealth {
        case .healthy:
            Image(nsImage: Self.healthyBadgeImage)
        case .warning:
            Image(nsImage: Self.warningBadgeImage)
        case .critical:
            Image(nsImage: Self.criticalBadgeImage)
        }
    }

    private var summaryText: String {
        var segments: [String] = []
        let metrics = self.viewModel.metrics

        if self.viewModel.showCPUInMenuBar {
            let cpu = Int(metrics.cpuPercent.rounded())
            segments.append("CPU \(cpu)%")
        }

        if self.viewModel.showMemoryInMenuBar {
            let mem = Int(metrics.memoryPercent.rounded())
            segments.append("RAM \(mem)%")
        }

        if self.viewModel.showNetworkInMenuBar {
            let up = ByteFormatting.formatSpeed(metrics.uploadBytesPerSec, compact: true)
            let down = ByteFormatting.formatSpeed(metrics.downloadBytesPerSec, compact: true)
            segments.append("↑\(up) ↓\(down)")
        }

        return segments.joined(separator: " ")
    }

    /// Dynamically drawn minimalist Braun-style `24` micro frame with an active health LED dot.
    /// Evaluates `NSAppearance.currentDrawing()` at draw time so the frame & numeral stay sharp
    /// on both Light and Dark macOS menu bars while the LED dot retains true semantic color.
    private static func makeMenuBar24BadgeImage(ledColor: NSColor) -> NSImage {
        let size = NSSize(width: 22, height: 14)
        let image = NSImage(size: size, flipped: false) { rect in
            let isDarkBar = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let strokeColor: NSColor = isDarkBar
                ? NSColor(white: 1.0, alpha: 0.92)
                : NSColor(white: 0.08, alpha: 0.90)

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

            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = "MacGuard 24/7"
        return image
    }
}
