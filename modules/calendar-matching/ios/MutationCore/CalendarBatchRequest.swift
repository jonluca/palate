protocol CalendarBatchRequest {
  var requestID: String { get }
  func validate() throws
}
