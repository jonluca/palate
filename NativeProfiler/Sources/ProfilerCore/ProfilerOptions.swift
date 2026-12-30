/// Calendar commands reject duplicate options. The Photos wrappers supply defaults
/// before the user's arguments, so the final value wins when no duplicate error is supplied.
package struct ProfilerOptions<Failure: OptionError> {
  package private(set) var integers: [String: Int] = [:]
  package private(set) var strings: [String: String] = [:]
  package private(set) var flags: Set<String> = []
  package var showHelp: Bool { flags.contains("--help") }

  package init(
    _ arguments: [String], integers numberOptions: Set<String>,
    strings textOptions: Set<String> = [], flags flagOptions: Set<String> = [],
    inline: Bool = false, duplicate: ((String) -> Failure)? = nil
  ) throws {
    var remaining = arguments[...]
    var seen = Set<String>()
    while let argument = remaining.popFirst() {
      let separator = inline ? argument.firstIndex(of: "=") : nil
      let name = separator.map { String(argument[..<$0]) } ?? argument
      let option = name == "-h" ? "--help" : name
      if let duplicate, !seen.insert(option).inserted { throw duplicate(option) }
      if option == "--help" || flagOptions.contains(option) {
        guard separator == nil else { throw Failure.unknownOption(argument) }
        flags.insert(option)
        continue
      }
      let numeric = numberOptions.contains(option)
      guard numeric || textOptions.contains(option) else { throw Failure.unknownOption(name) }
      let raw = separator.map { String(argument[argument.index(after: $0)...]) } ?? remaining.popFirst()
      guard let raw, !raw.isEmpty, !raw.hasPrefix("--"), raw != "-h" else {
        throw Failure.missingValue(option: option)
      }
      if numeric {
        guard let value = Int(raw) else { throw Failure.invalidInteger(option: option, value: raw) }
        integers[option] = value
      } else {
        strings[option] = raw
      }
    }
  }
}
