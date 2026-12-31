import Foundation

// Preserve the whitespace rules used by older journals, including BOM but excluding U+0085.
enum CalendarJavaScriptWhitespace {
  static let scalars = "\t\n\u{B}\u{C}\r \u{A0}\u{1680}\u{2000}\u{2001}\u{2002}\u{2003}\u{2004}\u{2005}"
    + "\u{2006}\u{2007}\u{2008}\u{2009}\u{200A}\u{2028}\u{2029}\u{202F}\u{205F}\u{3000}\u{FEFF}"
  private static let characters = CharacterSet(charactersIn: scalars)

  static func trim(_ value: String) -> String { value.trimmingCharacters(in: characters) }
}
