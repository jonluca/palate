struct InitialImageSamplePlan: Sendable {
  struct Assignment: Sendable {
    let leadIdentifiers: [String]
    let targetIdentifiers: [String]
    let position: InitialImageSamplePosition
  }

  struct Pair: Sendable {
    let imageCount: Int
    let iteration: Int
    let control: Assignment
    let candidate: Assignment
    let executeCandidateFirst: Bool
  }

  struct Trial: Sendable {
    let pair: Pair
    let executedFirst: Bool
    var isCandidate: Bool { pair.executeCandidateFirst == executedFirst }
    var assignment: Assignment { isCandidate ? pair.candidate : pair.control }
  }

  // Run in the requested order, then report by count, iteration and control before candidate.
  func measurements<T>(_ measure: (Trial) async throws -> T) async throws -> [T] {
    var byCount = [Int: [T]]()
    for pair in pairs {
      try Task.checkCancellation()
      let first = try await measure(Trial(pair: pair, executedFirst: true))
      try Task.checkCancellation()
      let second = try await measure(Trial(pair: pair, executedFirst: false))
      byCount[pair.imageCount, default: []].append(contentsOf: pair.executeCandidateFirst
        ? [second, first] : [first, second])
    }
    return byCount.keys.sorted().flatMap { byCount[$0, default: []] }
  }

  let pairs: [Pair]
  let sampledIdentifierCount: Int
  let sampledIdentifierDigest: String

  init(preheat: Bool = false, identifiers: [String], imageCounts: [Int], iterations: Int) throws {
    let required = try Self.requiredIdentifierCount(
      preheat: preheat, imageCounts: imageCounts, iterations: iterations)
    guard identifiers.count >= required else {
      throw InitialImageBenchmarkError.insufficientImageAssets(required: required, available: identifiers.count)
    }

    var remaining = identifiers.prefix(required)
    guard Set(remaining).count == required else {
      throw InitialImageBenchmarkError.duplicateAssetIdentifier
    }
    var digest = StableIdentifierDigest()
    for identifier in remaining { digest.add(identifier) }

    func take(_ count: Int) -> [String] {
      defer { remaining.removeFirst(count) }
      return Array(remaining.prefix(count))
    }
    func assignment(_ count: Int, _ position: InitialImageSamplePosition) -> Assignment {
      Assignment(
        leadIdentifiers: preheat ? take(count) : [],
        targetIdentifiers: take(count),
        position: position)
    }

    var pairs: [Pair] = []
    pairs.reserveCapacity(imageCounts.count * iterations)
    for count in imageCounts {
      for index in 0..<iterations {
        let earlier = assignment(count, .earlier)
        let later = assignment(count, .later)
        let candidateEarlier = !index.isMultiple(of: 2)
        // Preheat crosses recency with execution order across four runs.
        let candidateFirst = preheat ? (1...2).contains(index % 4) : candidateEarlier
        pairs.append(Pair(
          imageCount: count, iteration: index + 1,
          control: candidateEarlier ? later : earlier,
          candidate: candidateEarlier ? earlier : later,
          executeCandidateFirst: candidateFirst))
      }
    }
    self.pairs = pairs
    sampledIdentifierCount = required
    sampledIdentifierDigest = digest.signature
  }

  static func requiredIdentifierCount(
    preheat: Bool = false, imageCounts: [Int], iterations: Int
  ) throws -> Int {
    guard !imageCounts.isEmpty, iterations > 0 else {
      throw InitialImageBenchmarkError.invalidSampleSize
    }
    var total = 0
    for count in imageCounts {
      guard count > 0 else { throw InitialImageBenchmarkError.invalidSampleSize }
      let (next, overflow) = total.addingReportingOverflow(count)
      guard !overflow else { throw InitialImageBenchmarkError.sampleSizeOverflow }
      total = next
    }
    let windowsPerPair = preheat ? 4 : 2
    guard total <= Int.max / windowsPerPair / iterations else {
      throw InitialImageBenchmarkError.sampleSizeOverflow
    }
    return total * windowsPerPair * iterations
  }
}
