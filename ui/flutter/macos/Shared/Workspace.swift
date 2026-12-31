import Darwin
import Foundation

typealias Object = [String: Any]

enum BridgeFailure: String, Error {
    case workspace, bundle, invalid, stale, ports, preferences, exists, export, apk, failed
}

func attributes(_ url: URL, directory: Bool = false) throws -> stat {
    var info = stat()
    let kind = directory ? S_IFDIR : S_IFREG
    guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == kind else {
        throw BridgeFailure.invalid
    }
    return info
}

// POSIX keeps /private/var and /private/tmp canonical even when Foundation
// shortens their spelling. Only a selected workspace may itself be a link.
func canonicalNode(_ url: URL, directory: Bool = false) throws -> URL {
    let before = try attributes(url, directory: directory)
    guard let resolved = realpath(url.path, nil) else { throw BridgeFailure.invalid }
    defer { free(resolved) }
    let result = URL(fileURLWithPath: String(cString: resolved), isDirectory: directory)
    let after = try attributes(result, directory: directory)
    guard identity(after) == identity(before) else { throw BridgeFailure.stale }
    return result
}

func identity(_ info: stat) -> String {
    "\(info.st_dev):\(info.st_ino)"
}

func stamp(_ info: stat) -> String {
    "\(identity(info)):\(info.st_size):\(info.st_mtimespec.tv_sec):\(info.st_mtimespec.tv_nsec)"
}

func readRegular(_ url: URL, limit: Int, privateFile: Bool = false) throws -> Data {
    let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    guard fd >= 0 else { throw BridgeFailure.invalid }
    defer { close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
          info.st_size > 0, info.st_size <= limit else { throw BridgeFailure.invalid }
    if privateFile {
        guard info.st_uid == geteuid(), info.st_mode & 0o777 == 0o600, info.st_nlink == 1
        else { throw BridgeFailure.invalid }
    }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
    guard let data = try file.read(upToCount: Int(info.st_size) + 1),
          data.count == info.st_size else { throw BridgeFailure.invalid }
    return data
}

func jsonObject(_ data: Data) throws -> Object {
    guard let value = try JSONSerialization.jsonObject(with: data) as? Object
    else { throw BridgeFailure.invalid }
    return value
}

struct WorkspaceFiles {
    let root: URL
    let id: String
    let config: Object

    static func checkedRoot(_ path: String, allowLink: Bool = true) throws -> (URL, String) {
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { throw BridgeFailure.workspace }
        // Pin the directory first. Resolving an alias must not allow a different
        // directory to pass the owner and permission checks.
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | (allowLink ? 0 : O_NOFOLLOW))
        guard fd >= 0 else { throw BridgeFailure.workspace }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o002 == 0,
              let resolved = realpath(path, nil) else { throw BridgeFailure.workspace }
        defer { free(resolved) }
        let url = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
        guard !url.pathComponents.contains(where: { $0.lowercased().hasSuffix(".app") }),
              let after = try? attributes(url, directory: true), identity(after) == identity(info),
              access(url.path, R_OK | W_OK | X_OK) == 0 else { throw BridgeFailure.workspace }
        return (url, identity(info))
    }

    static func workspace(_ path: String) throws -> (URL, String) {
        let target = try checkedRoot(path)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: target.0.appendingPathComponent("sdk").path,
                                             isDirectory: &isDir), isDir.boolValue else {
            throw BridgeFailure.workspace
        }
        return target
    }

    init(_ path: String) throws {
        (root, id) = try Self.workspace(path)
        // Only the standalone Maa adapter needs this offline cross-check.
        // A new workspace has no occupants. Never manufacture a birth time.
        let file = root.appendingPathComponent("mas-avd.json")
        var info = stat()
        if lstat(file.path, &info) != 0 && errno == ENOENT {
            config = [:]
            return
        }
        guard var data = try? readRegular(file, limit: 4 << 20) else { throw BridgeFailure.workspace }
        if data.starts(with: [0xef, 0xbb, 0xbf]) { data.removeFirst(3) }
        guard let object = try? jsonObject(data), object["instances"] == nil || object["instances"] is Object else {
            throw BridgeFailure.workspace
        }
        config = object
    }

    var births: [String: String] {
        let instances = config["instances"] as? Object ?? [:]
        return instances.compactMapValues { value in
            guard let entry = value as? Object, entry["engine"] as? String == "next",
                  let created = entry["createdAt"] as? String,
                  !created.isEmpty, created.utf8.count <= 64 else { return nil }
            return created
        }
    }
}
