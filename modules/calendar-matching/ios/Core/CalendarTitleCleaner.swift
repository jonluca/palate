import Foundation

enum CalendarTitleCleaner {
  private static let whitespace = CharacterSet(charactersIn: CalendarJavaScriptWhitespace.scalars)
  private static let separators = CharacterSet(charactersIn: CalendarJavaScriptWhitespace.scalars + "–—−‐‑‒―-")

  private static let providers = [
    "resy", "opentable", "yelp", "tock", "seated", "bookatable", "quandoo", #"the\s+fork"#,
    "exploretock", "sevenrooms", "tripleseat", "tablein", #"eat\s*app"#,
  ].map { #"^\#($0)\s*[-:@]?\s*(reservation\s+(at|for|@)?\s*)?"# }

  // Every title suffix requires a dash, opening parenthesis, digit or #,
  // or ends with one of the words in the suffix indicator below.
  private static let title = Affixes(prefixes: [
    #"^resevervation\s+(at|for|@)\s+"#,
    #"^reservation\s+(at|for|@)\s+"#,
    #"^booking\s+appointment\s+(at|for|@)\s+"#,
  ] + providers + [
    #"^via\s+(resy|opentable|tock|yelp)\s*[-:@]?\s*"#,
    #"^(dinner|lunch|brunch|breakfast|supper|tea|coffee|happy\s*hour|drinks|appetizers)\s+(at|@)\s+"#,
    #"^(dinner|lunch|brunch|breakfast|supper)\s+reservation\s+(at|for|@)?\s*"#,
    #"^(date\s*night|anniversary|birthday|celebration|celebrate|party)\s+(at|@)\s+"#,
    #"^(date\s*night|anniversary|birthday|celebration)\s+dinner\s+(at|@)?\s*"#,
    #"^[0-9]{1,2}:?[0-9]{0,2}\s*(am|pm)?\s+(at|@)\s+"#,
    #"^(eating\s+)?at\s+"#,
    #"^(going\s+to|meet\s+at|meeting\s+at|dining\s+at)\s+"#,
    #"^meal\s+(at|@)\s+"#,
    #"^table\s+(at|for|@)\s+"#,
    #"^booking\s+(at|for|@)\s+"#,
    #"^your\s+(reservation|table|booking)\s+(at|for|@)\s+"#,
    #"^ticket:\s+"#,
    #"^reservation\s*:\s+"#,
    #"^confirmation\s*:\s+"#,
    #"^confirmed\s*:\s+"#,
    #"^booking\s*:\s+"#,
    #"^reminder\s*:\s+"#,
    #"^don'?t\s+forget\s*:\s+"#,
    #"^event\s+(at|@)\s+"#,
    #"^upcoming reservation (at|for|@)\s+"#,
    #"^reservation\s+(at|for|@)\s+"#,
    #"^dinner\s*\|"#,
    #"^cena\s*\|"#,
    #"^(pranzo|almuerzo|déjeuner|mittagessen|almoço)\s+(at|@|a|à|en|bei|em)?\s*"#,
    #"^(cena|comida|dîner|abendessen|jantar)\s+(at|@|a|à|en|bei|em)?\s*"#,
    #"^(colazione|desayuno|petit\s*déjeuner|frühstück|café\s*da\s*manhã)\s+(at|@|a|à|en|bei|em)?\s*"#,
    #"^[🍴🍕🍔🍣🍜🥘🍝🍲🥗🍛🍱🥡🍷🍺🍸🥂🍾☕🍵🍽][\uFE0E\uFE0F]?\s*"#,
  ], suffixes: [
    #"\s*[–—−‐‑‒―-]\s*[0-9]+\s*(people|guests|pax|persons?)$"#,
    #"\s*[–—−‐‑‒―-]\s*table\s+for\s+[0-9]+$"#,
    #"\s*[–—−‐‑‒―-]\s*party\s+of\s+[0-9]+$"#,
    #"\s*\([0-9]+\s*(people|guests|pax|persons?)\)$"#,
    #"\s*\(party\s+of\s+[0-9]+\)$"#,
    #"\s*\(table\s+for\s+[0-9]+\)$"#,
    #"\s*\(for\s+[0-9]+\)$"#,
    #"\s*for\s+[0-9]+$"#,
    #"\s*(dinner|lunch|brunch|cena|breakfast|supper)\s*$"#,
    #"\s*[–—−‐‑‒―-]\s*(confirmed|pending|waitlist|wait\s*list)$"#,
    #"\s*\((confirmed|pending|waitlist|wait\s*list)\)$"#,
    #"\s*[–—−‐‑‒―-]\s*[0-9]{1,2}:[0-9]{2}\s*(am|pm)?$"#,
    #"\s*@\s*[0-9]{1,2}:[0-9]{2}\s*(am|pm)?$"#,
    #"\s*on\s+[A-Za-z0-9_]+\s*,\s*[A-Za-z0-9_]+\s+[0-9]{1,2}(st|nd|rd|th)?\s*,\s*[0-9]{4}\s*,?\s*[0-9]{1,2}:[0-9]{2}\s*(AM|PM)?$"#,
    #"\s*[–—−‐‑‒―-]\s*[0-9]{1,2}/[0-9]{1,2}(/[0-9]{2,4})?$"#,
    #"\s*[–—−‐‑‒―-]\s*(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[A-Za-z0-9_]*\s+[0-9]{1,2}(st|nd|rd|th)?$"#,
    #"\s*\((jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[A-Za-z0-9_]*\s+[0-9]{1,2}(st|nd|rd|th)?\)$"#,
    #"\s*[–—−‐‑‒―-]\s*(conf|confirmation)\s*#?\s*[A-Za-z0-9_]+$"#,
    #"\s*\(confirmation\s*:?\s*[A-Za-z0-9_]+\)$"#,
    #"\s*\(reservation\s*:?\s*[A-Za-z0-9_]+\)$"#,
    #"\s*\(booking\s*:?\s*[A-Za-z0-9_]+\)$"#,
    #"\s*#\s*[A-Za-z0-9_]{4,}$"#,
    #"\s*[–—−‐‑‒―-]\s*w/?\s+[A-Za-z0-9_]+.*$"#,
    #"\s*[–—−‐‑‒―-]\s*with\s+[A-Za-z0-9_]+.*$"#,
    #"\s*\(w/?\s+[A-Za-z0-9_]+.*\)$"#,
    #"\s*\(with\s+[A-Za-z0-9_]+.*\)$"#,
    #"\s*[–—−‐‑‒―-]\s*via\s+(resy|opentable|tock|yelp|thefork)$"#,
    #"\s*\(via\s+(resy|opentable|tock|yelp|thefork)\)$"#,
    #"\s*\((resy|opentable|tock|yelp|thefork)\)$"#,
    #"\s*[–—−‐‑‒―-]\s*(downtown|midtown|uptown|westside|eastside)$"#,
    #"\s*[–—−‐‑‒―-]\s*(main|flagship|original)\s*(location|branch)?$"#,
    #"\s+reservation$"#,
    #"\s+booking$"#,
  ], suffixIndicator: #"[–—−‐‑‒―(0-9#-]|(dinner|lunch|brunch|cena|breakfast|supper|reservation|booking)\s*$"#)

  private static let descriptorTerms = [
    "restaurant", "gourmet", "cafe", "café", "bar", "bistro", "kitchen", "grill", "company",
    "brewing", "house", "japanese", "farm", "inn", "room", "place", "experience", "eatery",
    "dining", "tavern", "pub", "pizzeria", "trattoria", "osteria", "ristorante", "brasserie", "chophouse",
    "seafood", "sushi", "ramen", "izakaya", "taqueria", "cantina", "bodega", "diner", "lounge", "gastropub",
    "bakery", "patisserie", "delicatessen", "deli", "creamery", "rooftop", "terrace", "garden", "spot",
    "joint", "shack", "club",
  ]

  private static let cities = [
    "nyc", "la", "sf", "london", "dc", "atl", "chi", "bos", "sea", "pdx", "phx", "den", "mia", "dal", "hou", "austin",
  ]

  private static let comparisonSuffixes: [String] = {
    let compound = [#"wine\s+bar"#, #"cocktail\s+bar"#, #"steak\s?house"#]
    let descriptors = (compound + descriptorTerms).joined(separator: "|")
    return [
      "\\s+(?:\(descriptors))(?:\\s+(?:(?:and|&|/)\\s+)?(?:\(descriptors)))*\\s*$",
      #"\s+(\#(cities.joined(separator: "|")))\s*$"#,
      #"^the\s+"#,
    ]
  }()

  private static let comparison = Affixes(prefixes: [
    #"^reservation\s+(at|for|@)\s+"#,
    #"^upcoming reservation (at|for|@)\s+"#,
    #"^reservation\s*:\s+"#,
    #"^the\s+(dining room|dining hall|experience|kitchen table|table)?\s*(at)?\s*:?\s*"#,
    #"^restaurant\s*:?\s*"#,
    #"^bar\s*:?\s*"#,
    #"^confirmation\s*:?\s+"#,
    #"^booking\s*:?\s+"#,
    #"^confirmed\s*:?\s+"#,
    #"^dinner\s*(at|@)?\s+"#,
    #"^lunch\s*(at|@)?\s+"#,
    #"^brunch\s*(at|@)\s+"#,
    #"^breakfast\s*(at|@)?\s+"#,
    #"^supper\s+(at|@)\s+"#,
    #"^meal\s+(at|@)\s+"#,
    #"^table\s*(at|for|@)?\s+"#,
    #"^eating\s+(at|@)\s+"#,
    #"^dining\s+(at|@)\s+"#,
    #"^visit\s+to\s+"#,
    #"^going\s+to\s+"#,
    #"^meet(ing)?\s+(at|@)\s+"#,
    #"^date\s+(at|@)\s+"#,
    #"^date\s+night\s+(at|@)\s+"#,
    #"^anniversary\s+(at|@)\s+"#,
    #"^birthday\s+(at|@)\s+"#,
    #"^celebration\s+(at|@)\s+"#,
    #"^the\s+"#,
    #"^resy\s*[-:@]?\s*"#,
    #"^opentable\s*[-:@]?\s*"#,
    #"^tock\s*[-:@]?\s*"#,
    #"^yelp\s*[-:@]?\s*"#,
    #"^via\s+(resy|opentable|tock|yelp)\s*[-:@]?\s*"#,
  ], suffixes: comparisonSuffixes)
  // Compound descriptors end in bar, house or steakhouse.
  private static let comparisonEndings = Set(descriptorTerms + cities + ["steakhouse"])

  static func cleanEventTitle(_ title: String) -> String {
    guard !title.isEmpty else { return "" }
    let stripped = Self.title.strip(normalizeSpacing(title, separators: whitespace))
    // Keep party-size separators until after the first pass.
    let normalized = normalizeSpacing(stripped)
    return normalized == stripped ? stripped : Self.title.strip(normalized)
  }

  static func stripComparisonAffixes(_ value: String) -> String {
    let normalized = normalizeSpacing(value)
    if !comparison.hasPossiblePrefix(normalized) {
      guard let space = normalized.utf8.lastIndex(of: 32) else { return normalized }
      let last = normalized[normalized.utf8.index(after: space)...]
      if last.utf8.allSatisfy({ $0 < 128 }), !comparisonEndings.contains(last.lowercased()) { return normalized }
    }
    return comparison.strip(normalized)
  }

  private static func normalizeSpacing(_ value: String, separators: CharacterSet = separators) -> String {
    // Most guide names already contain only single interior spaces.
    var previousSpace = true
    let normalized = value.utf8.allSatisfy { byte in
      if byte == 32, previousSpace { return false }
      previousSpace = byte == 32
      return byte < 128 && !(9...13).contains(byte) && byte != 45
    }
    if normalized && !previousSpace { return value }

    var result = ""
    result.reserveCapacity(value.utf8.count)
    var space = false
    for scalar in value.unicodeScalars {
      if separators.contains(scalar) {
        space = !result.isEmpty
      } else {
        if space { result.append(" ") }
        result.unicodeScalars.append(scalar)
        space = false
      }
    }
    return result
  }

  private struct Affixes {
    private let prefixes: [(lead: String?, expression: CalendarMatchingRegularExpression)]
    private let suffixes: [CalendarMatchingRegularExpression]
    private let suffixIndicator: CalendarMatchingRegularExpression?

    init(prefixes: [String], suffixes: [String], suffixIndicator: String? = nil) {
      // Skip anchored literal prefixes by their first three ASCII letters.
      // Groups and non-ASCII input still use ICU for full case folding.
      self.prefixes = prefixes.map { pattern in
        let lead = pattern.dropFirst().prefix(3)
        let literal = pattern.first == "^" && lead.count == 3 && lead.utf8.allSatisfy { (97...122).contains($0) }
        return (literal ? String(lead) : nil, CalendarMatchingRegularExpression(pattern, options: [.caseInsensitive]))
      }
      self.suffixes = suffixes.map { CalendarMatchingRegularExpression($0, options: [.caseInsensitive]) }
      self.suffixIndicator = suffixIndicator.map { CalendarMatchingRegularExpression($0, options: [.caseInsensitive]) }
    }

    private func lead(_ value: String) -> String? {
      let start = value.prefix(3)
      return start.utf8.allSatisfy { $0 < 128 } ? start.lowercased() : nil
    }

    func hasPossiblePrefix(_ value: String) -> Bool {
      guard let start = lead(value) else { return true }
      return prefixes.contains { $0.lead == nil || $0.lead == start }
    }

    func strip(_ value: String) -> String {
      var result = value
      var previous: String
      repeat {
        previous = result
        var start = lead(result)
        for prefix in prefixes where start == nil || prefix.lead == nil || start == prefix.lead {
          let next = prefix.expression.replacingMatches(in: result)
          if next != result {
            result = next
            start = lead(result)
          }
        }
        if suffixIndicator?.matches(result) ?? true {
          for expression in suffixes { result = expression.replacingMatches(in: result) }
        }
        if result == previous { return result }
        result = CalendarJavaScriptWhitespace.trim(result)
      } while result != previous
      return result
    }
  }
}
