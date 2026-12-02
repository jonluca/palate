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
        let radians = Double.pi / 180
        let a = sqlite3_value_double(argv[0]) * radians
        let b = sqlite3_value_double(argv[2]) * radians
        let longitudeDelta =
          (sqlite3_value_double(argv[3]) - sqlite3_value_double(argv[1])) * radians
        let latitudeSin = sin((b - a) / 2)
        let longitudeSin = sin(longitudeDelta / 2)
        let h = latitudeSin * latitudeSin + cos(a) * cos(b) * longitudeSin * longitudeSin
        sqlite3_result_double(context, 12_742_000 * asin(sqrt(min(1, max(0, h)))))
      }, nil, nil, nil)
    guard code == SQLITE_OK else { throw StorageError(String(cString: sqlite3_errmsg(handle))) }
  }
}
