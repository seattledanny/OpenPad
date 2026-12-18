import Foundation

// Version stamp: bump on every release build.
let VERSION = "v0.8.0"
let BUILD = 11
public var versionLabel: String { "\(VERSION) · build \(BUILD)" }

/// The About window's text. The builder credit is name + GitHub link only (no email, no location).
public enum AboutInfo {
    public static let version = String(VERSION.dropFirst(VERSION.hasPrefix("v") ? 1 : 0))
    public static let build = BUILD
    public static let builder = "Danny Goldfarb"
    public static let builderURL = "https://github.com/seattledanny"
    public static let repoURL = "https://github.com/seattledanny/OpenPad"
    public static let copyright = "Copyright (C) 2026 Danny Goldfarb and contributors"
}

/// Test runs give their virtual ports a per-process suffix so parallel test runs (other lanes) never cross wires.
public enum TestPorts {
    public static var suffix: String { ProcessInfo.processInfo.environment["OPENPAD_PORT_SUFFIX"] ?? "" }
    public static var sim: String { "OpenPad Sim" + suffix }
    public static var out: String { "OpenPad Out" + suffix }
    public static var appIn: String { "OpenPad In" + suffix }
}

public enum Paths {
    public static let support: URL = {
        // OPENPAD_SUPPORT = a test folder (headless tests never touch the real setup).
        let u = ProcessInfo.processInfo.environment["OPENPAD_SUPPORT"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? migratedSupport()
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    /// ~/Library/Application Support/OpenPad. One-time migration: if it does not exist yet but the folder of the
    /// app's earlier name (MF3D) does, copy that over (config, profiles, edits). The old folder is left as it was.
    static func migratedSupport(base: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]) -> URL {
        let fm = FileManager.default
        let u = base.appendingPathComponent("OpenPad", isDirectory: true), old = base.appendingPathComponent("MF3D", isDirectory: true)
        var isDir: ObjCBool = false
        if !fm.fileExists(atPath: u.path), fm.fileExists(atPath: old.path, isDirectory: &isDir), isDir.boolValue {
            let tmp = base.appendingPathComponent(".OpenPad-migrate-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
            try? fm.removeItem(at: tmp)
            do {
                try fm.copyItem(at: old, to: tmp); try fm.moveItem(at: tmp, to: u)
                migratedFromOldName = true
            } catch {
                // Copy failed (disk full, permissions): keep using the old folder this launch, try again next launch.
                try? fm.removeItem(at: tmp)
                FileHandle.standardError.write(Data("OpenPad: could not copy \(old.path) → \(u.path): \(error). Using the old folder.\n".utf8))
                return old
            }
        }
        return u
    }
    /// True when this launch copied the old MF3D folder.
    public private(set) static var migratedFromOldName = false
    public static var config: URL { support.appendingPathComponent("config.json") }
    public static let logs: URL = {
        let u = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/OpenPad", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    /// Resources folder: inside the .app, or the repo's Resources/ when run from `swift run`.
    public static let resources: URL = {
        if let r = Bundle.main.resourceURL, FileManager.default.fileExists(atPath: r.appendingPathComponent("default-config.json").path) { return r }
        if let env = ProcessInfo.processInfo.environment["OPENPAD_RESOURCES"] { return URL(fileURLWithPath: env) }
        // .build/<config>/OpenPad → repo root
        var u = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
        for _ in 0..<5 {
            if FileManager.default.fileExists(atPath: u.appendingPathComponent("Resources/default-config.json").path) { return u.appendingPathComponent("Resources") }
            u = u.deletingLastPathComponent()
        }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Resources")
    }()
    public static var ui: URL {
        let inApp = resources.appendingPathComponent("ui")
        if FileManager.default.fileExists(atPath: inApp.appendingPathComponent("index.html").path) { return inApp }
        return resources.deletingLastPathComponent().appendingPathComponent("ui")
    }
}

private let logQ = DispatchQueue(label: "openpad.log")
private let logHandle: FileHandle? = {
    let f = Paths.logs.appendingPathComponent("openpad.log")
    if !FileManager.default.fileExists(atPath: f.path) { FileManager.default.createFile(atPath: f.path, contents: nil) }
    let h = try? FileHandle(forWritingTo: f); h?.seekToEndOfFile(); return h
}()
private let stamp: DateFormatter = { let d = DateFormatter(); d.dateFormat = "HH:mm:ss.SSS"; return d }()

public func log(_ s: String) {
    let line = "\(stamp.string(from: Date())) \(s)\n"
    logQ.async { logHandle?.write(line.data(using: .utf8)!); if ProcessInfo.processInfo.environment["OPENPAD_STDOUT"] != nil { FileHandle.standardError.write(line.data(using: .utf8)!) } }
}

/// Run on main thread (sync if already there).
public func onMain(_ f: @escaping () -> Void) { if Thread.isMainThread { f() } else { DispatchQueue.main.async(execute: f) } }
