import CryptoKit
import Darwin
import Foundation

enum MaaExport {
    /// Only copy the bytes attested by the already authenticated HTTP Manager.
    /// Verify the finished copy, without loading library code into Flutter.
    private static func extras(_ value: Any, binding: MaaBinding, staging: URL,
                               destination: URL, save: (String, Data) throws -> Void) throws -> Object {
        let library = "extras/libmodavd_extras.dylib"
        let profile = "extras/next.conf"
        guard let spec = value as? Object, spec["api_version"] as? Int == 5,
              let path = spec["lib"] as? String, path.hasSuffix("/" + library),
              let producer = spec["producer_path"] as? String,
              producer.hasSuffix("/engine-next/bin/qemu-system-aarch64"),
              [binding.path, producer, path].allSatisfy({
                  $0.hasPrefix("/") && !$0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
              }), let expected = spec["sha256"] as? String,
              let source = try? canonicalNode(URL(fileURLWithPath: path)), source.path == path,
              let writer = try? canonicalNode(URL(fileURLWithPath: producer)), writer.path == producer,
              access(producer, X_OK) == 0 else { throw BridgeFailure.export }
        let avd = URL(fileURLWithPath: binding.path, isDirectory: true)
            .appendingPathComponent("avd/mas_\(binding.slot).avd", isDirectory: true)
        guard try canonicalNode(avd, directory: true).path == avd.path else { throw BridgeFailure.stale }
        let info = try attributes(avd, directory: true)
        let data = try readRegular(source, limit: 16 << 20)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard expected == digest, info.st_uid == geteuid(),
              mkdir(staging.appendingPathComponent("extras").path, 0o700) == 0 else {
            throw BridgeFailure.export
        }
        try save(library, data)
        let local = staging.appendingPathComponent(library)
        guard chmod(local.path, 0o700) == 0 else { throw BridgeFailure.export }
        try BundledTools.verifyExtras(local)
        let port = binding.base + binding.slot * 10
        // v4 clients pass just the address and console port. The v5 library
        // reads this private binding and rechecks the AVD on each reattach.
        let fields = ["modavd-next-v1", String(port), String(binding.slot), identity(info),
                      binding.path, producer, ""]
        try save(profile, Data(fields.joined(separator: "\n").utf8))
        let options: Object = [
            "enable": true, "lib": destination.appendingPathComponent(library).path,
            "address": "modavd-next:" + destination.appendingPathComponent(profile).path,
            "console_port": port,
        ]
        return ["extras": ["modavd": options]]
    }

    static func write(_ request: Object, helper: URL) throws -> Object {
        guard let path = request["path"] as? String, let parent = request["parent"] as? String,
              parent.hasPrefix("/"), parent.unicodeScalars.allSatisfy({
                  CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "/._-")).contains($0)
              }) else { throw BridgeFailure.export }
        guard let (base, _) = try? WorkspaceFiles.checkedRoot(parent, allowLink: false) else {
            throw BridgeFailure.export
        }
        let binding = try MaaBinding(WorkspaceFiles(path), request: request)
        try binding.checkDevice()

        let name = "modavd-\(binding.port)-\(binding.slot)"
        let destination = base.appendingPathComponent(name, isDirectory: true)
        let adb = destination.appendingPathComponent("adb").path
        let profile: Object = [
            "connection": ["preset": "ADB", "adb_path": adb,
                           "address": binding.serial, "config": "CompatMac"],
            "instance_options": ["touch_mode": "ADB"],
        ]
        let staging = base.appendingPathComponent(".modavd-\(UUID().uuidString)", isDirectory: true)
        guard mkdir(staging.path, 0o700) == 0 else { throw BridgeFailure.export }
        var committed = false
        defer { if !committed { try? FileManager.default.removeItem(at: staging) } }
        func save(_ name: String, _ data: Data) throws {
            let file = staging.appendingPathComponent(name)
            try data.write(to: file, options: .withoutOverwriting)
            guard chmod(file.path, 0o600) == 0 else { throw BridgeFailure.export }
        }
        try save("connection.json", JSONEncoder().encode(binding))
        var controller: Object = ["name": "ModAVD \(binding.slot)", "adb_path": adb, "address": binding.serial]
        var result = ["path": adb, "serial": binding.serial]
        if let value = request["modavd_extras"] {
            let config = try extras(value, binding: binding, staging: staging, destination: destination, save: save)
            controller["config"] = config
            controller["screencap_methods"] = 1 << 6 // MaaAdbScreencapMethod_EmulatorExtras
            controller["input_methods"] = 1 << 3 // MaaAdbInputMethod_EmulatorExtras
            result["extras"] = destination.appendingPathComponent("MaaFramework.json").path
        }
        let framework: Object = ["controller": ["name": "ADB"], "adb": controller]
        for (file, value) in [("\(name).json", profile), ("MaaFramework.json", framework)] {
            try save(file, JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]))
        }
        let target = staging.appendingPathComponent("adb")
        try FileManager.default.copyItem(at: helper, to: target)
        guard chmod(target.path, 0o700) == 0 else { throw BridgeFailure.export }
        // Compare just the selected binding after the probe. No script
        // regeneration and no reference to a stale inventory snapshot.
        try binding.validate()
        guard renamex_np(staging.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            throw errno == EEXIST ? BridgeFailure.exists : BridgeFailure.export
        }
        committed = true
        return result
    }
}
