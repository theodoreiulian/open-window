import Foundation
import XCTest
@testable import OpenWindowKit

/// Shared test helpers restricted strictly to isolated temporary directories under `FileManager.default.temporaryDirectory`.
enum TestFixtures {
    static func makeTempHome(testCase: XCTestCase) throws -> URL {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("openwindow-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        testCase.addTeardownBlock {
            try? FileManager.default.removeItem(at: base)
        }
        return base
    }

    static func makeSyntheticX86_64MachO(at url: URL) throws {
        var bytes: [UInt8] = [
            0xCF, 0xFA, 0xED, 0xFE, // MH_MAGIC_64 (LE)
            0x07, 0x00, 0x00, 0x01, // CPU_TYPE_X86_64 = 0x01000007 (LE)
            0x03, 0x00, 0x00, 0x00, // CPU_SUBTYPE_X86_64_ALL
            0x02, 0x00, 0x00, 0x00, // MH_EXECUTE
            0x00, 0x00, 0x00, 0x00, // ncmds
            0x00, 0x00, 0x00, 0x00, // sizeofcmds
            0x00, 0x00, 0x00, 0x00, // flags
            0x00, 0x00, 0x00, 0x00  // reserved
        ]
        bytes.append(contentsOf: [UInt8](repeating: 0, count: 32))
        try Data(bytes).write(to: url)
    }

    static func makeSyntheticARM64MachO(at url: URL) throws {
        let bytes: [UInt8] = [
            0xCF, 0xFA, 0xED, 0xFE, // MH_MAGIC_64 (LE)
            0x0C, 0x00, 0x00, 0x01, // CPU_TYPE_ARM64 = 0x0100000C (LE)
            0x00, 0x00, 0x00, 0x00,
            0x02, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x00
        ]
        try Data(bytes).write(to: url)
    }

    static func makeSynthetic32BitMachO(at url: URL) throws {
        let bytes: [UInt8] = [
            0xCE, 0xFA, 0xED, 0xFE, // MH_MAGIC (32-bit LE)
            0x07, 0x00, 0x00, 0x00, // CPU_TYPE_I386
            0x03, 0x00, 0x00, 0x00,
            0x02, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x00
        ]
        try Data(bytes).write(to: url)
    }

    static func makeSyntheticFatMachO(
        at url: URL,
        architectures: [UInt32]
    ) throws {
        var data = Data()
        func appendBE32(_ v: UInt32) {
            var be = v.bigEndian
            data.append(Data(bytes: &be, count: 4))
        }

        appendBE32(0xCAFE_BABE) // FAT_MAGIC
        appendBE32(UInt32(architectures.count))

        let tableEnd = 8 + architectures.count * 20
        let firstSliceOffset = ((tableEnd + 63) / 64) * 64

        for (idx, cpu) in architectures.enumerated() {
            let sliceOffset = UInt32(firstSliceOffset + idx * 64)
            appendBE32(cpu)
            appendBE32(cpu == MachOInspector.cpuTypeX86_64 ? 3 : 0)
            appendBE32(sliceOffset)
            appendBE32(32)
            appendBE32(14)
        }

        for (idx, cpu) in architectures.enumerated() {
            let sliceOffset = firstSliceOffset + idx * 64
            while data.count < sliceOffset { data.append(0) }
            var magicLE = UInt32(0xFEED_FACF).littleEndian
            var cpuLE = cpu.littleEndian
            data.append(Data(bytes: &magicLE, count: 4))
            data.append(Data(bytes: &cpuLE, count: 4))
            data.append(Data(repeating: 0, count: 24))
        }

        try data.write(to: url)
    }

    static func makeSyntheticRuntime(
        at root: URL,
        includeDXMT: Bool = true,
        includeDXVK: Bool = false,
        includeDXMTUnix: Bool = true,
        includeDXVKUnix: Bool = false,
        verifyArchitecture: Bool = true
    ) throws -> WineRuntime {
        let fm = FileManager.default
        let binDir = root.appendingPathComponent("bin", isDirectory: true)
        try fm.createDirectory(at: binDir, withIntermediateDirectories: true)

        if includeDXMT {
            for sub in ["x86_64-windows", "i386-windows"] {
                try fm.createDirectory(
                    at: root.appendingPathComponent("lib/graphics/dxmt/\(sub)", isDirectory: true),
                    withIntermediateDirectories: true
                )
            }
            if includeDXMTUnix {
                try fm.createDirectory(
                    at: root.appendingPathComponent("lib/graphics/dxmt/x86_64-unix", isDirectory: true),
                    withIntermediateDirectories: true
                )
            }
        }

        if includeDXVK {
            for sub in ["x86_64-windows", "i386-windows"] {
                try fm.createDirectory(
                    at: root.appendingPathComponent("lib/graphics/dxvk/\(sub)", isDirectory: true),
                    withIntermediateDirectories: true
                )
            }
            if includeDXVKUnix {
                try fm.createDirectory(
                    at: root.appendingPathComponent("lib/graphics/dxvk/x86_64-unix", isDirectory: true),
                    withIntermediateDirectories: true
                )
            }
        }

        let manifestJSON = """
        {
          "schemaVersion": 1,
          "version": "0.1.0-test",
          "arch": "x86_64",
          "components": {
            "wine": { "version": "10.0", "license": "LGPL-2.1" }
          }
        }
        """
        try Data(manifestJSON.utf8).write(to: root.appendingPathComponent("manifest.json"))
        try makeSyntheticX86_64MachO(at: binDir.appendingPathComponent("wine"))
        try makeSyntheticX86_64MachO(at: binDir.appendingPathComponent("wineserver"))
        return try WineRuntime.load(at: root, source: .explicitPath, verifyArchitecture: verifyArchitecture)
    }

    static func makeScriptedMockRuntime(
        at root: URL,
        targetCommand: String = "/usr/bin/true",
        wineScriptBody: String? = nil,
        wineserverScriptBody: String? = nil,
        includeDXMT: Bool = true
    ) throws -> WineRuntime {
        let fm = FileManager.default
        let binDir = root.appendingPathComponent("bin", isDirectory: true)
        try fm.createDirectory(at: binDir, withIntermediateDirectories: true)
        if includeDXMT {
            try fm.createDirectory(
                at: root.appendingPathComponent("lib/graphics/dxmt/x86_64-windows", isDirectory: true),
                withIntermediateDirectories: true
            )
            try fm.createDirectory(
                at: root.appendingPathComponent("lib/graphics/dxmt/i386-windows", isDirectory: true),
                withIntermediateDirectories: true
            )
        }
        try Data("{\"version\":\"1.0\"}".utf8).write(to: root.appendingPathComponent("manifest.json"))

        let wineURL = binDir.appendingPathComponent("wine")
        let serverURL = binDir.appendingPathComponent("wineserver")
        let wineScript = wineScriptBody ?? "#!/bin/sh\nexec \"\(targetCommand)\" \"$@\"\n"
        let serverScript = wineserverScriptBody ?? "#!/bin/sh\nexit 0\n"
        try Data(wineScript.utf8).write(to: wineURL)
        try Data(serverScript.utf8).write(to: serverURL)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wineURL.path)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: serverURL.path)
        return try WineRuntime.load(at: root, verifyArchitecture: false)
    }

    static func makeD3DMetalTree(
        at root: URL,
        layoutSubdir: String = "",
        includeSharedLib: Bool = true,
        includeWineDLL: Bool = true,
        plistVersion: String? = nil
    ) throws {
        let fm = FileManager.default
        let base = layoutSubdir.isEmpty ? root : root.appendingPathComponent(layoutSubdir, isDirectory: true)
        let extDir = base.appendingPathComponent("external", isDirectory: true)
        let wineDir = base.appendingPathComponent("wine", isDirectory: true)
        try fm.createDirectory(at: extDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: wineDir, withIntermediateDirectories: true)

        if includeSharedLib {
            try Data([0x01, 0x02]).write(to: extDir.appendingPathComponent("libd3dshared.dylib"))
        }
        if includeWineDLL {
            for arch in ["x86_64-windows", "i386-windows"] {
                let archDir = wineDir.appendingPathComponent(arch, isDirectory: true)
                try fm.createDirectory(at: archDir, withIntermediateDirectories: true)
                try Data([0x4D, 0x5A]).write(to: archDir.appendingPathComponent("d3d12.dll"))
            }
        }
        if let plistVersion {
            let resourcesDir = extDir.appendingPathComponent("D3DMetal.framework/Resources", isDirectory: true)
            try fm.createDirectory(at: resourcesDir, withIntermediateDirectories: true)
            let plist: [String: Any] = ["CFBundleShortVersionString": plistVersion]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: resourcesDir.appendingPathComponent("Info.plist"))
        }
    }
}

/// Thread-safe URLProtocol mock for offline HTTPS download tests under Swift 6 strict concurrency.
final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)

    private final class Registry: @unchecked Sendable {
        private let lock = NSLock()
        private var handlers: [String: Handler] = [:]

        func setHandler(_ handler: Handler?, forURLString urlString: String) {
            lock.lock()
            handlers[urlString] = handler
            lock.unlock()
        }

        func handler(for request: URLRequest) -> Handler? {
            guard let url = request.url?.absoluteString else { return nil }
            lock.lock()
            let result = handlers[url]
            lock.unlock()
            return result
        }
    }

    private static let registry = Registry()

    static func register(url: URL, handler: @escaping Handler) {
        registry.setHandler(handler, forURLString: url.absoluteString)
    }

    static func unregister(url: URL) {
        registry.setHandler(nil, forURLString: url.absoluteString)
    }

    static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let handler = Self.registry.handler(for: request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
            return
        }

        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !data.isEmpty {
                client?.urlProtocol(self, didLoad: data)
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
