import AppKit
import CoreText

/// Gives flag emoji their own size and baseline while keeping the native status-item label.
/// No foreground color is specified: AppKit still owns highlight and inactive-display colors.
@MainActor
enum MenuBarTitleStyle {
    private struct FlagKey: Hashable {
        let character: Character
        let pointSize: CGFloat
    }

    private static let maxCachedFlags = 64
    private static var flagFonts: [CGFloat: NSFont] = [:]
    private static var flagBoundsCache: [FlagKey: CGRect] = [:]

    static func title(_ title: String, prefix: String, font: NSFont) -> NSAttributedString {
        let trimmedPrefix = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrefix.isEmpty,
              title.hasPrefix(trimmedPrefix),
              trimmedPrefix.contains(where: isFlag)
        else {
            return NSAttributedString(string: title, attributes: [.font: font])
        }

        let result = NSMutableAttributedString(string: title, attributes: [.font: font])
        let text = String(title.dropFirst(trimmedPrefix.count)).trimmingCharacters(in: .whitespaces)
        let textBounds = inkBounds(text, font: font)
        let flagFont = cachedFlagFont(for: font.pointSize)

        // Work in Character ranges, so country pairs and subdivision flag sequences stay intact.
        for index in trimmedPrefix.indices {
            let character = trimmedPrefix[index]
            guard isFlag(character) else { continue }
            let flagBounds = cachedFlagBounds(for: character, font: flagFont)
            var attributes: [NSAttributedString.Key: Any] = [.font: flagFont]
            if !textBounds.isEmpty, !textBounds.isNull, !flagBounds.isEmpty, !flagBounds.isNull {
                // Emoji and text fonts have different ascenders and internal padding. Align their
                // visible glyphs rather than their nominal line boxes.
                attributes[.baselineOffset] = textBounds.midY - flagBounds.midY
            }
            let range = NSRange(index..<trimmedPrefix.index(after: index), in: trimmedPrefix)
            result.addAttributes(attributes, range: range)
        }
        return result
    }

    private static func cachedFlagFont(for basePointSize: CGFloat) -> NSFont {
        if let existing = flagFonts[basePointSize] { return existing }
        let created = NSFont.systemFont(ofSize: basePointSize * 1.15)
        flagFonts[basePointSize] = created
        return created
    }

    private static func cachedFlagBounds(for character: Character, font: NSFont) -> CGRect {
        let key = FlagKey(character: character, pointSize: font.pointSize)
        if let cached = flagBoundsCache[key] { return cached }
        let bounds = inkBounds(String(character), font: font)
        if flagBoundsCache.count >= maxCachedFlags {
            flagBoundsCache.removeAll(keepingCapacity: false)
        }
        flagBoundsCache[key] = bounds
        return bounds
    }

    private static func isFlag(_ character: Character) -> Bool {
        let scalars = character.unicodeScalars
        if scalars.count == 2, scalars.allSatisfy({ (0x1F1E6...0x1F1FF).contains($0.value) }) {
            return true // Country flags, e.g. 🇭🇰.
        }
        // White/black flags, including pride and subdivision sequences.
        return scalars.first.map { $0.value == 0x1F3F3 || $0.value == 0x1F3F4 } ?? false
    }

    private static func inkBounds(_ text: String, font: NSFont) -> CGRect {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        return CTLineGetImageBounds(line, nil)
    }
}
