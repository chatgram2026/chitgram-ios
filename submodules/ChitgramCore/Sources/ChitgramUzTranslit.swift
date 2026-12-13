import Foundation

/// Uzbek Latin <-> Cyrillic, on the phone, by the spelling rules alone (no dictionary, no network); Android
/// `org.fenixuz.utils.UzTranslit`, ported line by line.
///
/// Half of Uzbekistan reads one alphabet more easily than the other, so a message can be read in the other one
/// (message menu) and what is typed can be turned into it before sending (the send button's long-press menu).
///
/// To Cyrillic, links, mentions, hashtags, commands and e-mail addresses are left as they are. The letter "ц" is never
/// produced ("ts" stays "тс"): telling "sotsial" from "o'tsa" needs a dictionary, and "тс" always reads right.
///
/// Works on UTF-16 units as Android's `Char`s do: every letter it changes is one unit, and the regular expression's
/// ranges are UTF-16 ranges.
public enum ChitgramUzTranslit {
    private static let apostrophes: Set<UInt16> = Set("'ʻʼ’‘`´ʹ".utf16)
    private static let cyrillicVowels: Set<UInt16> = Set("аеёиоуэюяўыАЕЁИОУЭЮЯЎЫ".utf16)
    private static let latinVowels: Set<UInt16> = Set("aeiouAEIOU".utf16)

    /// Links, e-mail addresses, mentions, hashtags, commands and bare domains (Android `KEEP`; `\w` spelled as Java's
    /// ASCII class, since ICU's takes every alphabet).
    private static let keep: NSRegularExpression? = try? NSRegularExpression(
        pattern: "(?:https?://|www\\.|tg://)\\S+"
            + "|[A-Za-z0-9_.+-]+@[A-Za-z0-9_-]+\\.[A-Za-z0-9_.-]+"
            + "|(?<![A-Za-z0-9_/])[@#/][a-z0-9_]+(?:@[a-z0-9_]+)?"
            + "|\\b[a-z0-9-]+\\.(?:uz|com|org|net|ru|me|io|app)\\b(?:/\\S*)?",
        options: [.caseInsensitive]
    )

    private static func unit(_ character: Character) -> UInt16 {
        return character.utf16.first ?? 0
    }

    private static func isApostrophe(_ c: UInt16) -> Bool {
        return self.apostrophes.contains(c)
    }

    private static func isCyrillic(_ c: UInt16) -> Bool {
        return c >= 0x0400 && c <= 0x04FF
    }

    private static func isLatin(_ c: UInt16) -> Bool {
        return (c >= 0x61 && c <= 0x7A) || (c >= 0x41 && c <= 0x5A)
    }

    private static func scalar(_ c: UInt16) -> Unicode.Scalar? {
        return Unicode.Scalar(UInt32(c))
    }

    private static func isLetter(_ c: UInt16) -> Bool {
        guard let scalar = self.scalar(c) else {
            return false
        }
        return CharacterSet.letters.contains(scalar)
    }

    private static func isUpperCase(_ c: UInt16) -> Bool {
        guard let scalar = self.scalar(c) else {
            return false
        }
        return CharacterSet.uppercaseLetters.contains(scalar)
    }

    private static func isWordCharacter(_ c: UInt16) -> Bool {
        return self.isLetter(c) || self.isApostrophe(c)
    }

    /// The lower case of one unit, when it is one unit (always so for the Latin and Cyrillic letters asked about).
    private static func lower(_ c: UInt16) -> UInt16 {
        if c >= 0x41 && c <= 0x5A {
            return c + 0x20
        }
        guard c >= 0x80, let scalar = self.scalar(c) else {
            return c
        }
        let lowered = Array(String(Character(scalar)).lowercased().utf16)
        return lowered.count == 1 ? lowered[0] : c
    }

    private static func string(_ units: [UInt16]) -> String {
        return String(decoding: units, as: UTF16.self)
    }

    /// True when the text is mostly Cyrillic, so `convert` gives Latin.
    public static func isCyrillic(_ text: String) -> Bool {
        var cyrillic = 0
        var latin = 0
        for c in text.utf16 {
            if self.isCyrillic(c) {
                cyrillic += 1
            } else if self.isLatin(c) {
                latin += 1
            }
        }
        return cyrillic > 0 && cyrillic >= latin
    }

    /// Whether to offer the conversion for this text. Cyrillic always; Latin only when Chitgram is in Uzbek or the text
    /// has an Uzbek o' / g' in it, otherwise the item would sit on every English message.
    public static func offer(for text: String, languageCode: String) -> Bool {
        let units = Array(text.utf16)
        if units.count < 2 {
            return false
        }
        var cyrillic = 0
        var latin = 0
        var uzbek = false
        for i in 0 ..< units.count {
            let c = units[i]
            if self.isCyrillic(c) {
                cyrillic += 1
            } else if self.isLatin(c) {
                latin += 1
                if !uzbek && (c == self.unit("o") || c == self.unit("O") || c == self.unit("g") || c == self.unit("G")) && i + 1 < units.count && self.isApostrophe(units[i + 1]) {
                    uzbek = true
                }
            }
        }
        if cyrillic >= 2 && cyrillic >= latin {
            return true
        }
        return latin >= 2 && (uzbek || languageCode == "uz")
    }

    /// The text in the other alphabet.
    public static func convert(_ text: String) -> String {
        return self.isCyrillic(text) ? self.toLatin(text) : self.toCyrillic(text)
    }

    private static let toLatinTable: [UInt16: String] = {
        let pairs: [(Character, String)] = [
            ("а", "a"), ("б", "b"), ("в", "v"), ("г", "g"), ("д", "d"), ("ё", "yo"), ("ж", "j"), ("з", "z"), ("и", "i"),
            ("й", "y"), ("к", "k"), ("л", "l"), ("м", "m"), ("н", "n"), ("о", "o"), ("п", "p"), ("р", "r"), ("с", "s"),
            ("т", "t"), ("у", "u"), ("ф", "f"), ("х", "x"), ("ч", "ch"), ("ш", "sh"), ("щ", "sh"), ("ъ", "'"), ("ы", "i"),
            ("ь", ""), ("э", "e"), ("ю", "yu"), ("я", "ya"), ("ў", "o'"), ("қ", "q"), ("ғ", "g'"), ("ҳ", "h")
        ]
        var table: [UInt16: String] = [:]
        for (letter, latin) in pairs {
            table[ChitgramUzTranslit.unit(letter)] = latin
        }
        return table
    }()

    public static func toLatin(_ text: String) -> String {
        let units = Array(text.utf16)
        var result: [UInt16] = []
        result.reserveCapacity(units.count + 16)
        let space = self.unit(" ")
        for i in 0 ..< units.count {
            let c = units[i]
            if !self.isCyrillic(c) {
                result.append(c)
                continue
            }
            let lower = self.lower(c)
            let prev = i > 0 ? units[i - 1] : space
            let next = i + 1 < units.count ? units[i + 1] : space
            let afterVowel = self.cyrillicVowels.contains(prev)
            let s: String?
            if lower == self.unit("е") {
                // "ye" where a word or a syllable starts with it, plain "e" after a consonant
                let hardOrSoft = prev == self.unit("ъ") || prev == self.unit("ь") || prev == self.unit("Ъ") || prev == self.unit("Ь")
                s = (!self.isLetter(prev) || afterVowel || hardOrSoft) ? "ye" : "e"
            } else if lower == self.unit("ц") {
                s = afterVowel ? "ts" : "s"
            } else {
                s = self.toLatinTable[lower]
            }
            guard let s else {
                result.append(c)
                continue
            }
            if c != lower && !s.isEmpty {
                // "Ш" is "Sh", but "SH" inside a word written in capitals
                let capitals = s.utf16.count > 1 && (self.isUpperCase(next) || (!self.isLetter(next) && self.isUpperCase(prev)))
                let cased: String = capitals ? s.uppercased() : String(s.prefix(1)).uppercased() + String(s.dropFirst())
                result.append(contentsOf: cased.utf16)
            } else {
                result.append(contentsOf: s.utf16)
            }
        }
        return self.string(result)
    }

    public static func toCyrillic(_ text: String) -> String {
        let units = Array(text.utf16)
        var result: [UInt16] = []
        result.reserveCapacity(units.count)
        var from = 0
        let nsText = text as NSString
        for match in self.keep?.matches(in: text, options: [], range: NSRange(location: 0, length: nsText.length)) ?? [] {
            let range = match.range
            if range.location == NSNotFound || range.location < from {
                continue
            }
            self.latinToCyrillic(units, start: from, end: range.location, into: &result)
            result.append(contentsOf: units[range.location ..< range.location + range.length])
            from = range.location + range.length
        }
        self.latinToCyrillic(units, start: from, end: units.count, into: &result)
        return self.string(result)
    }

    private static let toCyrillicTable: [UInt16: String] = {
        let pairs: [(Character, String)] = [
            ("a", "а"), ("b", "б"), ("d", "д"), ("f", "ф"), ("h", "ҳ"), ("i", "и"), ("j", "ж"), ("k", "к"), ("l", "л"),
            ("m", "м"), ("n", "н"), ("p", "п"), ("q", "қ"), ("r", "р"), ("t", "т"), ("u", "у"), ("v", "в"), ("w", "в"),
            ("x", "х"), ("z", "з")
        ]
        var table: [UInt16: String] = [:]
        for (letter, cyrillic) in pairs {
            table[ChitgramUzTranslit.unit(letter)] = cyrillic
        }
        return table
    }()

    private static func latinToCyrillic(_ t: [UInt16], start: Int, end: Int, into result: inout [UInt16]) {
        let space = self.unit(" ")
        var i = start
        var quoteOpen = false       // a ' that opened a quotation: the next ' at a word's end closes it
        while i < end {
            let c = t[i]
            let n1 = i + 1 < end ? t[i + 1] : space
            let n2 = i + 2 < end ? t[i + 2] : space
            let prev = i > start ? t[i - 1] : space
            if !self.isLatin(c) {
                if self.isApostrophe(c) {
                    let inWord = (self.isLatin(prev) || self.isApostrophe(prev)) && self.isLatin(n1)
                    if inWord {
                        result.append(self.unit("ъ"))                     // the tutuq belgisi: san'at, a'lo
                    } else {
                        if !self.isLatin(prev) && self.isLatin(n1) {
                            quoteOpen = true
                        } else if self.isLatin(prev) {
                            quoteOpen = false
                        }
                        result.append(c)
                    }
                } else {
                    result.append(c)
                }
                i += 1
                continue
            }
            let lower = self.lower(c)
            let l1 = self.lower(n1)
            // o' and g' are letters, unless that ' closes a quotation opened before the word
            let letterApostrophe = self.isApostrophe(n1) && !(quoteOpen && !self.isLatin(n2))
            var take = 1
            let out: String
            switch Character(Unicode.Scalar(UInt8(truncatingIfNeeded: lower))) {
            case "o":
                if letterApostrophe {
                    take = 2
                    out = "ў"
                } else {
                    out = "о"
                }
            case "g":
                if letterApostrophe {
                    take = 2
                    out = "ғ"
                } else {
                    out = "г"
                }
            case "s":
                if l1 == self.unit("h") {
                    take = 2
                    out = "ш"
                } else if self.isApostrophe(n1) && self.lower(n2) == self.unit("h") {
                    // Is'hoq: s + h, not sh
                    take = 2
                    out = "с"
                } else {
                    out = "с"
                }
            case "c":
                if l1 == self.unit("h") {
                    take = 2
                    out = "ч"
                } else if l1 == self.unit("e") || l1 == self.unit("i") || l1 == self.unit("y") {
                    out = "с"
                } else {
                    out = "к"
                }
            case "y":
                if l1 == self.unit("o") && self.isApostrophe(n2) {
                    // yo'q is й + ў + қ
                    out = "й"
                } else if l1 == self.unit("o") {
                    take = 2
                    out = "ё"
                } else if l1 == self.unit("u") {
                    take = 2
                    out = "ю"
                } else if l1 == self.unit("a") {
                    take = 2
                    out = "я"
                } else if l1 == self.unit("e") {
                    take = 2
                    out = "е"
                } else {
                    out = "й"
                }
            case "e":
                out = (!self.isLatin(prev) && !self.isApostrophe(prev) || self.latinVowels.contains(prev)) ? "э" : "е"
            default:
                out = self.toCyrillicTable[lower] ?? self.string([c])
            }
            result.append(contentsOf: (c != lower ? out.uppercased() : out).utf16)
            i += take
        }
    }

    /// The words of `text` to change, last first, with what each becomes: turning what is typed into the other
    /// alphabet word by word keeps formatting and custom emoji around the words where they are (Android
    /// `convertInPlace`). Ranges are UTF-16 (NSString) ranges into `text`.
    public static func wordReplacements(_ text: String) -> [(range: NSRange, replacement: String)] {
        let units = Array(text.utf16)
        if units.isEmpty {
            return []
        }
        let toLatin = self.isCyrillic(text)
        let keep: [NSRange] = toLatin ? [] : (self.keep?.matches(in: text, options: [], range: NSRange(location: 0, length: units.count)).map { $0.range } ?? [])
        var runs: [NSRange] = []
        var i = 0
        let n = units.count
        while i < n {
            if self.isWordCharacter(units[i]) {
                let s = i
                while i < n && self.isWordCharacter(units[i]) {
                    i += 1
                }
                runs.append(NSRange(location: s, length: i - s))
            } else {
                i += 1
            }
        }
        var result: [(range: NSRange, replacement: String)] = []
        // last word first, so the offsets of the earlier ones stay valid
        for run in runs.reversed() {
            if keep.contains(where: { NSIntersectionRange($0, run).length > 0 }) {
                continue
            }
            let word = Array(units[run.location ..< run.location + run.length])
            let out: String
            if toLatin {
                out = self.toLatin(self.string(word))
            } else {
                var converted: [UInt16] = []
                self.latinToCyrillic(word, start: 0, end: word.count, into: &converted)
                out = self.string(converted)
            }
            if out != self.string(word) {
                result.append((range: run, replacement: out))
            }
        }
        return result
    }

    /// `text` with `wordReplacements` applied, attributes of each word kept on what replaces it.
    public static func convertInPlace(_ text: NSAttributedString) -> NSAttributedString {
        let replacements = self.wordReplacements(text.string)
        if replacements.isEmpty {
            return text
        }
        let result = NSMutableAttributedString(attributedString: text)
        for (range, replacement) in replacements {
            let attributes = range.length > 0 ? result.attributes(at: range.location, effectiveRange: nil) : [:]
            result.replaceCharacters(in: range, with: NSAttributedString(string: replacement, attributes: attributes))
        }
        return result
    }
}
