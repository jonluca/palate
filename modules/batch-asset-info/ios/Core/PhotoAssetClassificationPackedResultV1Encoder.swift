import Foundation

public struct PhotoAssetClassificationPackedResultV1Encoder: Sendable {
  public static let magic: [UInt8] = [0x50, 0x56, 0x43, 0x31]
  public static let schemaVersion: UInt16 = 1
  public static let headerByteLength = 20

  public enum EncodingError: Error, Equatable, LocalizedError {
    case invalidDuplicateStatus(assetId: String, slotIndex: Int)
    case nonFiniteConfidence(assetId: String, labelIndex: Int)
    case payloadTooLarge
    case tooManyLabels(assetId: String, count: Int)
    case tooManySlots
    case tooManyStrings

    public var errorDescription: String? {
      switch self {
      case .invalidDuplicateStatus(let assetId, let slotIndex):
        "Photo classification slot \(slotIndex) has an invalid duplicate status for \(assetId)."
      case .nonFiniteConfidence(let assetId, let labelIndex):
        "Photo classification for \(assetId) has a non-finite confidence at label \(labelIndex)."
      case .payloadTooLarge:
        "Packed photo classification result exceeds the V1 byte-length limit."
      case .tooManyLabels(let assetId, let count):
        "Photo classification for \(assetId) has \(count) labels, exceeding the V1 limit."
      case .tooManySlots:
        "Packed photo classification result contains too many request slots."
      case .tooManyStrings:
        "Packed photo classification result contains too many unique strings."
      }
    }
  }

  private struct StringTable {
    private(set) var values: [String] = []
    private var indexByBytes: [UTF8Key: UInt32] = [:]
    private(set) var byteCount = 0

    init(estimate: Int) {
      values.reserveCapacity(estimate)
      indexByBytes.reserveCapacity(estimate)
    }

    mutating func intern(_ value: String) throws -> UInt32 {
      let key = UTF8Key(value: value)
      if let index = indexByBytes[key] { return index }
      guard values.count < UInt32.max else { throw EncodingError.tooManyStrings }
      guard value.utf8.count <= Int(UInt32.max) - byteCount - 4 else {
        throw EncodingError.payloadTooLarge
      }
      byteCount += 4 + value.utf8.count
      let index = UInt32(values.count)
      values.append(value)
      indexByBytes[key] = index
      return index
    }
  }

  private struct Writer {
    let buffer: UnsafeMutableRawBufferPointer
    var offset = 0

    mutating func append<T: FixedWidthInteger>(_ value: T) {
      buffer.storeBytes(of: value.littleEndian, toByteOffset: offset, as: T.self)
      offset += MemoryLayout<T>.size
    }

    mutating func append(_ bytes: UnsafeRawBufferPointer) {
      UnsafeMutableRawBufferPointer(rebasing: buffer[offset...]).copyMemory(from: bytes)
      offset += bytes.count
    }
  }

  public static func encode(_ slots: [PhotoAssetClassificationBatchSlot]) throws -> Data {
    guard let count = UInt32(exactly: slots.count) else { throw EncodingError.tooManySlots }
    // Each slot has a string index and status. Validate variable lengths before allocating.
    var size = 5 * slots.count
    for slot in slots {
      switch slot {
      case .success(let value):
        guard value.labels.count <= UInt16.max else {
          throw EncodingError.tooManyLabels(assetId: value.assetId, count: value.labels.count)
        }
        size += 2 + 8 * value.labels.count
      case .failure: size += 4
      case .duplicate, .missing: break
      }
    }
    guard size <= Int(UInt32.max) - headerByteLength else { throw EncodingError.payloadTooLarge }

    var table = StringTable(estimate: slots.count)
    var seen = Set<UInt32>(minimumCapacity: slots.count)
    var body = Data(count: size)
    try body.withUnsafeMutableBytes { buffer in
      var writer = Writer(buffer: buffer)
      for (index, slot) in slots.enumerated() {
        let asset = try table.intern(slot.assetId)
        let duplicate = !seen.insert(asset).inserted
        let markedDuplicate = if case .duplicate = slot { true } else { false }
        guard duplicate == markedDuplicate else {
          throw EncodingError.invalidDuplicateStatus(assetId: slot.assetId, slotIndex: index)
        }
        writer.append(asset)
        switch slot {
        case .missing: writer.append(UInt8(0))
        case .duplicate: writer.append(UInt8(3))
        case .failure(_, let message):
          writer.append(UInt8(2))
          writer.append(try table.intern(message))
        case .success(let value):
          writer.append(UInt8(1))
          writer.append(UInt16(value.labels.count))
          for (labelIndex, label) in value.labels.enumerated() {
            guard label.confidence.isFinite else {
              throw EncodingError.nonFiniteConfidence(assetId: value.assetId, labelIndex: labelIndex)
            }
            writer.append(try table.intern(label.identifier))
            writer.append(label.confidence.bitPattern)
          }
        }
      }
      precondition(writer.offset == size)
    }
    guard let total = UInt32(exactly: headerByteLength + table.byteCount + size) else {
      throw EncodingError.payloadTooLarge
    }
    var data = Data(count: Int(total))
    data.withUnsafeMutableBytes { buffer in
      var writer = Writer(buffer: buffer)
      for byte in magic { writer.append(byte) }
      writer.append(schemaVersion)
      writer.append(UInt16(0))
      writer.append(total)
      writer.append(count)
      writer.append(UInt32(table.values.count))
      for var value in table.values {
        value.withUTF8 { bytes in
          writer.append(UInt32(bytes.count))
          writer.append(UnsafeRawBufferPointer(bytes))
        }
      }
      body.withUnsafeBytes { writer.append($0) }
      precondition(writer.offset == total)
    }
    return data
  }
}
