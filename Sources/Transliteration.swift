import Foundation

enum LyricsScript: String, CaseIterable {
    case original
    case romaji
    case latin

    var title: String {
        switch self {
        case .original: return "Оригинал"
        case .romaji: return "Romaji"
        case .latin: return "Латиница"
        }
    }

    var shortTitle: String {
        switch self {
        case .original: return "Ориг"
        case .romaji: return "Romaji"
        case .latin: return "Latin"
        }
    }
}

/// Kana -> Hepburn romaji transliteration for the lyrics language switch.
/// Kanji and other scripts are left untouched; punctuation and spacing stay.
enum Transliteration {
    private static let hiragana: [String: String] = [
        "あ": "a", "い": "i", "う": "u", "え": "e", "お": "o",
        "か": "ka", "き": "ki", "く": "ku", "け": "ke", "こ": "ko",
        "が": "ga", "ぎ": "gi", "ぐ": "gu", "げ": "ge", "ご": "go",
        "さ": "sa", "し": "shi", "す": "su", "せ": "se", "そ": "so",
        "ざ": "za", "じ": "ji", "ず": "zu", "ぜ": "ze", "ぞ": "zo",
        "た": "ta", "ち": "chi", "つ": "tsu", "て": "te", "と": "to",
        "だ": "da", "ぢ": "ji", "づ": "zu", "で": "de", "ど": "do",
        "な": "na", "に": "ni", "ぬ": "nu", "ね": "ne", "の": "no",
        "は": "ha", "ひ": "hi", "ふ": "fu", "へ": "he", "ほ": "ho",
        "ば": "ba", "び": "bi", "ぶ": "bu", "べ": "be", "ぼ": "bo",
        "ぱ": "pa", "ぴ": "pi", "ぷ": "pu", "ぺ": "pe", "ぽ": "po",
        "ま": "ma", "み": "mi", "む": "mu", "め": "me", "も": "mo",
        "や": "ya", "ゆ": "yu", "よ": "yo",
        "ら": "ra", "り": "ri", "る": "ru", "れ": "re", "ろ": "ro",
        "わ": "wa", "ゐ": "wi", "ゑ": "we", "を": "o", "ん": "n",
        "ゔ": "vu",
        "ぁ": "a", "ぃ": "i", "ぅ": "u", "ぇ": "e", "ぉ": "o",
        "ゃ": "ya", "ゅ": "yu", "ょ": "yo", "ゎ": "wa"
    ]

    private static let singles: [String: String] = {
        var map = hiragana
        for (key, value) in hiragana {
            map[katakana(key)] = value
        }
        return map
    }()

    private static let combos: [String: String] = {
        var map: [String: String] = [:]
        let yoon: [String: String] = [
            "き": "ky", "ぎ": "gy", "し": "sh", "じ": "j", "ぢ": "j",
            "ち": "ch", "に": "ny", "ひ": "hy", "び": "by", "ぴ": "py",
            "み": "my", "り": "ry"
        ]
        let smallY: [(String, String)] = [("ゃ", "a"), ("ゅ", "u"), ("ょ", "o")]
        for (base, stem) in yoon {
            for (small, vowel) in smallY {
                map[base + small] = stem + vowel
            }
        }
        let smallVowels: [(String, String)] = [("ぁ", "a"), ("ぃ", "i"), ("ぅ", "u"), ("ぇ", "e"), ("ぉ", "o")]
        let extended: [String: String] = [
            "ふ": "f", "て": "t", "で": "d", "う": "w", "ゔ": "v",
            "と": "t", "ど": "d", "く": "kw", "ぐ": "gw"
        ]
        for (base, stem) in extended {
            for (small, vowel) in smallVowels {
                map[base + small] = stem + vowel
            }
        }
        for (key, value) in map {
            map[katakana(key)] = value
        }
        return map
    }()

    private static func katakana(_ text: String) -> String {
        var result = ""
        for scalar in text.unicodeScalars {
            if scalar.value >= 0x3041, scalar.value <= 0x3096,
               let converted = UnicodeScalar(scalar.value + 0x60) {
                result.unicodeScalars.append(converted)
            } else {
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    private static func romanization(at chars: [Character], index: Int) -> (String, Int) {
        guard index < chars.count else { return ("", 0) }
        if index + 1 < chars.count {
            let pair = String(chars[index]) + String(chars[index + 1])
            if let value = combos[pair] {
                return (value, 2)
            }
        }
        let single = String(chars[index])
        if let value = singles[single] {
            return (value, 1)
        }
        return (single, 1)
    }

    private static let cyrillic: [Character: String] = [
        "а": "a", "б": "b", "в": "v", "г": "g", "д": "d", "е": "e", "ё": "yo",
        "ж": "zh", "з": "z", "и": "i", "й": "y", "к": "k", "л": "l", "м": "m",
        "н": "n", "о": "o", "п": "p", "р": "r", "с": "s", "т": "t", "у": "u",
        "ф": "f", "х": "kh", "ц": "ts", "ч": "ch", "ш": "sh", "щ": "shch",
        "ъ": "", "ы": "y", "ь": "", "э": "e", "ю": "yu", "я": "ya",
        "і": "i", "ї": "yi", "є": "ye", "ґ": "g", "ў": "u",
        "А": "A", "Б": "B", "В": "V", "Г": "G", "Д": "D", "Е": "E", "Ё": "Yo",
        "Ж": "Zh", "З": "Z", "И": "I", "Й": "Y", "К": "K", "Л": "L", "М": "M",
        "Н": "N", "О": "O", "П": "P", "Р": "R", "С": "S", "Т": "T", "У": "U",
        "Ф": "F", "Х": "Kh", "Ц": "Ts", "Ч": "Ch", "Ш": "Sh", "Щ": "Shch",
        "Ъ": "", "Ы": "Y", "Ь": "", "Э": "E", "Ю": "Yu", "Я": "Ya",
        "І": "I", "Ї": "Yi", "Є": "Ye", "Ґ": "G", "Ў": "U"
    ]

    /// Cyrillic -> Latin transliteration; other characters pass through.
    static func latin(_ text: String) -> String {
        var output = ""
        for char in text {
            if let mapped = cyrillic[char] {
                output += mapped
            } else {
                output.append(char)
            }
        }
        return output
    }

    static func render(_ text: String, as script: LyricsScript) -> String {
        switch script {
        case .original: return text
        case .romaji: return romaji(text)
        case .latin: return latin(text)
        }
    }

    static func romaji(_ text: String) -> String {
        let chars = Array(text)
        var output = ""
        var index = 0
        while index < chars.count {
            let char = chars[index]

            // Sokuon: double the next consonant (っち -> tchi).
            if char == "っ" || char == "ッ" {
                if index + 1 < chars.count {
                    let (next, _) = romanization(at: chars, index: index + 1)
                    if next.hasPrefix("ch") {
                        output += "t"
                    } else if let first = next.first, !"aeiou".contains(first) {
                        output.append(first)
                    }
                }
                index += 1
                continue
            }

            // Long vowel mark in katakana.
            if char == "ー" || char == "ｰ" {
                if let last = output.last, "aeiou".contains(last) {
                    output.append(last)
                }
                index += 1
                continue
            }

            let (value, consumed) = romanization(at: chars, index: index)
            output += value
            index += max(1, consumed)
        }
        return output
    }
}
