import Foundation
import UIKit

/// What the message field is writing at the caret that may be an app or a connector: the words, where
/// they stand in the plain text, and where the caret is on screen, for the list that follows it.
struct MentionQuery: Equatable {
    /// The text the list matches: the words before the caret, or the keyboard's pending text (Pinyin
    /// before it commits, kana, Hangul jamo).
    var text: String
    /// The words the picked name replaces, in the plain text (UTF-16).
    var range: NSRange
    /// The caret, in the field's own visible coordinates (its scroll taken off). The list is placed
    /// from the field's frame in the composer's own coordinate space: window and global coordinates
    /// do not line up inside the iOS 26 safe-area bar the composer sits in, and the list landed in
    /// the field or under the keyboard (the owner, Nov 20 2026).
    var caret: CGRect
    /// The keyboard is still composing.
    var pending: Bool
    /// Written after @: every app and connector is offered, also with nothing typed yet.
    var explicit: Bool
}

/// One row of the mention list.
struct MentionMatch: Identifiable, Equatable {
    let capsule: AppCapsule
    /// What goes in the message: the app's name, or "@Notion".
    let insert: String
    var id: String { capsule.id + "|" + insert }
    var isConnector: Bool { capsule.isConnector }
    /// The name the row shows.
    var title: String { isConnector ? String(insert.dropFirst()) : insert }
}

/// Shared lexical boundaries, trigger extraction, and structured address detection (emails, URLs,
/// dotted domains, and paths) used by live mention search, app picker completion, inline capsule
/// segmentation, and send-time connector mention parsing.
enum MentionLexicon {
    /// A single resolved explicit (`@...`) or implicit spaced-script mention trigger at the caret.
    struct Trigger: Equatable {
        /// Full range replaced when picking a match (includes leading `@` for explicit mentions).
        let range: Range<String.Index>
        /// Query text without the leading `@`.
        let text: String
        let explicit: Bool
    }

    /// Precomputed token and address index for a string (`O(n)` build, `O(log k)` per lookup),
    /// preventing quadratic rescans across long inputs and non-monotonic multi-handle connector scans.
    struct ScanContext {
        struct URLSpan {
            let range: Range<String.Index>
            let pathStart: String.Index?
        }

        struct StructuredLocalToken {
            let range: Range<String.Index>
            let trimmed: Range<String.Index>
            let allowsExactExplicit: Bool
            let allowsExactBrand: Bool
        }

        let text: String
        private let hasAddressPunctuation: Bool
        private var built = false
        private var quotedEmailRanges: [Range<String.Index>] = []
        private var rfcEmailRanges: [Range<String.Index>] = []
        private var urlSpans: [URLSpan] = []
        private var pathSpans: [Range<String.Index>] = []
        private var allLocalTokens: [Range<String.Index>] = []
        private var structuredLocalTokens: [StructuredLocalToken] = []
        private var cachedUnspacedRun: (range: Range<String.Index>, blocked: Bool)?

        init(_ text: String) {
            self.text = text
            self.hasAddressPunctuation = text.unicodeScalars.contains { scalar in
                scalar == "@" || scalar == "." || scalar == "/" || scalar == ":" || scalar == "\""
            }
        }

        private mutating func ensureBuilt() {
            guard !built else { return }
            built = true
            guard hasAddressPunctuation else { return }
            buildQuotedEmailRanges()
            buildRFCEmailRanges()
            buildURLSpans()
            buildPathSpans()
            buildLocalTokenIndex()
        }

        private mutating func buildQuotedEmailRanges() {
            var openQuote: String.Index?
            var lineStart = text.startIndex
            var idx = text.startIndex
            while idx < text.endIndex {
                let ch = text[idx]
                if ch.isNewline {
                    openQuote = nil
                    lineStart = text.index(after: idx)
                    idx = text.index(after: idx)
                    continue
                }
                if ch == "\"", !MentionLexicon.isEscaped(at: idx, in: text, lineStart: lineStart) {
                    if let open = openQuote {
                        let after = text.index(after: idx)
                        openQuote = nil
                        if after < text.endIndex, text[after] == "@" {
                            let domainEnd = quotedEmailDomainEnd(from: text.index(after: after))
                            quotedEmailRanges.append(open..<domainEnd)
                            idx = domainEnd
                            continue
                        }
                        idx = after
                        continue
                    } else {
                        openQuote = idx
                    }
                }
                idx = text.index(after: idx)
            }
        }

        private func quotedEmailDomainEnd(from domainStart: String.Index) -> String.Index {
            var end = domainStart
            if end < text.endIndex, text[end] == "[",
               let afterIPv6 = MentionLexicon.skipIPv6Literal(from: end, in: text[...]) {
                end = afterIPv6
            }
            var allowUnspaced = true
            while end < text.endIndex {
                let ch = text[end]
                if ch.unicodeScalars.allSatisfy({ MentionLexicon.isWhitespaceBoundary($0) || MentionLexicon.isOuterWrapper($0) }) {
                    break
                }
                if ch.unicodeScalars.allSatisfy(CapsuleText.isUnspaced) {
                    guard allowUnspaced else { break }
                    end = text.index(after: end)
                    continue
                }
                allowUnspaced = (ch == ".")
                end = text.index(after: end)
            }
            return end
        }

        private mutating func buildRFCEmailRanges() {
            func isClauseBreak(_ ch: Character) -> Bool {
                ch.unicodeScalars.allSatisfy {
                    MentionLexicon.isWhitespaceBoundary($0)
                        || CapsuleText.isUnspaced($0)
                        || MentionLexicon.isCJKPunctuation($0)
                        || $0 == "," || $0 == ";" || $0 == "(" || $0 == ")"
                        || $0 == "[" || $0 == "]" || $0 == "<" || $0 == ">"
                }
            }
            var idx = text.startIndex
            while idx < text.endIndex {
                while idx < text.endIndex, isClauseBreak(text[idx]) {
                    idx = text.index(after: idx)
                }
                guard idx < text.endIndex else { break }
                let clauseStart = idx
                var hasAt = false
                while idx < text.endIndex, !isClauseBreak(text[idx]) {
                    if text[idx] == "@" { hasAt = true }
                    idx = text.index(after: idx)
                }
                guard hasAt else { continue }
                var token = MentionLexicon.trimTrailingSentencePunctuation(text[clauseStart..<idx])
                while token.count >= 2,
                      let first = token.first, let last = token.last,
                      (first == "'" && last == "'") || (first == "`" && last == "`")
                        || (first == "\"" && last == "\"") || (first == "{" && last == "}") {
                    token = token.dropFirst().dropLast()
                }
                guard token.first != "@",
                      let atIdx = token.lastIndex(of: "@"),
                      atIdx > token.startIndex else {
                    continue
                }
                let localPart = token[..<atIdx]
                if !localPart.isEmpty,
                   localPart.unicodeScalars.allSatisfy(MentionLexicon.isFullRFC5322LocalScalar),
                   localPart.unicodeScalars.contains(where: MentionLexicon.isLatinWordScalar) {
                    rfcEmailRanges.append(token.startIndex..<token.endIndex)
                }
            }
        }

        private mutating func buildURLSpans() {
            func isWSOrCJKPunct(_ ch: Character) -> Bool {
                ch.unicodeScalars.allSatisfy {
                    MentionLexicon.isWhitespaceBoundary($0) || MentionLexicon.isCJKPunctuation($0)
                }
            }
            func isSegmentSeparator(_ ch: Character) -> Bool {
                ch.unicodeScalars.allSatisfy {
                    CapsuleText.isUnspaced($0) || MentionLexicon.isOuterWrapper($0)
                }
            }

            var idx = text.startIndex
            while idx < text.endIndex {
                while idx < text.endIndex, isWSOrCJKPunct(text[idx]) {
                    idx = text.index(after: idx)
                }
                guard idx < text.endIndex else { break }
                let chunkStart = idx
                var hasDelim = false
                while idx < text.endIndex, !isWSOrCJKPunct(text[idx]) {
                    let ch = text[idx]
                    if ch == "/" || ch == "?" || ch == "#" { hasDelim = true }
                    idx = text.index(after: idx)
                }
                guard hasDelim else { continue }

                let chunk = text[chunkStart..<idx]
                var cursor = chunk.startIndex
                while cursor < chunk.endIndex {
                    while cursor < chunk.endIndex, isSegmentSeparator(chunk[cursor]) {
                        cursor = chunk.index(after: cursor)
                    }
                    guard cursor < chunk.endIndex else { break }

                    var segEnd = cursor
                    while segEnd < chunk.endIndex, !isSegmentSeparator(chunk[segEnd]) {
                        segEnd = chunk.index(after: segEnd)
                    }

                    if let start = MentionLexicon.urlStartInfo(in: chunk[cursor..<segEnd]) {
                        var scan = start.bodyStart
                        var pathStart: String.Index? = start.isPathDelimiter ? start.bodyStart : nil
                        var allowUnspacedInAuthority = start.hasScheme

                        // Skip RFC 3986 userinfo (e.g. `user;tag@`) once per scheme URL so legal
                        // userinfo punctuation such as `;` or `,` does not end the authority early.
                        if start.hasScheme,
                           let userinfoAt = MentionLexicon.userinfoAtIndex(from: scan, in: chunk) {
                            scan = chunk.index(after: userinfoAt)
                            allowUnspacedInAuthority = true
                        }

                        while scan < chunk.endIndex {
                            let ch = chunk[scan]
                            if ch == "/" || ch == "?" || ch == "#" {
                                if pathStart == nil { pathStart = scan }
                            } else if pathStart == nil {
                                // Support RFC 3986 bracketed IPv6 literals anywhere in the authority
                                // (with or without userinfo, e.g. `https://user@[2001:db8::1]/...`).
                                if start.hasScheme, ch == "[",
                                   let afterBracket = MentionLexicon.skipIPv6Literal(from: scan, in: chunk) {
                                    allowUnspacedInAuthority = false
                                    scan = afterBracket
                                    continue
                                }
                                // Support internationalized and mixed-script domain labels inside a scheme
                                // authority while still terminating before unspaced prose glued after an
                                // ASCII host.
                                if start.hasScheme, ch.unicodeScalars.allSatisfy(CapsuleText.isUnspaced) {
                                    if allowUnspacedInAuthority {
                                        scan = chunk.index(after: scan)
                                        continue
                                    }
                                    var look = scan
                                    while look < chunk.endIndex,
                                          chunk[look].unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || $0 == "-" }) {
                                        look = chunk.index(after: look)
                                    }
                                    if look < chunk.endIndex {
                                        let next = chunk[look]
                                        if next == "." || next == "/" || next == "?" || next == "#" || next == ":" {
                                            scan = look
                                            continue
                                        }
                                    }
                                    break
                                }
                                if isSegmentSeparator(ch) {
                                    break
                                }
                                allowUnspacedInAuthority = (ch == "." || ch == "@")
                            }
                            scan = chunk.index(after: scan)
                        }
                        urlSpans.append(URLSpan(range: start.start..<scan, pathStart: pathStart))
                        cursor = scan < chunk.endIndex ? chunk.index(after: scan) : scan
                    } else {
                        cursor = segEnd
                    }
                }
            }
        }

        private mutating func buildPathSpans() {
            func isChunkBreak(_ ch: Character) -> Bool {
                ch.unicodeScalars.allSatisfy {
                    MentionLexicon.isWhitespaceBoundary($0)
                        || MentionLexicon.isCJKPunctuation($0)
                        || $0 == "," || $0 == ";" || $0 == "\"" || $0 == "'" || $0 == "`"
                }
            }
            func isLeadingBracket(_ ch: Character) -> Bool {
                ch == "(" || ch == "[" || ch == "{" || ch == "<"
            }
            var idx = text.startIndex
            while idx < text.endIndex {
                while idx < text.endIndex, isChunkBreak(text[idx]) {
                    idx = text.index(after: idx)
                }
                guard idx < text.endIndex else { break }
                var tokenStart = idx
                while tokenStart < text.endIndex, isLeadingBracket(text[tokenStart]) {
                    tokenStart = text.index(after: tokenStart)
                }
                var firstSlash: String.Index?
                var allSlashesIntroduceAt = true
                idx = tokenStart
                while idx < text.endIndex, !isChunkBreak(text[idx]) {
                    if text[idx] == "/" {
                        if firstSlash == nil { firstSlash = idx }
                        let next = text.index(after: idx)
                        if next >= text.endIndex || text[next] != "@" {
                            allSlashesIntroduceAt = false
                        }
                    }
                    idx = text.index(after: idx)
                }
                guard let slash = firstSlash else { continue }
                let token = text[tokenStart..<idx]
                if token.contains("://") { continue }
                if token.first == "@", allSlashesIntroduceAt { continue }

                let startsWithPrefix = (token.hasPrefix("/") && token.count > 1)
                    || (token.hasPrefix("./") && token.count > 2)
                    || (token.hasPrefix("../") && token.count > 3)
                    || (token.hasPrefix("~/") && token.count > 2)
                if startsWithPrefix {
                    pathSpans.append(tokenStart..<idx)
                    continue
                }
                let afterFirstSlash = text.index(after: slash)
                guard slash > tokenStart, afterFirstSlash < idx else { continue }
                var spanStart = tokenStart
                let charBeforeSlash = text[text.index(before: slash)]
                if !charBeforeSlash.unicodeScalars.allSatisfy(CapsuleText.isUnspaced) {
                    spanStart = slash
                    while spanStart > tokenStart {
                        let prev = text.index(before: spanStart)
                        if text[prev].unicodeScalars.allSatisfy(CapsuleText.isUnspaced) || isLeadingBracket(text[prev]) {
                            break
                        }
                        spanStart = prev
                    }
                }
                pathSpans.append(spanStart..<idx)
            }
        }

        private mutating func buildLocalTokenIndex() {
            var idx = text.startIndex
            while idx < text.endIndex {
                while idx < text.endIndex, MentionLexicon.isLocalTokenBreak(text[idx]) {
                    idx = text.index(after: idx)
                }
                guard idx < text.endIndex else { break }
                let start = idx
                while idx < text.endIndex, !MentionLexicon.isLocalTokenBreak(text[idx]) {
                    idx = text.index(after: idx)
                }
                let run = start..<idx
                allLocalTokens.append(run)
                let slice = text[run]
                if MentionLexicon.isStructuredAddressToken(slice) {
                    let trimmed = MentionLexicon.trimTrailingSentencePunctuation(slice)
                    let noSchemeOrAt = !MentionLexicon.hasURLScheme(trimmed) && !MentionLexicon.hasNonBoundaryAt(trimmed)
                    let allowsExactBrand = noSchemeOrAt && !trimmed.contains("/") && !trimmed.contains(":")
                    structuredLocalTokens.append(StructuredLocalToken(
                        range: run,
                        trimmed: trimmed.startIndex..<trimmed.endIndex,
                        allowsExactExplicit: noSchemeOrAt,
                        allowsExactBrand: allowsExactBrand
                    ))
                }
            }
        }

        mutating func isInsideQuotedEmailLocalPart(_ range: Range<String.Index>) -> Bool {
            guard hasAddressPunctuation else { return false }
            ensureBuilt()
            return Self.containsRange(range, in: quotedEmailRanges)
        }

        mutating func isInsideRFCEmail(_ range: Range<String.Index>) -> Bool {
            guard hasAddressPunctuation else { return false }
            ensureBuilt()
            return Self.containsRange(range, in: rfcEmailRanges)
        }

        mutating func isInsideURLContinuation(_ range: Range<String.Index>) -> Bool {
            guard hasAddressPunctuation else { return false }
            ensureBuilt()
            guard !urlSpans.isEmpty else { return false }
            guard let span = Self.findContaining(range.lowerBound, in: urlSpans, key: \.range) else { return false }
            return span.range.lowerBound < range.lowerBound && range.upperBound <= span.range.upperBound
        }

        mutating func isInsidePathSpan(_ range: Range<String.Index>) -> Bool {
            guard hasAddressPunctuation else { return false }
            ensureBuilt()
            return Self.containsRange(range, in: pathSpans)
        }

        mutating func structuredLocalToken(covering range: Range<String.Index>) -> StructuredLocalToken? {
            guard hasAddressPunctuation else { return nil }
            ensureBuilt()
            guard let entry = Self.findContaining(range.lowerBound, in: structuredLocalTokens, key: \.range),
                  range.upperBound <= entry.range.upperBound else {
                return nil
            }
            return entry
        }

        mutating func localTokenEnding(at index: String.Index) -> Range<String.Index>? {
            guard hasAddressPunctuation else { return nil }
            ensureBuilt()
            guard !allLocalTokens.isEmpty else { return nil }
            var lo = 0
            var hi = allLocalTokens.count
            while lo < hi {
                let mid = (lo + hi) >> 1
                if allLocalTokens[mid].upperBound < index {
                    lo = mid + 1
                } else {
                    hi = mid
                }
            }
            guard lo < allLocalTokens.count, allLocalTokens[lo].upperBound == index else { return nil }
            return allLocalTokens[lo]
        }

        mutating func localTokenStarting(at index: String.Index) -> Range<String.Index>? {
            guard hasAddressPunctuation else { return nil }
            ensureBuilt()
            guard !allLocalTokens.isEmpty else { return nil }
            var lo = 0
            var hi = allLocalTokens.count
            while lo < hi {
                let mid = (lo + hi) >> 1
                if allLocalTokens[mid].lowerBound < index {
                    lo = mid + 1
                } else {
                    hi = mid
                }
            }
            guard lo < allLocalTokens.count, allLocalTokens[lo].lowerBound == index else { return nil }
            return allLocalTokens[lo]
        }

        mutating func isUnspacedInsideStructuredAddress(_ range: Range<String.Index>) -> Bool {
            guard hasAddressPunctuation else { return false }
            if isInsideURLContinuation(range) || isInsideQuotedEmailLocalPart(range) || isInsidePathSpan(range) {
                return true
            }

            if let cached = cachedUnspacedRun,
               range.lowerBound >= cached.range.lowerBound,
               range.upperBound <= cached.range.upperBound {
                return cached.blocked
            }

            var cjkStart = range.lowerBound
            while cjkStart > text.startIndex {
                let prev = text.index(before: cjkStart)
                guard text[prev].unicodeScalars.allSatisfy(CapsuleText.isUnspaced) else { break }
                cjkStart = prev
            }
            var cjkEnd = range.lowerBound
            while cjkEnd < text.endIndex, text[cjkEnd].unicodeScalars.allSatisfy(CapsuleText.isUnspaced) {
                cjkEnd = text.index(after: cjkEnd)
            }
            guard cjkStart < cjkEnd else { return false }
            let run = cjkStart..<cjkEnd
            let blocked = evaluateUnspacedRunBlocked(run)
            cachedUnspacedRun = (run, blocked)
            return blocked
        }

        private mutating func evaluateUnspacedRunBlocked(_ run: Range<String.Index>) -> Bool {
            if isInsideQuotedEmailLocalPart(run) { return true }

            if run.lowerBound > text.startIndex,
               let beforeRange = localTokenEnding(at: run.lowerBound) {
                let beforeLocal = text[beforeRange]
                if beforeLocal.hasSuffix("://"), MentionLexicon.hasURLScheme(beforeLocal) { return true }
                if beforeLocal.last == "@" {
                    let atIdx = text.index(before: run.lowerBound)
                    if !MentionLexicon.isMentionBoundaryBefore(atIdx, in: text) { return true }
                }
                if beforeLocal.last == "." {
                    let stem = beforeLocal.dropLast()
                    let bareStem = stem.first == "@" ? stem.dropFirst() : stem
                    if !stem.isEmpty {
                        if MentionLexicon.hasURLScheme(stem)
                            || MentionLexicon.hasNonBoundaryAt(stem)
                            || MentionLexicon.isDottedHostOrURL(stem)
                            || MentionLexicon.isDomainLabel(bareStem) {
                            return true
                        }
                    } else if beforeRange.lowerBound > text.startIndex {
                        let prevBeforeDot = text[text.index(before: beforeRange.lowerBound)]
                        if prevBeforeDot.unicodeScalars.allSatisfy(CapsuleText.isUnspaced) {
                            return true
                        }
                    }
                }
                if beforeLocal.last == "/" {
                    let slashAtTokenStart = beforeRange.lowerBound == text.startIndex
                        || text[text.index(before: beforeRange.lowerBound)].unicodeScalars.allSatisfy(MentionLexicon.isWhitespaceBoundary)
                    if beforeLocal.count > 1 || slashAtTokenStart {
                        return true
                    }
                }
            }

            if run.upperBound < text.endIndex,
               let afterRange = localTokenStarting(at: run.upperBound) {
                let afterLocal = text[afterRange]
                if afterLocal.first == "@", afterLocal.count > 1 { return true }
                if afterLocal.first == "." {
                    let afterDotIndex = text.index(after: run.upperBound)
                    if afterDotIndex < text.endIndex,
                       let firstScalar = text[afterDotIndex].unicodeScalars.first,
                       CharacterSet.alphanumerics.contains(firstScalar) {
                        return true
                    }
                }
            }
            return false
        }

        private static func containsRange(_ target: Range<String.Index>, in ranges: [Range<String.Index>]) -> Bool {
            guard let match = findContaining(target.lowerBound, in: ranges, key: { $0 }) else { return false }
            return target.upperBound <= match.upperBound
        }

        private static func findContaining<T>(
            _ point: String.Index,
            in items: [T],
            key: (T) -> Range<String.Index>
        ) -> T? {
            guard !items.isEmpty else { return nil }
            var lo = 0
            var hi = items.count
            while lo < hi {
                let mid = (lo + hi) >> 1
                if key(items[mid]).lowerBound <= point {
                    lo = mid + 1
                } else {
                    hi = mid
                }
            }
            let idx = lo - 1
            guard idx >= 0 else { return nil }
            let candidate = items[idx]
            let r = key(candidate)
            return point >= r.lowerBound && point < r.upperBound ? candidate : nil
        }
    }

    private struct URLStartInfo {
        let start: String.Index
        let bodyStart: String.Index
        let hasScheme: Bool
        let isPathDelimiter: Bool
    }

    /// Whitespace, newlines, and attachment placeholders that always separate tokens.
    static func isWhitespaceBoundary(_ scalar: Unicode.Scalar) -> Bool {
        CharacterSet.whitespacesAndNewlines.contains(scalar) || scalar.value == 0xFFFC
    }

    /// Letters and digits of spaced scripts (excludes CJK, kana, and Hangul).
    static func isLatinWordScalar(_ scalar: Unicode.Scalar) -> Bool {
        CharacterSet.alphanumerics.contains(scalar) && !CapsuleText.isUnspaced(scalar)
    }

    /// Characters allowed in an unquoted RFC 5322 email local-part (`atext` + `.`) or `@`,
    /// excluding prose wrappers (`'`, `` ` ``, `{`, `}`) which are handled separately inside
    /// clause-level email detection so ordinary quoted mentions stay valid.
    private static func isStrictEmailLocalScalar(_ scalar: Unicode.Scalar) -> Bool {
        if isLatinWordScalar(scalar) { return true }
        switch scalar {
        case "@", ".", "_", "+", "-", "%", "!", "#", "$", "&", "*", "=", "?", "^", "~", "|":
            return true
        default:
            return false
        }
    }

    /// Full RFC 5322 unquoted local-part `atext` + `.` set (never includes `@`).
    fileprivate static func isFullRFC5322LocalScalar(_ scalar: Unicode.Scalar) -> Bool {
        if scalar == "@" { return false }
        if isStrictEmailLocalScalar(scalar) { return true }
        switch scalar {
        case "'", "`", "{", "}", "/":
            return true
        default:
            return false
        }
    }

    /// Wrapper and clause punctuation that can enclose or separate tokens outside a URL.
    static func isOuterWrapper(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "(", ")", "[", "]", "{", "}", "<", ">", "\"", "'", "`", ",", ";":
            true
        default:
            isCJKPunctuation(scalar)
        }
    }

    private static func isTrailingSentencePunctuation(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case ".", ",", ";", ":", "!", "?", ")", "]", "}", ">", "\"", "'", "`":
            true
        default:
            isCJKPunctuation(scalar)
        }
    }

    fileprivate static func isCJKPunctuation(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3000...0x303F, 0xFF01...0xFF0F, 0xFF1A...0xFF20, 0xFF3B...0xFF40, 0xFF5B...0xFF65,
             0x2018...0x201F, 0x2026, 0x2014:
            true
        default:
            false
        }
    }

    fileprivate static func isLocalTokenBreak(_ character: Character) -> Bool {
        !character.unicodeScalars.allSatisfy { scalar in
            isStrictEmailLocalScalar(scalar) || scalar == "/" || scalar == ":"
        }
    }

    fileprivate static func isEscaped(at index: String.Index, in text: String, lineStart: String.Index) -> Bool {
        var backslashes = 0
        var idx = index
        while idx > lineStart {
            let prev = text.index(before: idx)
            guard text[prev] == "\\" else { break }
            backslashes += 1
            idx = prev
        }
        return backslashes % 2 == 1
    }

    /// Resolves `before.utf16.count` into a valid `Character` boundary in `full`, or `nil` if the
    /// caret splits a grapheme cluster (for example base character + combining mark).
    static func caretIndex(before: String, in full: String, hasAfter: Bool) -> String.Index? {
        if !hasAfter { return full.endIndex }
        let utf16Pos = full.utf16.index(full.utf16.startIndex, offsetBy: before.utf16.count)
        return utf16Pos.samePosition(in: full)
    }

    /// Whether `@` at `index` sits at a valid leading boundary for an explicit `@Mention`.
    static func isMentionBoundaryBefore(_ index: String.Index, in text: String) -> Bool {
        guard index > text.startIndex else { return true }
        return isMentionBoundaryBefore(index, in: text[...])
    }

    private static func isMentionBoundaryBefore(_ index: String.Index, in text: Substring) -> Bool {
        guard index > text.startIndex else { return true }
        let prev = text[text.index(before: index)]
        guard let scalar = prev.unicodeScalars.last else { return true }
        return !isStrictEmailLocalScalar(scalar)
    }

    /// Whether a mention or implicit spaced-script word can legally end at `index`.
    /// Rejects trailing `.` when immediately followed by any alphanumeric character (including
    /// internationalized domain labels), while still allowing trailing sentence punctuation.
    static func isMentionBoundaryAfter(_ index: String.Index, in text: String) -> Bool {
        guard index < text.endIndex else { return true }
        let next = text[index]
        guard let scalar = next.unicodeScalars.first else { return true }
        if scalar == "_" || scalar == "-" || scalar == "@" {
            return false
        }
        if scalar == "." {
            let afterDot = text.index(after: index)
            if afterDot < text.endIndex,
               let dotNext = text[afterDot].unicodeScalars.first,
               CharacterSet.alphanumerics.contains(dotNext) {
                return false
            }
            return true
        }
        return !isLatinWordScalar(scalar)
    }

    /// Whether an implicit spaced-script word can legally begin at `index`.
    static func isImplicitWordBoundaryBefore(_ index: String.Index, in text: String) -> Bool {
        guard index > text.startIndex else { return true }
        let prev = text[text.index(before: index)]
        guard let scalar = prev.unicodeScalars.last else { return true }
        if isLatinWordScalar(scalar) { return false }
        switch scalar {
        case "@", ".", "_", "-", "+", "%", ":", "#", "?", "&", "=", "/", "|", "!", "$", "*", "^", "~":
            return false
        default:
            return true
        }
    }

    /// Single shared trigger extractor for explicit `@...` and implicit 3+ character spaced-script
    /// queries at `caret` in `full`. Used by both `MentionSearch.query` and `AppPickerCatalog.mentionState`.
    static func trigger(in full: String, caret: String.Index) -> Trigger? {
        var context = ScanContext(full)
        return trigger(in: &context, caret: caret)
    }

    static func trigger(in context: inout ScanContext, caret: String.Index) -> Trigger? {
        let full = context.text
        guard caret > full.startIndex else { return nil }

        // "@" and what follows it, up to the caret, with no space or wrapper between.
        var cursor = caret
        while cursor > full.startIndex {
            let prev = full.index(before: cursor)
            guard full.utf16.distance(from: prev, to: caret) <= 32 else { break }
            let ch = full[prev]
            if ch == "@" {
                guard isMentionBoundaryBefore(prev, in: full) else { break }
                let span = prev..<caret
                let tailStart = full.index(after: prev)
                let tail = full[tailStart..<caret]
                if isInsideStructuredAddress(span, in: &context)
                    || hasDottedDomainSegment(in: tail)
                    || isExplicitTailPath(tail) {
                    return nil
                }
                if tailStart < caret,
                   tail.unicodeScalars.contains(where: CapsuleText.isUnspaced),
                   context.isUnspacedInsideStructuredAddress(tailStart..<caret) {
                    return nil
                }
                guard isMentionBoundaryAfter(caret, in: full) else {
                    return nil
                }
                return Trigger(range: span, text: String(tail), explicit: true)
            }
            if ch.unicodeScalars.allSatisfy({ isWhitespaceBoundary($0) || isOuterWrapper($0) }) {
                break
            }
            cursor = prev
        }

        // A word of a spaced script ending at the caret.
        var start = caret
        while start > full.startIndex {
            let prev = full.index(before: start)
            guard full[prev].unicodeScalars.allSatisfy(isLatinWordScalar) else { break }
            start = prev
        }
        if start < caret {
            let span = start..<caret
            guard !isInsideStructuredAddress(span, in: &context),
                  !isPrecededByStructuredUnspaced(start, in: &context),
                  isImplicitWordBoundaryBefore(start, in: full),
                  isMentionBoundaryAfter(caret, in: full) else {
                return nil
            }
            let word = String(full[span])
            return word.count >= 3 ? Trigger(range: span, text: word, explicit: false) : nil
        }

        return nil
    }

    /// True when `range` lies inside an email address (including RFC 5322 `atext` and quoted local
    /// parts), URL/URI, dotted domain/host, or path token.
    static func isInsideStructuredAddress(_ range: Range<String.Index>, in context: inout ScanContext) -> Bool {
        if context.isInsideQuotedEmailLocalPart(range) { return true }
        if context.isInsideRFCEmail(range) { return true }
        if context.isInsidePathSpan(range) { return true }
        if context.structuredLocalToken(covering: range) != nil { return true }
        return context.isInsideURLContinuation(range)
    }

    /// True when an unspaced-script span sits inside an email address, internationalized domain,
    /// relative/absolute path, or URL, while leaving ordinary unspaced text glued after a completed
    /// email or bare host unaffected.
    static func isUnspacedInsideStructuredAddress(_ range: Range<String.Index>, in context: inout ScanContext) -> Bool {
        context.isUnspacedInsideStructuredAddress(range)
    }

    /// True when `index` is immediately preceded by an unspaced-script character whose contiguous
    /// unspaced run belongs to a structured address (for example an email domain with mixed CJK/ASCII
    /// labels), while preserving ordinary CJK prose before spaced-script app names.
    static func isPrecededByStructuredUnspaced(_ index: String.Index, in context: inout ScanContext) -> Bool {
        let text = context.text
        guard index > text.startIndex else { return false }
        let prev = text.index(before: index)
        guard text[prev].unicodeScalars.allSatisfy(CapsuleText.isUnspaced) else { return false }
        return context.isUnspacedInsideStructuredAddress(prev..<index)
    }

    /// Whether `range` (a `@Handle` span) is a standalone explicit mention rather than part of an
    /// email address (including quoted and RFC 5322 `atext` local parts), URL (including IPv6),
    /// dotted domain, or longer identifier.
    static func isValidExplicitMention(_ range: Range<String.Index>, in context: inout ScanContext) -> Bool {
        let text = context.text
        guard isMentionBoundaryBefore(range.lowerBound, in: text),
              isMentionBoundaryAfter(range.upperBound, in: text),
              !context.isInsideQuotedEmailLocalPart(range),
              !context.isInsideRFCEmail(range),
              !context.isInsidePathSpan(range),
              !context.isInsideURLContinuation(range) else {
            return false
        }
        if let entry = context.structuredLocalToken(covering: range) {
            return entry.allowsExactExplicit && entry.trimmed == range
        }
        return true
    }

    /// Whether a matched spaced-script app name at `range` should render as an inline capsule.
    /// Rejects all matches embedded inside emails, URLs, paths, or larger/IDN dotted domains, while
    /// intentionally allowing exact standalone dotted catalog brand names (such as "Trip.com" and
    /// "Ele.me") so picking them from the mention list or answer chips still renders their capsule.
    static func isValidImplicitAppCapsule(_ range: Range<String.Index>, in context: inout ScanContext) -> Bool {
        let text = context.text
        guard isMentionBoundaryAfter(range.upperBound, in: text),
              !isPrecededByStructuredUnspaced(range.lowerBound, in: &context),
              !context.isInsideQuotedEmailLocalPart(range),
              !context.isInsideRFCEmail(range),
              !context.isInsidePathSpan(range),
              !context.isInsideURLContinuation(range) else {
            return false
        }
        if let entry = context.structuredLocalToken(covering: range) {
            return entry.allowsExactBrand && entry.trimmed == range
        }
        return true
    }

    /// Lexical check for email addresses (complete or in progress), URLs/URIs, dotted domains/hosts,
    /// and paths without relying on a hardcoded TLD list.
    static func isStructuredAddressToken(_ rawToken: Substring) -> Bool {
        let token = trimTrailingSentencePunctuation(rawToken)
        guard !token.isEmpty else { return false }

        if hasURLScheme(token) { return true }
        if hasNonBoundaryAt(token) { return true }

        if token.first == "@" {
            let tail = token.dropFirst()
            guard !tail.isEmpty else { return false }
            return hasURLScheme(tail)
                || isExplicitTailPath(tail)
                || isDottedHostOrURL(tail)
                || isHostPortURL(tail)
                || hasDottedDomainSegment(in: tail)
        }

        if isPathLike(token) { return true }
        if isDottedHostOrURL(token) { return true }
        if isHostPortURL(token) { return true }
        return false
    }

    /// True when `tail` contains a dot joined to alphanumeric characters on both sides (including
    /// internationalized domain labels).
    private static func hasDottedDomainSegment(in tail: Substring) -> Bool {
        var idx = tail.startIndex
        while idx < tail.endIndex {
            if tail[idx] == ".", idx > tail.startIndex {
                let before = tail.index(before: idx)
                let after = tail.index(after: idx)
                if after < tail.endIndex,
                   let prevScalar = tail[before].unicodeScalars.last,
                   let nextScalar = tail[after].unicodeScalars.first,
                   CharacterSet.alphanumerics.contains(prevScalar),
                   CharacterSet.alphanumerics.contains(nextScalar) {
                    return true
                }
            }
            idx = tail.index(after: idx)
        }
        return false
    }

    fileprivate static func trimTrailingSentencePunctuation(_ token: Substring) -> Substring {
        var end = token.endIndex
        while end > token.startIndex {
            let prev = token.index(before: end)
            guard token[prev].unicodeScalars.allSatisfy(isTrailingSentencePunctuation) else { break }
            end = prev
        }
        return token[..<end]
    }

    fileprivate static func hasURLScheme(_ token: Substring) -> Bool {
        if schemeSpan(in: token) != nil {
            return true
        }
        if let mailto = token.range(of: "mailto:", options: [.anchored, .caseInsensitive]),
           mailto.upperBound < token.endIndex {
            return true
        }
        return false
    }

    /// Finds an RFC 3986 `scheme://` span inside `slice`, allowing assignment punctuation such as
    /// `url=https://...` or `URL:https://...` immediately before the scheme.
    private static func schemeSpan(in slice: Substring) -> (schemeStart: String.Index, bodyStart: String.Index)? {
        guard let sep = slice.range(of: "://") else { return nil }
        var start = sep.lowerBound
        while start > slice.startIndex {
            let prev = slice.index(before: start)
            guard let scalar = slice[prev].unicodeScalars.first,
                  slice[prev].unicodeScalars.count == 1,
                  ("a"..."z").contains(scalar)
                    || ("A"..."Z").contains(scalar)
                    || ("0"..."9").contains(scalar)
                    || scalar == "+" || scalar == "." || scalar == "-" else {
                break
            }
            start = prev
        }
        guard start < sep.lowerBound,
              let first = slice[start].unicodeScalars.first,
              ("a"..."z").contains(first) || ("A"..."Z").contains(first) else {
            return nil
        }
        return (start, sep.upperBound)
    }

    private static func urlStartInfo(in slice: Substring) -> URLStartInfo? {
        if let scheme = schemeSpan(in: slice) {
            return URLStartInfo(start: scheme.schemeStart, bodyStart: scheme.bodyStart, hasScheme: true, isPathDelimiter: false)
        }
        guard let delim = slice.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) else {
            return nil
        }
        let authority = slice[..<delim]
        guard !authority.isEmpty, isDottedHostAuthority(authority) else { return nil }
        return URLStartInfo(start: slice.startIndex, bodyStart: delim, hasScheme: false, isPathDelimiter: true)
    }

    /// Finds the `@` ending an RFC 3986 `userinfo` component directly after `scheme://`.
    /// Stops at `/`, `?`, `#`, whitespace, or non-userinfo characters so scanning stays O(n).
    fileprivate static func userinfoAtIndex(from start: String.Index, in chunk: Substring) -> String.Index? {
        var idx = start
        while idx < chunk.endIndex {
            let ch = chunk[idx]
            if ch == "@" {
                return idx > start ? idx : nil
            }
            guard ch.unicodeScalars.allSatisfy({ scalar in
                isLatinWordScalar(scalar)
                    || scalar == "-" || scalar == "." || scalar == "_" || scalar == "~"
                    || scalar == "%" || scalar == "!" || scalar == "$" || scalar == "&"
                    || scalar == "'" || scalar == "(" || scalar == ")" || scalar == "*"
                    || scalar == "+" || scalar == "," || scalar == ";" || scalar == "="
                    || scalar == ":"
            }) else {
                return nil
            }
            idx = chunk.index(after: idx)
        }
        return nil
    }

    /// Skips a bracketed RFC 3986 IPv6 address literal `[...]` starting at `openBracket`.
    fileprivate static func skipIPv6Literal(from openBracket: String.Index, in chunk: Substring) -> String.Index? {
        var idx = chunk.index(after: openBracket)
        var hasColon = false
        while idx < chunk.endIndex {
            let ch = chunk[idx]
            if ch == "]" {
                return hasColon ? chunk.index(after: idx) : nil
            }
            guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return nil }
            if scalar == ":" {
                hasColon = true
            } else if !(("0"..."9").contains(scalar)
                || ("a"..."f").contains(scalar) || ("A"..."F").contains(scalar)
                || ("g"..."z").contains(scalar) || ("G"..."Z").contains(scalar)
                || scalar == "." || scalar == "%" || scalar == "-") {
                return nil
            }
            idx = chunk.index(after: idx)
        }
        return nil
    }

    fileprivate static func hasNonBoundaryAt(_ token: Substring) -> Bool {
        var idx = token.startIndex
        while idx < token.endIndex {
            if token[idx] == "@", idx > token.startIndex {
                let prev = token[token.index(before: idx)]
                // Allow slash-separated explicit mentions such as `@Acme/@Linear`; treat any
                // other non-leading `@` inside the local token as an email or non-mention token.
                if !(prev == "/" && token.first == "@") {
                    return true
                }
            }
            idx = token.index(after: idx)
        }
        return false
    }

    /// True for slash-separated absolute, home-relative, or relative path tokens.
    private static func isPathLike(_ token: Substring) -> Bool {
        if (token.hasPrefix("/") && token.count > 1)
            || (token.hasPrefix("./") && token.count > 2)
            || (token.hasPrefix("../") && token.count > 3)
            || (token.hasPrefix("~/") && token.count > 2) {
            return true
        }
        guard let slash = token.firstIndex(of: "/"),
              slash > token.startIndex,
              token.index(after: slash) < token.endIndex else {
            return false
        }
        return true
    }

    /// Path check for explicit `@` tails: rejects every slash unless it directly introduces
    /// another explicit `@Mention` (preserving `@Acme/@Linear` while rejecting `@Acme/file`).
    private static func isExplicitTailPath(_ tail: Substring) -> Bool {
        if tail.hasPrefix("/") || tail.hasPrefix("./") || tail.hasPrefix("../") || tail.hasPrefix("~/") {
            return true
        }
        var idx = tail.startIndex
        while idx < tail.endIndex {
            if tail[idx] == "/" {
                let afterSlash = tail.index(after: idx)
                guard afterSlash < tail.endIndex, tail[afterSlash] == "@" else {
                    return true
                }
            }
            idx = tail.index(after: idx)
        }
        return false
    }

    fileprivate static func isDottedHostOrURL(_ token: Substring) -> Bool {
        let authorityEnd = token.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? token.endIndex
        return isDottedHostAuthority(token[..<authorityEnd])
    }

    private static func isDottedHostAuthority(_ authority: Substring) -> Bool {
        let host = stripNumericPort(from: authority)
        guard host.contains(".") else { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else { return false }
        return labels.allSatisfy(isDomainLabel)
    }

    private static func isHostPortURL(_ token: Substring) -> Bool {
        let authorityEnd = token.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? token.endIndex
        let authority = token[..<authorityEnd]
        guard let colon = authority.lastIndex(of: ":") else { return false }
        let host = authority[..<colon]
        let port = authority[authority.index(after: colon)...]
        guard !host.isEmpty, !port.isEmpty,
              port.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) }) else {
            return false
        }
        return isDomainLabel(host)
    }

    private static func stripNumericPort(from authority: Substring) -> Substring {
        guard let colon = authority.lastIndex(of: ":") else { return authority }
        let port = authority[authority.index(after: colon)...]
        guard !port.isEmpty, port.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) }) else {
            return authority
        }
        return authority[..<colon]
    }

    fileprivate static func isDomainLabel(_ label: Substring) -> Bool {
        guard let first = label.unicodeScalars.first,
              let last = label.unicodeScalars.last,
              isLatinWordScalar(first),
              isLatinWordScalar(last) else {
            return false
        }
        return label.unicodeScalars.allSatisfy { isLatinWordScalar($0) || $0 == "-" || $0 == "_" }
    }
}

/// Finds the apps and connectors that fit what is being written. Pure text work: the field hands it
/// the text around the caret and where any pending composition starts.
enum MentionSearch {
    static let most = 6

    /// What the field is writing, and what fits it; nil when nothing does.
    static func query(before: String, after: String = "", pendingStart: Int?) -> (text: String, start: Int, explicit: Bool)? {
        guard !before.isEmpty else { return nil }
        let full = after.isEmpty ? before : before + after
        guard let caretIndex = MentionLexicon.caretIndex(before: before, in: full, hasAfter: !after.isEmpty) else {
            return nil
        }
        func utf16Offset(_ index: String.Index) -> Int {
            full.utf16.distance(from: full.utf16.startIndex, to: index)
        }
        var context = MentionLexicon.ScanContext(full)

        // Pending text: what the keyboard composes, as one query.
        if let pendingStart, pendingStart >= 0, pendingStart < before.utf16.count {
            let pendingUTF16 = full.utf16.index(full.utf16.startIndex, offsetBy: pendingStart)
            if let pendingIndex = pendingUTF16.samePosition(in: full), pendingIndex < caretIndex {
                let hasAtBefore = pendingIndex > full.startIndex && full[full.index(before: pendingIndex)] == "@"
                let startIndex = hasAtBefore ? full.index(before: pendingIndex) : pendingIndex
                let explicit = hasAtBefore && MentionLexicon.isMentionBoundaryBefore(startIndex, in: full)
                let pendingRange = pendingIndex..<caretIndex
                guard !MentionLexicon.isInsideStructuredAddress(startIndex..<caretIndex, in: &context),
                      MentionLexicon.isMentionBoundaryAfter(caretIndex, in: full) else {
                    return nil
                }
                if full[pendingRange].unicodeScalars.contains(where: CapsuleText.isUnspaced),
                   MentionLexicon.isUnspacedInsideStructuredAddress(pendingRange, in: &context) {
                    return nil
                }
                if MentionLexicon.isPrecededByStructuredUnspaced(pendingIndex, in: &context) {
                    return nil
                }
                if !explicit, !MentionLexicon.isImplicitWordBoundaryBefore(pendingIndex, in: full) {
                    return nil
                }
                let pending = String(full[pendingRange])
                return (pending, utf16Offset(explicit ? startIndex : pendingIndex), explicit)
            }
        }

        // Explicit @mention or implicit spaced-script word ending at the caret.
        if let found = MentionLexicon.trigger(in: &context, caret: caretIndex) {
            return (found.text, utf16Offset(found.range.lowerBound), found.explicit)
        }

        // A run of Chinese, Japanese or Korean: the longest end of it (at most 8 characters) that
        // starts a name, so "打开淘" asks about "淘".
        var run = caretIndex
        var count = 0
        while run > full.startIndex, count < 8 {
            let prev = full.index(before: run)
            guard full[prev].unicodeScalars.allSatisfy(CapsuleText.isUnspaced) else { break }
            run = prev
            count += 1
        }
        guard run < caretIndex, !MentionLexicon.isUnspacedInsideStructuredAddress(run..<caretIndex, in: &context) else {
            return nil
        }
        var from = run
        while from < caretIndex {
            let tail = String(full[from..<caretIndex])
            if !matches(tail, pending: false, explicit: false).isEmpty {
                return (tail, utf16Offset(from), false)
            }
            from = full.index(after: from)
        }
        return nil
    }

    /// The apps and connectors for a query, best first.
    static func matches(_ query: String, pending: Bool, explicit: Bool, limit: Int = most) -> [MentionMatch] {
        // The keyboard's syllable marks go: apostrophes, and every kind of space (Pinyin puts a six-per-em
        // space, U+2006, between syllables, so "tb" composing was "t b" and matched nothing).
        let typed = fold(String(String.UnicodeScalarView(query.unicodeScalars.filter {
            !CharacterSet.whitespacesAndNewlines.contains($0) && $0 != "'" && $0 != "\u{2019}"
        })))
        // Latin letters the keyboard is still composing are Pinyin (Zhuyin, Cangjie and kana compose
        // in their own script): they spell a Chinese name, not a Latin one, so only the Pinyin keys of Chinese
        // names match until the keyboard commits ("tai" no longer offers Tailscale over 太平洋保险).
        let spelling = pending && !typed.isEmpty && typed.unicodeScalars.allSatisfy { $0.isASCII && CharacterSet.letters.contains($0) }
        var scored: [(score: Int, match: MentionMatch)] = []
        let connectors = ConnectorCapsules.current
        for capsule in connectors {
            for name in capsule.names {
                let bare = fold(String(name.dropFirst()))
                if typed.isEmpty { scored.append((50, MentionMatch(capsule: capsule, insert: name))); break }
                if spelling, !name.unicodeScalars.contains(where: CapsuleText.isUnspaced) { continue }
                // After @ a connector comes before an app of the same start.
                if let score = score(bare, typed) { scored.append((score + (explicit ? 25 : 5), MentionMatch(capsule: capsule, insert: name))); break }
            }
        }
        if typed.isEmpty {
            // Nothing typed after @: the recent ones, then the connectors.
            let recent = MentionRecents.apps.prefix(most).map { MentionMatch(capsule: $0, insert: $0.name) }
            return Array((scored.map(\.match) + recent).prefix(limit))
        }
        for capsule in AppCapsule.catalog {
            var best: Int?
            // The name that matched, so 淘 typed in Chinese becomes 淘宝, not Taobao.
            var matched = capsule.name
            for name in capsule.names {
                let chinese = name.unicodeScalars.contains(where: CapsuleText.isUnspaced)
                if spelling, !chinese { continue }
                var keys = spelling ? [] : [fold(name)]
                if chinese { keys += Pinyin.keys(name) }
                for key in keys {
                    // A tie goes to the name in Poki's language: 大 is in 大众点评 and 大眾點評 alike, and
                    // with Poki in Traditional Chinese it is 大眾點評 that goes in, not the first listed.
                    guard let s = score(key, typed) else { continue }
                    if s > (best ?? -1) || (s == best && name == capsule.name) { best = s; matched = name }
                }
            }
            if let best {
                let recency = MentionRecents.rank(capsule.id).map { 20 - min($0, 19) } ?? 0
                // In the script it was typed in: the Chinese name for Chinese (or Pinyin) words, the
                // name shown in this language otherwise.
                let insert = matched.unicodeScalars.contains(where: CapsuleText.isUnspaced) ? matched : capsule.name
                scored.append((best + recency, MentionMatch(capsule: capsule, insert: insert)))
            }
        }
        var seen = Set<String>()
        return scored.sorted { $0.score > $1.score }.map(\.match).filter { seen.insert($0.capsule.id).inserted }.prefix(limit).map { $0 }
    }

    /// 100 for the whole name, 80 for its start, 60 for the start of one of its words, 30 inside it.
    private static func score(_ key: String, _ typed: String) -> Int? {
        guard !typed.isEmpty, !key.isEmpty else { return nil }
        if key == typed { return 100 }
        if key.hasPrefix(typed) { return 80 }
        if key.split(separator: " ").dropFirst().contains(where: { $0.hasPrefix(typed) }) { return 60 }
        if typed.count >= 3, key.contains(typed) { return 30 }
        return nil
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}

/// The Latin spellings a Chinese name is typed by on a Pinyin keyboard: whole ("taobao") and by
/// first letters ("tb"), so "taob" pending on the keyboard finds 淘宝 before it is chosen.
enum Pinyin {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: [String]] = [:]

    static func keys(_ name: String) -> [String] {
        if let hit = lock.withLock({ cache[name] }) { return hit }
        let latin = NSMutableString(string: name)
        CFStringTransform(latin as CFMutableString, nil, kCFStringTransformMandarinLatin, false)
        CFStringTransform(latin as CFMutableString, nil, kCFStringTransformStripCombiningMarks, false)
        let syllables = (latin as String).lowercased().split(separator: " ").map(String.init)
        let keys = [syllables.joined(), String(syllables.compactMap(\.first))]
        lock.withLock { cache[name] = keys }
        return keys
    }
}

/// The apps picked or written most recently, first: the attachment sheet's quick picks and the list
/// shown after a lone @.
enum MentionRecents {
    private static let key = "mentions.recent"
    static let most = 12

    static var ids: [String] { RecentAppPreferences.defaults.stringArray(forKey: key) ?? [] }

    static func rank(_ id: String) -> Int? { ids.firstIndex { $0.caseInsensitiveCompare(id) == .orderedSame } }

    static func used(_ id: String) {
        var list = ids.filter { $0.caseInsensitiveCompare(id) != .orderedSame }
        list.insert(id, at: 0)
        RecentAppPreferences.defaults.set(Array(list.prefix(most)), forKey: key)
    }

    /// Every app a sent message names.
    static func sent(_ text: String) {
        for case .app(let app, _) in CapsuleText.segments(text).reversed() where !app.isConnector { used(app.id) }
    }

    /// The recent apps that still make a capsule; with few yet, the apps installed here that Poki knows, then Apple's.
    static var apps: [AppCapsule] {
        let catalog = AppCapsule.catalog
        let byID = Dictionary(catalog.map { ($0.id.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
        var seen: Set<String> = []
        let recent = ids.compactMap { byID[$0.lowercased()] }.filter { seen.insert($0.id.lowercased()).inserted }
        if recent.count >= 4 { return recent }
        let installed = catalog.filter { app in !recent.contains(app) && DynamicApps.name(forID: app.id) != nil }
        // Apple's own apps are on every iPhone: they fill the rest when little else is known yet.
        let apple = catalog.filter { app in app.id.hasPrefix("com.apple.") && !recent.contains(app) && !installed.contains(app) }
        return Array((recent + installed + apple).prefix(most))
    }
}
