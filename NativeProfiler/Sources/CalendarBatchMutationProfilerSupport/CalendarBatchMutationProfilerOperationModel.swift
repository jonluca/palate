public struct CalendarBatchMutationProfilerOperationModel: Encodable, Equatable, Sendable {
  public struct Phase: Encodable, Equatable, Sendable {
    public let mutationItems: Int
    public let jsToNativeCalls: Int
    public let authorizationChecks: Int
    public let eventKitCommitUpperBound: Int
    public let observedSyntheticEventKitCommits: Int

    fileprivate static func combined(_ first: Phase, _ second: Phase) -> Phase {
      Phase(
        mutationItems: first.mutationItems + second.mutationItems,
        jsToNativeCalls: first.jsToNativeCalls + second.jsToNativeCalls,
        authorizationChecks: first.authorizationChecks + second.authorizationChecks,
        eventKitCommitUpperBound: first.eventKitCommitUpperBound
          + second.eventKitCommitUpperBound,
        observedSyntheticEventKitCommits: first.observedSyntheticEventKitCommits
          + second.observedSyntheticEventKitCommits
      )
    }
  }

  public struct Strategy: Encodable, Equatable, Sendable {
    public let create: Phase
    public let delete: Phase
    public let combined: Phase
  }

  public let currentJavaScriptOrchestration: Strategy
  public let nativeSingleCallOrchestration: Strategy
  public let eventKitCommitUpperBoundReduction: Int

  public static func make(
    itemCount: Int,
    observedCreateCommits: Int,
    observedDeleteCommits: Int
  ) -> CalendarBatchMutationProfilerOperationModel {
    precondition(itemCount >= 0 && itemCount <= Int.max / 4)
    precondition(observedCreateCommits >= 0 && observedCreateCommits <= itemCount)
    precondition(observedDeleteCommits >= 0 && observedDeleteCommits <= itemCount)

    func strategy(batched: Bool) -> Strategy {
      let commitLimit = batched ? min(1, itemCount) : itemCount
      let calls = batched ? commitLimit : itemCount * 2
      func phase(_ commits: Int) -> Phase {
        Phase(
          mutationItems: itemCount, jsToNativeCalls: calls, authorizationChecks: calls,
          eventKitCommitUpperBound: commitLimit, observedSyntheticEventKitCommits: min(commitLimit, commits))
      }
      let create = phase(observedCreateCommits)
      let delete = phase(observedDeleteCommits)
      return Strategy(create: create, delete: delete, combined: .combined(create, delete))
    }

    let current = strategy(batched: false)
    let native = strategy(batched: true)
    return CalendarBatchMutationProfilerOperationModel(
      currentJavaScriptOrchestration: current,
      nativeSingleCallOrchestration: native,
      eventKitCommitUpperBoundReduction: current.combined.eventKitCommitUpperBound
        - native.combined.eventKitCommitUpperBound
    )
  }
}
