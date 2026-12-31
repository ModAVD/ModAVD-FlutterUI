import CryptoKit
import Darwin
import Foundation

func check(_ ok: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !ok() { fatalError(message) }
}

func checkListener() throws {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    defer { close(fd) }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    try withUnsafeMutablePointer(to: &address) { ptr in
        try ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
            try check(bind(fd, socketAddress, length) == 0 && listen(fd, 1) == 0, "test listen")
            try check(getsockname(fd, socketAddress, &length) == 0, "test port")
        }
    }
    let port = Int32(UInt16(bigEndian: address.sin_port))
    let executable = try canonicalNode(URL(fileURLWithPath: CommandLine.arguments[0])).path
    let root = URL(fileURLWithPath: executable).deletingLastPathComponent().deletingLastPathComponent()
    let app = root.appendingPathComponent("ModAVD.app/Contents/MacOS/ModAVD").path
    let candidates = [app, executable]
    try check(FileManager.default.fileExists(atPath: app), "primary app fixture")
    try check(BundledTools.matchingOwner(pid: getpid(), port: port, root: root.path,
                                         candidates: candidates) == executable, "secondary manager owns listener")
    try check(BundledTools.matchingOwner(pid: getpid(), port: port, root: root.path,
                                         candidates: [app]) == nil, "unrelated primary")
    try check(BundledTools.matchingOwner(pid: getpid(), port: port, root: root.path + "/tools",
                                         candidates: candidates) == nil, "wrong root")
    try check(try BundledTools.prepare(root: root.path, executable: executable) == ["executable": executable],
              "official tools manager discovers the display itself")
    let alias = root.appendingPathComponent("alias")
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: root)
    let linked = alias.appendingPathComponent("tools/modavd-manager").path
    try check(BundledTools.matchingOwner(pid: getpid(), port: port, root: alias.path,
                                         candidates: [linked]) == executable, "linked workspace owner")
    try FileManager.default.removeItem(at: alias)
    try check(managerOwner(getpid(), port, executable), "loopback owner")
    try check(!managerOwner(getpid(), port + 1, executable), "wrong port")
    try check(!managerOwner(getpid(), port, "/bin/sh"), "wrong executable")
    try check(!managerOwner(getppid(), port, executable), "wrong process")
}
try checkListener()

let fm = FileManager.default
let folder = try canonicalNode(fm.temporaryDirectory, directory: true)
    .appendingPathComponent("next-tests-\(UUID().uuidString)", isDirectory: true)
try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
defer { try? fm.removeItem(at: folder) }
let root = folder.appendingPathComponent("测试 workspace", isDirectory: true)
let tools = root.appendingPathComponent("sdk/platform-tools", isDirectory: true)
let exe = tools.appendingPathComponent("adb")
let meta = root.appendingPathComponent("mas-avd.json")
try fm.createDirectory(at: tools, withIntermediateDirectories: true)
let install = folder.appendingPathComponent("Library/Application Support/ModAVD/Manager.noindex/Next")
try fm.createDirectory(at: install.appendingPathComponent("tools"), withIntermediateDirectories: true)
chmod(install.path, 0o700)
let local = install.appendingPathComponent("tools/modavd-manager")
try fm.copyItem(at: URL(fileURLWithPath: CommandLine.arguments[0]), to: local)
let link = root.appendingPathComponent(".modavd-manager.noindex")
try fm.createSymbolicLink(at: link, withDestinationURL: install)
let managerPath = link.appendingPathComponent("tools/modavd-manager").path
try check(try BundledTools.prepare(root: root.path, executable: managerPath, home: folder.path)
          == ["executable": local.path], "external workspace with private Manager")
try check((try? BundledTools.prepare(root: root.path, executable: managerPath, home: root.path)) == nil,
          "unrelated private Manager")
chmod(install.path, 0o755)
try check((try? BundledTools.prepare(root: root.path, executable: managerPath, home: folder.path)) == nil,
          "public Manager install")
try fm.removeItem(at: link)
try check(try WorkspaceFiles(root.path).births.isEmpty && !fm.fileExists(atPath: meta.path),
          "no metadata is required or created")
for value in ["{}", "{\"instances\":{}}"] {
    try Data(value.utf8).write(to: meta)
    try check(try WorkspaceFiles(root.path).births.isEmpty, "empty inventory")
}
for value in ["", "[]", "{", "{\"instances\":[]}"] {
    try Data(value.utf8).write(to: meta)
    try check((try? WorkspaceFiles(root.path)) == nil, "invalid inventory")
}
try check((try? WorkspaceFiles.workspace(folder.path)) == nil, "missing SDK")
chmod(root.path, 0o707)
try check((try? WorkspaceFiles.workspace(root.path)) == nil, "world-writable root")
chmod(root.path, 0o700)

let script = """
#!/bin/sh
test "$1" = -H && test "$2" = 127.0.0.1 && test "$3" = -P && test "$4" = 31149 || exit 3
test "$5" = -s && test "$6" = emulator-31100 && test -z "$ADB_SERVER_SOCKET" || exit 4
case "$7" in
    get-state) echo device ;;
    shell) printf %s "$8" ;;
    devices) printf 'List of devices attached\\nemulator-31100\\tdevice\\nemulator-31110\\tdevice\\n\\n' ;;
    version) echo 'Android Debug Bridge' ;;
    big) /usr/bin/head -c 60000 /dev/zero | /usr/bin/tr '\\000' x ;;
    oversize) /usr/bin/head -c 90000 /dev/zero ;;
    stall) exec /bin/sleep 30 ;;
    *) exit 5 ;;
esac
"""
try Data(script.utf8).write(to: exe)
chmod(exe.path, 0o700)
var config: Object = [
    "instances": ["0": ["createdAt": "first", "engine": "next"]],
    "portBase": 31100, "adbServerPort": 31150, "scriptAdbServerPort": 31149,
]
func rewrite() throws {
    try JSONSerialization.data(withJSONObject: config).write(to: meta, options: .atomic)
}
try rewrite()
let request: Object = [
    "path": root.path, "parent": folder.path, "id": try WorkspaceFiles(root.path).id,
    "slot": 0, "created": "first", "serial": "emulator-31100", "address": "127.0.0.1:31101",
    "adb_exe": exe.path, "port_base": 31100, "adb_server_port": 31150, "script_adb_server_port": 31149,
]
let helper = URL(fileURLWithPath: CommandLine.arguments[1])
let binding = try MaaBinding(WorkspaceFiles(root.path), request: request)
try check(try binding.read(["big"]) == String(repeating: "x", count: 60000), "large ADB output")
try check((try? binding.read(["oversize"])) == nil, "oversized ADB output")
let started = Date()
try check((try? binding.read(["stall"])) == nil && Date().timeIntervalSince(started) < 10, "ADB timeout")
let alias = folder.appendingPathComponent("linked")
try fm.createSymbolicLink(at: alias, withDestinationURL: root)
try check(try canonicalNode(alias.appendingPathComponent("sdk/platform-tools/adb")).path == exe.path,
          "linked ancestor")
try check(try WorkspaceFiles.workspace(alias.path).1 == binding.id, "linked workspace")
try check((try? canonicalNode(alias, directory: true)) == nil, "other final nodes stay strict")
let bom = Data([0xef, 0xbb, 0xbf]) + (try Data(contentsOf: meta))
try bom.write(to: meta, options: .atomic)
var linkedRequest = request
linkedRequest["path"] = alias.path
try check(try MaaBinding(WorkspaceFiles(alias.path), request: linkedRequest) == binding, "BOM via alias")
var invalidParent = request
invalidParent["parent"] = alias.path
do {
    _ = try MaaExport.write(invalidParent, helper: helper)
    fatalError("invalid export parent")
} catch BridgeFailure.export {}
let result = try MaaExport.write(linkedRequest, helper: helper)
let proxy = folder.appendingPathComponent("modavd-31149-0/adb")
try check(result["path"] as? String == proxy.path && result["serial"] as? String == "emulator-31100", "pair")
do {
    _ = try MaaExport.write(request, helper: helper)
    fatalError("export overwrote an existing connection")
} catch BridgeFailure.exists {}
for name in ["MaaFramework.json", "modavd-31149-0.json", "connection.json"] {
    _ = try jsonObject(readRegular(proxy.deletingLastPathComponent().appendingPathComponent(name),
                                   limit: 16384, privateFile: true))
}
do {
    let parent = folder.appendingPathComponent("extras-output")
    let writer = root.appendingPathComponent("sdk/engine-next/bin/qemu-system-aarch64")
    let avd = root.appendingPathComponent("avd/mas_0.avd")
    for url in [parent, writer.deletingLastPathComponent(), avd] {
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
    }
    try fm.copyItem(at: exe, to: writer)
    let library = try canonicalNode(URL(fileURLWithPath: CommandLine.arguments[2]))
    var spec: Object = ["api_version": 5, "lib": library.path, "sha256": "invalid",
                        "producer_path": writer.path]
    var capture = linkedRequest
    capture["parent"] = parent.path
    capture["modavd_extras"] = spec
    try check((try? MaaExport.write(capture, helper: helper)) == nil, "incorrect library digest")
    try check(try fm.contentsOfDirectory(atPath: parent.path).isEmpty, "no partial export")
    spec["sha256"] = SHA256.hash(data: try Data(contentsOf: library)).map { String(format: "%02x", $0) }.joined()
    capture["modavd_extras"] = spec
    let out = try MaaExport.write(capture, helper: helper)
    let dir = parent.appendingPathComponent("modavd-31149-0")
    let file = dir.appendingPathComponent("MaaFramework.json")
    try check(out["extras"] as? String == file.path, "MaaFramework export")
    let adb = try jsonObject(readRegular(file, limit: 16384, privateFile: true))["adb"] as? Object
    let options = ((adb?["config"] as? Object)?["extras"] as? Object)?["modavd"] as? Object
    let profile = dir.appendingPathComponent("extras/next.conf")
    try check(options?["address"] as? String == "modavd-next:" + profile.path &&
              options?["console_port"] as? Int == 31100 && adb?["screencap_methods"] as? Int == 64 &&
              adb?["input_methods"] as? Int == 8, "explicit Next binding")
    let lines = try readRegular(profile, limit: 4096, privateFile: true)
    try check(String(decoding: lines, as: UTF8.self).components(separatedBy: "\n") ==
              ["modavd-next-v1", "31100", "0", identity(try attributes(avd, directory: true)),
               root.path, writer.path, ""], "private profile contains no token")
    try BundledTools.verifyExtras(dir.appendingPathComponent("extras/libmodavd_extras.dylib"))
}
func run(_ args: [String], _ expected: String?) throws {
    let process = Process(), pipe = Pipe()
    process.executableURL = proxy
    process.environment = ["ADB_SERVER_SOCKET": "unrelated"]
    process.arguments = args
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    try process.run()
    let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    if let expected {
        try check(process.terminationStatus == 0 && output == expected, "unexpected output for \(args)")
    } else {
        try check(process.terminationStatus != 0 && output.isEmpty, "accepted \(args)")
    }
}
let exported = proxy.deletingLastPathComponent()
let connection = exported.appendingPathComponent("connection.json")
chmod(exported.path, 0o775)
try run(["version"], nil)
chmod(exported.path, 0o755)
chmod(connection.path, 0o644)
try run(["version"], nil)
chmod(connection.path, 0o600)
let selected = ["-s", "emulator-31100"]
try run(["devices", "-l"], "List of devices attached\nemulator-31100\tdevice\n\n")
try run(["connect", "emulator-31100"], "already connected to emulator-31100\n")
try run(["version"], "Android Debug Bridge\n")
try run(selected + ["shell", "a b"], "a b")
for args in [["kill-server"], ["-P", "5037"], ["-s", "emulator-31110", "shell", "wrong"],
             ["devices", "-P", "5037"], selected + ["kill-server"]] {
    try run(args, nil)
}
config["instances"] = ["0": ["createdAt": "first", "engine": "next"],
                       "1": ["title": "changed", "createdAt": "unrelated", "engine": "next"]]
try rewrite()
try run(selected + ["get-state"], "device\n")
for (field, value) in [("scriptAdbServerPort", 5037 as Any), ("adbServerPort", 31149),
                       ("portBase", 32000), ("sdkRoot", "other"), ("shareDefaultAdbServer", true),
                       ("instances", ["0": ["createdAt": "second", "engine": "next"]]),
                       ("instances", ["0": ["createdAt": "first", "engine": "classic"]])] {
    let old = config[field]
    config[field] = value
    try rewrite()
    try run(selected + ["get-state"], nil)
    config[field] = old
}
try rewrite()
try run(selected + ["get-state"], "device\n")
try Data(script.utf8).write(to: exe, options: .atomic)
chmod(exe.path, 0o700)
try run(selected + ["get-state"], nil)
let saved = root.appendingPathComponent("other")
try fm.moveItem(at: meta, to: saved)
try fm.createSymbolicLink(at: meta, withDestinationURL: saved)
try check((try? WorkspaceFiles(root.path)) == nil, "linked config")
let games = folder.appendingPathComponent("Applications", isDirectory: true)
let named = games.appendingPathComponent("Display name.app", isDirectory: true)
try fm.createDirectory(at: named, withIntermediateDirectories: true)
let info = named.appendingPathComponent("Info.plist")
let metadata = try PropertyListSerialization.data(fromPropertyList: [
    "CFBundleIdentifier": "com.bluepoch.m.reverse1999"], format: .binary, options: 0)
try metadata.write(to: info)
try check(PlayCover.discover(in: games) == ["com.bluepoch.m.reverse1999"], "display name")
try fm.moveItem(at: info, to: folder.appendingPathComponent("external"))
try fm.createSymbolicLink(at: info, withDestinationURL: folder.appendingPathComponent("external"))
try check(PlayCover.discover(in: games).isEmpty, "linked plist")
print("Workspace identity, PlayCover metadata and Maa connection tests passed.")
