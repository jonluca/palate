@preconcurrency import Photos
import Testing

@testable import PhotosProfilerSupport

@Suite("Photo library authorization resolution")
struct PhotoLibraryAuthorizationResolutionTests {
  @Test("Only the first response is delivered")
  func firstResolutionWins() async {
    for first in [PHAuthorizationStatus.authorized, .notDetermined] {
      let status = await PhotoLibraryAuthorization.waitForStatus(timeoutMilliseconds: 1_000) { receive in
        receive(first)
        receive(first == .authorized ? .notDetermined : .authorized)
      }
      #expect(status == first)
    }
  }

  @Test("Concurrent permission callbacks remain one-shot")
  func concurrentResolutionRemainsOneShot() async {
    for _ in 0..<100 {
      let status = await PhotoLibraryAuthorization.waitForStatus(timeoutMilliseconds: 1_000) { receive in
        DispatchQueue.concurrentPerform(iterations: 2) { receive($0 == 0 ? .authorized : .denied) }
      }
      #expect(status == .authorized || status == .denied)
    }
  }

  @Test("Timeout and cancellation complete before a late permission response")
  func interrupted() async {
    for cancel in [false, true] {
      let (callbacks, pending) = AsyncStream<@Sendable (PHAuthorizationStatus) -> Void>.makeStream()
      let task = Task {
        await PhotoLibraryAuthorization.waitForStatus(timeoutMilliseconds: cancel ? 10_000 : 1) {
          pending.yield($0)
        }
      }
      var iterator = callbacks.makeAsyncIterator()
      let reply = await iterator.next()
      if cancel { task.cancel() }
      #expect(await task.value == .notDetermined)
      reply?(.authorized)
    }
  }
}
