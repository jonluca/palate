import Foundation
import SQLite3

extension SQLiteConnection {
  // SQLite invokes this pure function on the calling actor during the indexed query.
  static func registerDistance(on handle: OpaquePointer) throws {
    let code = sqlite3_create_function_v2(
      handle, "palate_distance", 4,
      SQLITE_UTF8 | SQLITE_DETERMINISTIC, nil,
      { context, count, argv in
        guard count == 4, let argv,
          (0..<4).allSatisfy({ sqlite3_value_type(argv[$0]) != SQLITE_NULL })
        else {
          sqlite3_result_null(context)
          return
        }
        let distance = SQLiteConnection.meters(
          sqlite3_value_double(argv[0]), sqlite3_value_double(argv[1]),
          sqlite3_value_double(argv[2]), sqlite3_value_double(argv[3]))
        sqlite3_result_double(context, distance)
      }, nil, nil, nil)
    guard code == SQLITE_OK else { throw StorageError(String(cString: sqlite3_errmsg(handle))) }
  }

  // The grouping and indexed suggestion paths must agree at the 100 and 200 meter cutoffs.
  static func meters(_ lat: Double, _ lon: Double, _ otherLat: Double, _ otherLon: Double) -> Double {
    let radians = Double.pi / 180
    let a = lat * radians, b = otherLat * radians
    let x = sin((b - a) / 2), y = sin((otherLon - lon) * radians / 2)
    return 12_742_000 * asin(sqrt(min(1, max(0, x * x + cos(a) * cos(b) * y * y))))
  }
}
