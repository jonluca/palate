import Foundation

enum CalendarNameNormalizer {
  private static let emojiPattern = CalendarMatchingRegularExpression(
    #"\p{Emoji_Presentation}|\p{Extended_Pictographic}"#
  )

  // Keep the journal's existing transliterations. Foundation folding also collapses
  // characters outside this set, changing which names can match.
  private static let deburredLetters: [Unicode.Scalar: String] = {
    let groups = [
      "a": "ÀÁÂÃÄÅĀĂĄàáâãäåāăą", "c": "ÇĆĈĊČçćĉċč", "d": "ÐĎĐðďđ",
      "e": "ÈÉÊËĒĔĖĘĚèéêëēĕėęě", "g": "ĜĞĠĢĝğġģ", "h": "ĤĦĥħ",
      "i": "ÌÍÎÏĨĪĬĮİìíîïĩīĭįı", "j": "Ĵĵ", "k": "Ķķĸ", "l": "ĹĻĽĿŁĺļľŀł",
      "n": "ÑŃŅŇŊñńņňŋŉ", "o": "ÒÓÔÕÖØŌŎŐòóôõöøōŏő", "r": "ŔŖŘŕŗř",
      "s": "ŚŜŞŠśŝşšſ", "t": "ŢŤŦţťŧ", "u": "ÙÚÛÜŨŪŬŮŰŲùúûüũūŭůűų",
      "w": "Ŵŵ", "y": "ÝŶŸýÿŷ", "z": "ŹŻŽźżž", "ae": "Ææ", "th": "Þþ",
      "ss": "ß", "ij": "Ĳĳ", "oe": "Œœ",
    ]
    return Dictionary(uniqueKeysWithValues: groups.flatMap { replacement, letters in
      letters.unicodeScalars.map { ($0, replacement) }
    })
  }()

  static func normalize(_ value: String) -> String {
    if hasNormalizedASCIIWords(value) {
      return value.lowercased()
    }

    var lower = deburr(value).lowercased()
    if lower.utf8.contains(where: { $0 >= 128 }) {
      lower = emojiPattern.replacingMatches(in: lower)
    }

    // Only ASCII words survive. Drop apostrophes, expand ampersands and
    // collapse runs of any remaining punctuation or whitespace into a separator.
    var result = ""
    result.reserveCapacity(lower.utf8.count)
    var space = false
    for scalar in lower.unicodeScalars {
      switch scalar {
      case "a"..."z", "0"..."9", "_":
        if space { result.append(" ") }
        result.unicodeScalars.append(scalar)
        space = false
      case "&":
        if !result.isEmpty { result.append(" ") }
        result += "and"
        space = true
      case "'", "’", "`", "´", "ʼ", "ʻ":
        continue
      default:
        space = !result.isEmpty
      }
    }
    return result
  }

  /// Plain words with single interior spaces only need case folding. Keep punctuation,
  /// Unicode, and whitespace cleanup on the full normalization path.
  private static func hasNormalizedASCIIWords(_ value: String) -> Bool {
    var previousWasSpace = true
    for byte in value.utf8 {
      switch byte {
      case 65...90, 97...122, 48...57, 95:
        previousWasSpace = false
      case 32:
        guard !previousWasSpace else {
          return false
        }
        previousWasSpace = true
      default:
        return false
      }
    }
    return !previousWasSpace
  }

  private static func deburr(_ value: String) -> String {
    var result = ""
    result.reserveCapacity(value.utf8.count)

    for scalar in value.unicodeScalars {
      if let replacement = deburredLetters[scalar] {
        result.append(contentsOf: replacement)
      } else if isCombiningMark(scalar.value) {
        continue
      } else {
        result.unicodeScalars.append(scalar)
      }
    }

    return result
  }

  private static func isCombiningMark(_ value: UInt32) -> Bool {
    (0x0300...0x036F).contains(value) || (0xFE20...0xFE2F).contains(value)
      || (0x20D0...0x20FF).contains(value)
  }
}
