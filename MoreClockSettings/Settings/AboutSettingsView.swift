import AppKit
import MoreClockKit
import SwiftUI

/// Settings › About: icon, name, version, build provenance and project links.
struct AboutSettingsView: View {
    private static let website = URL(string: "https://moreclock.skyviiew.com/")!
    private static let repository = URL(string: "https://github.com/binarrii/MoreClock")!

    private let info: BuildInfo
    private let name: String
    private let icon: NSImage

    init(session: SettingsSession) {
        self.info = session.hostBuildInfo
        self.name = session.hostAppName
        let source = NSWorkspace.shared.icon(forFile: session.hostAppBundlePath)
        self.icon = Self.makeIcon(pointSize: 112, source: source)
    }

    var body: some View {
        VStack(spacing: 12) {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 112, height: 112)
                .accessibilityHidden(true)

            Text(verbatim: name)
                .font(.title2.weight(.semibold))

            VStack(spacing: 6) {
                Text("Version: \(info.version) (\(info.build))")
                if let detail = info.detail() {
                    // Technical provenance, kept left-to-right in every language.
                    Text(verbatim: detail)
                        .monospacedDigit()
                        .environment(\.layoutDirection, .leftToRight)
                }
            }
            .foregroundStyle(.secondary)
            .textSelection(.enabled)

            VStack(spacing: 6) {
                linkRow(Text("Website:"), destination: Self.website)
                linkRow(Text("GitHub:"), destination: Self.repository)
            }
            .padding(.top, 8)
        }
        .multilineTextAlignment(.center)
        .padding(32)
        .frame(width: 500, height: 352)
    }

    private func linkRow(_ label: Text, destination: URL) -> some View {
        HStack(spacing: 6) {
            label
            Link(destination: destination) {
                Text(verbatim: destination.absoluteString)
            }
            .environment(\.layoutDirection, .leftToRight)
        }
    }

    /// Downsamples the multi-resolution application icon so SwiftUI does not cache a 1024×1024 bitmap.
    private static func makeIcon(pointSize: CGFloat, source: NSImage) -> NSImage {
        let scale = NSScreen.main?.backingScaleFactor ?? 2.0
        let pixels = Int((pointSize * scale).rounded())
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixels,
            pixelsHigh: pixels,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return source
        }
        rep.size = NSSize(width: pointSize, height: pointSize)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        source.draw(
            in: NSRect(x: 0, y: 0, width: pointSize, height: pointSize),
            from: .zero,
            operation: .copy,
            fraction: 1.0
        )
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}
