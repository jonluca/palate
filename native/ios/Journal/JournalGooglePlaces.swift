import Foundation

actor JournalGooglePlaces {
  struct Place: Decodable, Sendable {
    struct Geometry: Decodable {
      struct Point: Decodable { let lat, lng: Double }
      let location: Point
    }
    enum CodingKeys: String, CodingKey {
      case name, geometry, vicinity, website
      case placeID = "place_id"
      case formattedAddress = "formatted_address"
      case formattedPhoneNumber = "formatted_phone_number"
      case internationalPhoneNumber = "international_phone_number"
      case rating
      case priceLevel = "price_level"
    }
    let placeID, name: String
    let geometry: Geometry
    let vicinity, formattedAddress, formattedPhoneNumber, internationalPhoneNumber,
      website: String?
    let rating: Double?
    let priceLevel: Int?
  }
  private struct Response: Decodable {
    let status: String
    let results: [Place]?
    let result: Place?
  }
  static let shared = JournalGooglePlaces()
  private var cache = [String: (Date, [Place])]()
  private let session = URLSession(configuration: .ephemeral)

  func search(query: String, latitude: Double, longitude: Double, apiKey: String) async throws
    -> [Place]
  {
    let location = "\(latitude),\(longitude)"
    let nearby = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    var items = ["location": location, "radius": nearby ? "150" : "5000", "type": "restaurant"]
    if !nearby { items["query"] = query }
    return try await request(nearby ? "nearbysearch" : "textsearch", items: items, apiKey: apiKey)
  }
  func details(_ id: String, apiKey: String) async throws -> Place? {
    try await request(
      "details",
      items: [
        "place_id": id,
        "fields":
          "place_id,name,geometry,formatted_address,formatted_phone_number,international_phone_number,website,price_level",
      ], apiKey: apiKey
    ).first
  }
  private func request(_ path: String, items: [String: String], apiKey: String) async throws
    -> [Place]
  {
    var url = URLComponents()
    url.scheme = "https"
    url.host = "maps.googleapis.com"
    url.path = "/maps/api/place/\(path)/json"
    url.queryItems = items.sorted { $0.key < $1.key }.map {
      URLQueryItem(name: $0.key, value: $0.value)
    }
    let key = url.string ?? ""
    if let hit = cache[key], Date().timeIntervalSince(hit.0) < 900 { return hit.1 }
    url.queryItems?.append(.init(name: "key", value: apiKey))
    guard let endpoint = url.url else { throw URLError(.badURL) }
    let (data, response) = try await session.data(
      for: URLRequest(url: endpoint, timeoutInterval: 10))
    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
      throw URLError(.badServerResponse)
    }
    let payload = try JSONDecoder().decode(Response.self, from: data)
    guard payload.status == "OK" || payload.status == "ZERO_RESULTS" else {
      throw StorageError("Google Places returned \(payload.status).")
    }
    let values = payload.results ?? payload.result.map { [$0] } ?? []
    if cache.count >= 100, let oldest = cache.min(by: { $0.value.0 < $1.value.0 })?.key {
      cache.removeValue(forKey: oldest)
    }
    cache[key] = (.now, values)
    return values
  }
}
