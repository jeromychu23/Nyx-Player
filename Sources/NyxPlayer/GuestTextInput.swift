import Foundation

/// Only the current preedit is local. The guest owns the committed document.
struct GuestTextInput {
    enum Commit: Equatable {
        case ignore, tooLong
        case text(String), paste(String)
    }

    private(set) var marked = ""
    private(set) var selection = NSRange(location: 0, length: 0)
    var markedRange: NSRange {
        NSRange(location: marked.isEmpty ? NSNotFound : 0, length: marked.utf16.count)
    }

    mutating func mark(_ text: String, selection: NSRange) {
        marked = text
        let length = text.utf16.count
        let start = min(max(0, selection.location), length)
        self.selection = NSRange(location: start, length: min(max(0, selection.length), length - start))
    }

    mutating func clear() { self = GuestTextInput() }

    mutating func commit(_ text: String, focused: Bool) -> Commit {
        clear()
        guard focused, !text.isEmpty else { return .ignore }
        guard text.utf8.count <= 16_384 else { return .tooLong }
        if text.utf8.count <= 4096, text.utf8.allSatisfy({ (32...126).contains($0) || $0 == 9 || $0 == 10 }) {
            return .text(text)
        }
        return .paste(text)
    }

    /// Keep hardware key events for games, navigation and shortcuts. AppKit
    /// encodes function keys as private-use scalars, not printable text.
    func shouldInterpret(_ characters: String?, inputMethod: Bool, shortcut: Bool) -> Bool {
        if !marked.isEmpty { return true }
        guard !shortcut, let first = characters?.unicodeScalars.first,
              !CharacterSet.controlCharacters.contains(first),
              !(0xF700...0xF8FF).contains(first.value) else { return false }
        return inputMethod || !first.isASCII
    }
}
