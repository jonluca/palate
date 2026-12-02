#!/usr/bin/env swift
import Foundation

struct LauncherError: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}

let usage = """
  Usage: native/ios/Build/run.swift [--simulator NAME_OR_UDID | --device [NAME_OR_UDID]] [--configuration Debug|Release]

  Defaults to a booted iPhone simulator. --device without a name selects the single connected iPhone.
  Set PALATE_DERIVED_DATA_PATH to use an existing build directory.
  """
struct Options {
  var simulator: String?
  var device: String?
  var configuration = "Debug"
  init(_ arguments: [String]) throws {
    var next = arguments[...]
    func value(_ option: String) throws -> String {
      guard let token = next.first, !token.hasPrefix("--") else {
        throw LauncherError("Missing value for " + option)
      }
      next = next.dropFirst()
      return token
    }
    while let option = next.popFirst() {
      switch option {
      case "--help", "-h":
        print(usage)
        exit(0)
      case "--simulator": simulator = try value(option)
      case "--device":
        device = (next.first.map { !$0.hasPrefix("--") } ?? false) ? try value(option) : "auto"
      case "--configuration":
        configuration = try value(option)
        guard ["Debug", "Release"].contains(configuration) else {
          throw LauncherError("Configuration must be Debug or Release.")
        }
      default: throw LauncherError("Unknown option " + option)
      }
    }
    guard device == nil || simulator == nil else {
      throw LauncherError("Choose a device or a simulator.")
    }
  }
}

@discardableResult
func run(_ tool: String, _ arguments: [String], capture: Bool = false) throws -> Data {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/" + tool)
  process.arguments = arguments
  let output = capture ? Pipe() : nil
  if let output { process.standardOutput = output }
  try process.run()
  let data = output?.fileHandleForReading.readDataToEndOfFile() ?? Data()
  process.waitUntilExit()
  guard process.terminationStatus == 0 else {
    throw LauncherError("\(tool) exited with status \(process.terminationStatus).")
  }
  return data
}

struct Simulator: Decodable {
  let name, udid, state: String
  let deviceTypeIdentifier: String?
}
struct Inventory: Decodable { let devices: [String: [Simulator]] }
func simulator(_ requested: String?) throws -> Simulator {
  let data = try run("xcrun", ["simctl", "list", "devices", "available", "-j"], capture: true)
  let inventory = try JSONDecoder().decode(Inventory.self, from: data)
  let phones = inventory.devices.filter { $0.key.contains(".iOS-") }.flatMap { runtime, devices in
    devices.compactMap { device -> (String, Simulator)? in
      guard device.deviceTypeIdentifier?.contains("iPhone") == true,
        requested == nil || requested == device.name || requested == device.udid
      else { return nil }
      return (runtime, device)
    }
  }.sorted { first, second in
    if (first.1.state == "Booted") != (second.1.state == "Booted") {
      return first.1.state == "Booted"
    }
    if first.0 != second.0 {
      return first.0.compare(second.0, options: .numeric) == .orderedDescending
    }
    return first.1.udid < second.1.udid
  }
  guard let phone = phones.first?.1 else {
    throw LauncherError(
      "No matching iPhone simulator. Use an available name or UDID, or --device for a connected iPhone."
    )
  }
  return phone
}

func physical(_ requested: String, project: URL) throws -> String {
  let data = try run(
    "xcodebuild", ["-project", project.path, "-scheme", "Palate", "-showdestinations"],
    capture: true)
  let listing = String(decoding: data, as: UTF8.self).components(
    separatedBy: "Ineligible destinations")[0]
  let pattern = try NSRegularExpression(
    pattern: #"platform:iOS,.*?\bid:([^,}]+),.*?\bname:([^}]+)"#)
  let phones = listing.split(separator: "\n").compactMap { line -> (String, String)? in
    let text = String(line)
    guard let match = pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
      let id = Range(match.range(at: 1), in: text), let label = Range(match.range(at: 2), in: text),
      !text[id].contains("placeholder")
    else { return nil }
    return (
      text[id].trimmingCharacters(in: .whitespaces),
      text[label].trimmingCharacters(in: .whitespaces)
    )
  }
  let matches = phones.filter { requested == "auto" || $0.0 == requested || $0.1 == requested }
  guard matches.count == 1, let id = matches.first?.0 else {
    let choices = phones.map { "\($0.1) (\($0.0))" }.joined(separator: ", ")
    throw LauncherError(
      "Select a connected iPhone with --device NAME_OR_UDID. Available: "
        + (choices.isEmpty ? "none" : choices))
  }
  return id
}

do {
  let settings = try Options(Array(CommandLine.arguments.dropFirst()))
  let native = URL(fileURLWithPath: #filePath).standardizedFileURL.deletingLastPathComponent()
    .deletingLastPathComponent()
  let project = native.appendingPathComponent("Palate.xcodeproj")
  let repo = native.deletingLastPathComponent().deletingLastPathComponent()
  let derived =
    ProcessInfo.processInfo.environment["PALATE_DERIVED_DATA_PATH"].map {
      URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath)
    } ?? repo.appendingPathComponent(".build/native-ios")
  let bundleID = "com.jonluca.photo-restaurant-matcher"
  let id: String
  let sdk: String
  let destination: String
  if let target = settings.device {
    id = try physical(target, project: project)
    sdk = "iphoneos"
    destination = "platform=iOS,id=" + id
  } else {
    let phone = try simulator(settings.simulator)
    id = phone.udid
    sdk = "iphonesimulator"
    destination = "platform=iOS Simulator,id=" + id
    if phone.state != "Booted" { try run("xcrun", ["simctl", "bootstatus", id, "-b"]) }
  }
  try run(
    "xcodebuild",
    [
      "-project", project.path, "-scheme", "Palate", "-configuration", settings.configuration,
      "-destination", destination, "-derivedDataPath", derived.path, "build", "-quiet",
    ])
  let app = derived.appendingPathComponent(
    "Build/Products/" + settings.configuration + "-" + sdk + "/Palate.app"
  ).path
  if settings.device != nil {
    try run("xcrun", ["devicectl", "device", "install", "app", "--device", id, app])
    try run("xcrun", ["devicectl", "device", "process", "launch", "--device", id, bundleID])
  } else {
    try run("xcrun", ["simctl", "install", id, app])
    try run("xcrun", ["simctl", "launch", id, bundleID])
    let developer: URL
    if let path = ProcessInfo.processInfo.environment["DEVELOPER_DIR"] {
      developer = URL(fileURLWithPath: path)
    } else {
      let path = String(
        decoding: try run("xcode-select", ["--print-path"], capture: true), as: UTF8.self)
      developer = URL(fileURLWithPath: path.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    let simulator = developer.appendingPathComponent("Applications/Simulator.app")
    let hub = developer.deletingLastPathComponent().appendingPathComponent(
      "Applications/DeviceHub.app")
    if FileManager.default.fileExists(atPath: simulator.path) {
      _ = try? run("open", ["-a", simulator.path, "--args", "-CurrentDeviceUDID", id])
    } else if FileManager.default.fileExists(atPath: hub.path) {
      _ = try? run("open", ["-a", hub.path])
    }
  }
} catch {
  FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
  exit(1)
}
