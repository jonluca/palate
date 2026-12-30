/// Packed photo results must keep canonically equivalent identifiers byte-distinct.
struct UTF8Key: Hashable {
  let value: String

  static func == (lhs: Self, rhs: Self) -> Bool {
    var left = lhs.value
    var right = rhs.value
    return left.withUTF8 { bytes in right.withUTF8 { bytes.elementsEqual($0) } }
  }

  func hash(into hasher: inout Hasher) {
    var text = value
    text.withUTF8 { hasher.combine(bytes: UnsafeRawBufferPointer($0)) }
  }
}
