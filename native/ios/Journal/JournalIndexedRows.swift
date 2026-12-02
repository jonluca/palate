import Foundation

/// Stable row identity with constant-time access to the next preview window.
struct JournalIndexedRows<Value: Identifiable>: RandomAccessCollection {
  struct Element: Identifiable {
    let index: Int
    let value: Value
    var id: Value.ID { value.id }
  }
  let values: [Value]
  var startIndex: Int { values.startIndex }
  var endIndex: Int { values.endIndex }
  subscript(i: Int) -> Element { Element(index: i, value: values[i]) }
}
