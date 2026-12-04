import Foundation

/// Rewrites text for the ear in code (no extra Claude call) right before TTS:
/// - Strips markdown, bullet points, and URLs
/// - Speaks prices and ranges naturally ("$55–$70" → "about fifty-five to seventy dollars")
/// - Spells numbers and percentages as words
/// - Keeps sentences short and focused: max 20 words per sentence, one idea per sentence.
@MainActor
enum SpeechTextFormatter {
    private static let maxWordsPerSentence = 20

    private static let spellOut: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .spellOut
        f.locale = Locale(identifier: "en_US")
        return f
    }()

    /// Formats a reply for spoken delivery without altering what is shown in the on-screen transcript.
    static func formatForEar(_ raw: String, languageCode: String = "en-US") -> String {
        var text = stripMarkdownAndLinks(raw)
        guard !text.isEmpty else { return "" }

        let isEnglish = languageCode.lowercased().hasPrefix("en")
        if isEnglish {
            text = rewritePriceRanges(text)
            text = rewriteSinglePrices(text)
            text = rewritePercentages(text)
            text = rewriteShorthand(text)
            text = rewriteStandaloneNumbers(text)
        }

        text = splitIntoShortSentences(text, maxWords: maxWordsPerSentence)
        return text
    }

    // MARK: - 1. Clean markdown & URLs

    private static func stripMarkdownAndLinks(_ input: String) -> String {
        var s = input
        // Remove bare URLs so TTS never spells out "h-t-t-p-s colon slash slash"
        s = replaceRegex(s, pattern: #"https?://\S+"#, with: "")
        // Convert markdown links [label](url) → label
        s = replaceRegex(s, pattern: #"\[([^\]]+)\]\([^\)]+\)"#, with: "$1")
        // Remove markdown emphasis/headings/code markers
        s = s.replacingOccurrences(of: "**", with: "")
        s = s.replacingOccurrences(of: "__", with: "")
        s = s.replacingOccurrences(of: "`", with: "")
        s = replaceRegex(s, pattern: #"(?m)^\s{0,3}#{1,6}\s+"#, with: "")
        s = replaceRegex(s, pattern: #"(?m)^\s*[-*•]\s+"#, with: "")
        // Normalize newlines into sentence breaks
        s = replaceRegex(s, pattern: #"\s*\n+\s*"#, with: ". ")
        s = replaceRegex(s, pattern: #"\.\s*\."#, with: ".")
        return collapseSpaces(s)
    }

    // MARK: - 2. Prices & currency

    /// Matches "$55–$70", "CA$55-70", "about $55 to $70", "€40–60", "£30-45"
    private static func rewritePriceRanges(_ input: String) -> String {
        let pattern = #"(?i)(?:(?:\b(?:about|around|roughly)\s+)|~\s*)?(CA\$|US\$|CAD\s*\$?|USD\s*\$?|\$|€|£)\s*(\d{1,5}(?:\.\d{1,2})?)\s*(?:–|—|-|\bto\b)\s*(?:CA\$|US\$|\$|€|£)?\s*(\d{1,5}(?:\.\d{1,2})?)(?:\s*(?:CAD|USD|EUR|GBP))?\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return input }
        let ns = input as NSString
        let matches = regex.matches(in: input, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return input }

        var result = input
        for match in matches.reversed() {
            guard let fullRange = Range(match.range, in: result),
                  let symRange = Range(match.range(at: 1), in: result),
                  let lowRange = Range(match.range(at: 2), in: result),
                  let highRange = Range(match.range(at: 3), in: result) else { continue }
            let symbol = String(result[symRange])
            let lowText = spellAmountNumber(String(result[lowRange]))
            let highText = spellAmountNumber(String(result[highRange]))
            let unit = currencyPlural(symbol)
            let replacement = "about \(lowText) to \(highText) \(unit)"
            result.replaceSubrange(fullRange, with: replacement)
        }
        return result
    }

    /// Matches "$55", "CA$49.95", "US$120", "€35", "£20"
    private static func rewriteSinglePrices(_ input: String) -> String {
        let pattern = #"(?i)(CA\$|US\$|\$|€|£)\s*(\d{1,6}(?:,\d{3})*(?:\.\d{1,2})?)(?:\s*(?:CAD|USD|EUR|GBP))?\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return input }
        let ns = input as NSString
        let matches = regex.matches(in: input, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return input }

        var result = input
        for match in matches.reversed() {
            guard let fullRange = Range(match.range, in: result),
                  let symRange = Range(match.range(at: 1), in: result),
                  let numRange = Range(match.range(at: 2), in: result) else { continue }
            let symbol = String(result[symRange])
            let rawNum = String(result[numRange]).replacingOccurrences(of: ",", with: "")
            let spoken = speakCurrencyAmount(rawNum, symbol: symbol)
            result.replaceSubrange(fullRange, with: spoken)
        }
        return result
    }

    private static func currencySingular(_ symbol: String) -> String {
        switch symbol.trimmingCharacters(in: .whitespaces).uppercased() {
        case "€": return "euro"
        case "£": return "pound"
        default: return "dollar"
        }
    }

    private static func currencyPlural(_ symbol: String) -> String {
        currencySingular(symbol) + "s"
    }

    private static func speakCurrencyAmount(_ raw: String, symbol: String) -> String {
        let parts = raw.split(separator: ".", maxSplits: 1).map(String.init)
        let whole = Int(parts[0]) ?? 0
        let cents = parts.count > 1 ? Int(parts[1].padding(toLength: 2, withPad: "0", startingAt: 0)) ?? 0 : 0
        let wholeWords = spellInteger(whole)
        let unit = whole == 1 ? currencySingular(symbol) : currencyPlural(symbol)
        if cents == 0 {
            return "\(wholeWords) \(unit)"
        }
        let centWords = spellInteger(cents)
        let subUnit = symbol == "£" ? (cents == 1 ? "penny" : "pence") : (cents == 1 ? "cent" : "cents")
        return "\(wholeWords) \(unit) and \(centWords) \(subUnit)"
    }

    // MARK: - 3. Percentages, shorthand & numbers as words

    private static func rewritePercentages(_ input: String) -> String {
        let pattern = #"(\d{1,3}(?:\.\d{1,2})?)\s*%"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return input }
        let ns = input as NSString
        let matches = regex.matches(in: input, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return input }
        var result = input
        for match in matches.reversed() {
            guard let full = Range(match.range, in: result),
                  let num = Range(match.range(at: 1), in: result) else { continue }
            let spoken = spellAmountNumber(String(result[num])) + " percent"
            result.replaceSubrange(full, with: spoken)
        }
        return result
    }

    private static func rewriteShorthand(_ input: String) -> String {
        var s = input
        s = replaceRegex(s, pattern: #"~\s*"#, with: "about ")
        s = replaceRegex(s, pattern: #"(?i)\bapprox\.\s*"#, with: "about ")
        s = replaceRegex(s, pattern: #"(?i)\bw/\s*"#, with: "with ")
        s = s.replacingOccurrences(of: " & ", with: " and ")
        s = replaceRegex(s, pattern: #"(?i)(\d)\s*cm\b"#, with: "$1 centimeters")
        s = replaceRegex(s, pattern: #"(?i)(\d)\s*oz\b"#, with: "$1 ounces")
        s = replaceRegex(s, pattern: #"(?i)(\d)\s*fps\b"#, with: "$1 frames per second")
        return s
    }

    /// Rewrites standalone numeric tokens (e.g. "20", "3.5", "1990s") into spoken words,
    /// while leaving RN/CA registry numbers and long ID codes easy to hear digit-by-digit.
    private static func rewriteStandaloneNumbers(_ input: String) -> String {
        let pattern = #"(?<![A-Za-z0-9/])\d{1,4}(?:\.\d{1,2})?(?![A-Za-z0-9/])"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return input }
        let ns = input as NSString
        let matches = regex.matches(in: input, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return input }

        var result = input
        for match in matches.reversed() {
            guard let full = Range(match.range, in: result) else { continue }
            let raw = String(result[full])
            // Check if preceded by "RN " or "CA " – speak digits naturally rather than "fifty-four thousand..."
            let prefixStart = result.index(full.lowerBound, offsetBy: -4, limitedBy: result.startIndex) ?? result.startIndex
            let before = result[prefixStart..<full.lowerBound].uppercased()
            let spoken: String
            if before.contains("RN") || before.contains("CA") {
                spoken = raw.map { spellInteger(Int(String($0)) ?? 0) }.joined(separator: " ")
            } else {
                spoken = spellAmountNumber(raw)
            }
            result.replaceSubrange(full, with: spoken)
        }
        return result
    }

    private static func spellAmountNumber(_ raw: String) -> String {
        let clean = raw.replacingOccurrences(of: ",", with: "")
        if clean.contains(".") {
            let parts = clean.split(separator: ".", maxSplits: 1).map(String.init)
            let whole = spellInteger(Int(parts[0]) ?? 0)
            let frac = parts[1].map { spellInteger(Int(String($0)) ?? 0) }.joined(separator: " ")
            return "\(whole) point \(frac)"
        }
        guard let value = Int(clean) else { return raw }
        return spellInteger(value)
    }

    private static func spellInteger(_ value: Int) -> String {
        spellOut.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    // MARK: - 4. One idea per sentence, max 20 words per sentence

    private static func splitIntoShortSentences(_ input: String, maxWords: Int) -> String {
        // Turn semicolons and spaced em/en dashes into separate ideas
        var normalized = input
            .replacingOccurrences(of: "; ", with: ". ")
            .replacingOccurrences(of: " — ", with: ". ")
            .replacingOccurrences(of: " – ", with: ". ")
            .replacingOccurrences(of: " - ", with: ". ")
        normalized = collapseSpaces(normalized)

        // Split existing sentences preserving end punctuation
        var rawSentences: [(text: String, end: Character)] = []
        var current = ""
        for ch in normalized {
            if ch == "." || ch == "!" || ch == "?" {
                let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { rawSentences.append((trimmed, ch)) }
                current = ""
            } else {
                current.append(ch)
            }
        }
        let leftover = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !leftover.isEmpty { rawSentences.append((leftover, ".")) }

        var finalSentences: [String] = []
        for item in rawSentences {
            let chunks = breakLongSentence(item.text, maxWords: maxWords)
            for (idx, chunk) in chunks.enumerated() {
                let cleaned = chunk.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",:")))
                guard !cleaned.isEmpty else { continue }
                let capitalized = cleaned.prefix(1).uppercased() + cleaned.dropFirst()
                let punctuation: Character = (idx == chunks.count - 1) ? item.end : "."
                finalSentences.append("\(capitalized)\(punctuation)")
            }
        }
        return finalSentences.joined(separator: " ")
    }

    /// Recursively splits any sentence exceeding `maxWords` at the cleanest clause boundary.
    private static func breakLongSentence(_ sentence: String, maxWords: Int) -> [String] {
        let words = sentence.split(whereSeparator: \.isWhitespace).map(String.init)
        guard words.count > maxWords else { return [sentence] }

        // Prefer splitting at a comma, colon, or conjunction between word 6 and maxWords
        let clauseWords: Set<String> = ["and", "but", "while", "because", "which", "though", "although", "however", "so"]
        let searchMin = min(6, maxWords - 1)
        let searchMax = min(maxWords, words.count - 2)
        let targetMid = min(words.count / 2, maxWords - 2)

        var bestSplit: Int?
        var bestDistance = Int.max

        if searchMin <= searchMax {
            for i in searchMin...searchMax {
                let prev = words[i - 1]
                let curr = words[i].lowercased()
                let isBoundary = prev.hasSuffix(",") || prev.hasSuffix(":") || clauseWords.contains(curr)
                if isBoundary {
                    let dist = abs(i - targetMid)
                    if dist < bestDistance {
                        bestDistance = dist
                        bestSplit = i
                    }
                }
            }
        }

        let splitIndex = bestSplit ?? maxWords
        var headWords = Array(words[..<splitIndex])
        var tailWords = Array(words[splitIndex...])

        // Drop a leading coordinating conjunction ("and", "but", "so") when starting a fresh sentence for natural ear flow
        if let firstTail = tailWords.first?.lowercased(), ["and", "but", "so"].contains(firstTail), tailWords.count > 2 {
            tailWords.removeFirst()
        }
        if let lastHead = headWords.last, lastHead.hasSuffix(",") || lastHead.hasSuffix(":") {
            headWords[headWords.count - 1] = String(lastHead.dropLast())
        }

        let head = headWords.joined(separator: " ")
        let tail = tailWords.joined(separator: " ")
        return [head] + breakLongSentence(tail, maxWords: maxWords)
    }

    private static func replaceRegex(_ input: String, pattern: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return input }
        let range = NSRange(input.startIndex..., in: input)
        return regex.stringByReplacingMatches(in: input, range: range, withTemplate: template)
    }

    private static func collapseSpaces(_ input: String) -> String {
        replaceRegex(input, pattern: #"\s{2,}"#, with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
