import Foundation
@preconcurrency import libxml2

/// Small read-only wrapper over the system HTML parser. XPath expressions are constants.
final class ReservationHTML {
  private let document: htmlDocPtr
  private let context: xmlXPathContextPtr

  init(_ data: Data) throws {
    guard data.count <= Int(Int32.max),
      let doc = data.withUnsafeBytes({ bytes in
        htmlReadMemory(
          bytes.bindMemory(to: CChar.self).baseAddress, Int32(data.count), nil, "UTF-8",
          Int32(
            HTML_PARSE_NONET.rawValue | HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue
              | HTML_PARSE_COMPACT.rawValue))
      })
    else { throw StorageError("The reservation page could not be read.") }
    guard let context = xmlXPathNewContext(doc) else {
      xmlFreeDoc(doc)
      throw StorageError("The reservation page could not be read.")
    }
    document = doc
    self.context = context
  }

  deinit {
    xmlXPathFreeContext(context)
    xmlFreeDoc(document)
  }

  func nodes(_ expression: String, at node: xmlNodePtr? = nil) -> [xmlNodePtr] {
    context.pointee.node = node
    guard let result = xmlXPathEvalExpression(expression, context) else { return [] }
    defer { xmlXPathFreeObject(result) }
    guard let set = result.pointee.nodesetval, let nodes = set.pointee.nodeTab else { return [] }
    return (0..<Int(set.pointee.nodeNr)).compactMap { nodes[$0] }
  }

  func text(_ node: xmlNodePtr?) -> String? {
    guard let node, let bytes = xmlNodeGetContent(node) else { return nil }
    defer { xmlFree(bytes) }
    let value = String(cString: bytes).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return value.isEmpty ? nil : value
  }

  func attribute(_ name: String, on node: xmlNodePtr?) -> String? {
    guard let node, let bytes = xmlGetProp(node, name) else { return nil }
    defer { xmlFree(bytes) }
    return String(cString: bytes)
  }
}
