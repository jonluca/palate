enum InitialImageLoadEvent: Sendable {
  case image(identifier: String, pixelWidth: Int, pixelHeight: Int, isDegraded: Bool)
  case failure(identifier: String, code: String)

  var identifier: String {
    switch self {
    case .image(let id, _, _, _), .failure(let id, _): id
    }
  }
}
