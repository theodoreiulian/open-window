import Darwin
import Foundation

/// Graphics translation backend for Direct3D -> Metal/OpenGL.
public enum GraphicsBackend: String, Codable, Sendable, CaseIterable, Hashable {
    case auto
    case d3dmetal
    case dxmt
    case dxvk
    case wined3d
}

/// Metadata for a single component recorded in a runtime `manifest.json`.
public struct RuntimeComponent: Codable, Sendable, Equatable {
    public var name: String
    public var version: String
    public var sourceURL: String?
    public var sha256: String?
    public var license: String?

    public init(
        name: String,
        version: String,
        sourceURL: String? = nil,
        sha256: String? = nil,
        license: String? = nil
    ) {
        self.name = name
        self.version = version
        self.sourceURL = sourceURL
        self.sha256 = sha256
        self.license = license
    }
}

/// Describes the bundled or overridden Wine runtime (`manifest.json`).
///
/// Supports `components` encoded either as a JSON array of `RuntimeComponent` objects
/// or as a JSON object keyed by component name.
public struct RuntimeManifest: Codable, Sendable, Equatable {
    public var schemaVersion: Int?
    public var version: String
    public var builtAt: String?
    public var arch: String?
    public var components: [RuntimeComponent]

    public init(
        schemaVersion: Int? = 1,
        version: String,
        builtAt: String? = nil,
        arch: String? = "x86_64",
        components: [RuntimeComponent] = []
    ) {
        self.schemaVersion = schemaVersion
        self.version = version
        self.builtAt = builtAt
        self.arch = arch
        self.components = components
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case version
        case builtAt
        case arch
        case components
    }

    private struct DictionaryComponentPayload: Decodable {
        var name: String?
        var version: String
        var sourceURL: String?
        var sha256: String?
        var license: String?
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion)
        self.version = try container.decode(String.self, forKey: .version)
        self.builtAt = try container.decodeIfPresent(String.self, forKey: .builtAt)
        self.arch = try container.decodeIfPresent(String.self, forKey: .arch)

        if !container.contains(.components) {
            self.components = []
            return
        }

        if let array = try? container.decode([RuntimeComponent].self, forKey: .components) {
            self.components = array
            return
        }

        if let dict = try? container.decode([String: DictionaryComponentPayload].self, forKey: .components) {
            self.components = dict.keys.sorted().compactMap { key in
                guard let payload = dict[key] else { return nil }
                return RuntimeComponent(
                    name: payload.name ?? key,
                    version: payload.version,
                    sourceURL: payload.sourceURL,
                    sha256: payload.sha256,
                    license: payload.license
                )
            }
            return
        }

        if let stringDict = try? container.decode([String: String].self, forKey: .components) {
            self.components = stringDict.keys.sorted().compactMap { key in
                guard let version = stringDict[key] else { return nil }
                return RuntimeComponent(name: key, version: version)
            }
            return
        }

        throw DecodingError.typeMismatch(
            [RuntimeComponent].self,
            DecodingError.Context(
                codingPath: container.codingPath + [CodingKeys.components],
                debugDescription: "Expected 'components' to be an array of component objects or a dictionary keyed by component name."
            )
        )
    }
}

/// How a `WineRuntime` was discovered.
public enum RuntimeSource: String, Codable, Sendable, Equatable {
    case environmentOverride
    case appBundle
    case explicitPath
}

/// Rosetta 2 capability report for running x86_64 Wine binaries on Apple Silicon.
public struct RosettaStatus: Codable, Sendable, Equatable {
    public let isAppleSilicon: Bool
    public let isRosettaAvailable: Bool
    public let isCurrentProcessTranslated: Bool

    public init(
        isAppleSilicon: Bool,
        isRosettaAvailable: Bool,
        isCurrentProcessTranslated: Bool
    ) {
        self.isAppleSilicon = isAppleSilicon
        self.isRosettaAvailable = isRosettaAvailable
        self.isCurrentProcessTranslated = isCurrentProcessTranslated
    }
}

/// Checks whether Rosetta 2 is available on the current Mac.
public protocol RosettaChecking: Sendable {
    func check() async -> RosettaStatus
}

/// Live system Rosetta 2 checker using `sysctlbyname` and `/usr/bin/arch -x86_64 /usr/bin/true`.
public struct SystemRosettaChecker: RosettaChecking {
    public init() {}

    public func check() async -> RosettaStatus {
        let isAppleSilicon = Self.sysctlInt32("hw.optional.arm64") == 1
        let isTranslated = Self.sysctlInt32("sysctl.proc_translated") == 1
        let isRosettaAvailable = await Self.probeX86_64Execution()
        return RosettaStatus(
            isAppleSilicon: isAppleSilicon,
            isRosettaAvailable: isRosettaAvailable,
            isCurrentProcessTranslated: isTranslated
        )
    }

    private static func sysctlInt32(_ name: String) -> Int32? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let rc = name.withCString { cName in
            sysctlbyname(cName, &value, &size, nil, 0)
        }
        guard rc == 0 else { return nil }
        return value
    }

    private static func probeX86_64Execution() async -> Bool {
        let archURL = URL(fileURLWithPath: "/usr/bin/arch")
        guard FileManager.default.isExecutableFile(atPath: archURL.path) else {
            return false
        }

        return await withCheckedContinuation { continuation in
            let state = ContinuationOnce<Bool>()
            let process = Process()
            process.executableURL = archURL
            process.arguments = ["-x86_64", "/usr/bin/true"]
            process.environment = ["PATH": "/usr/bin:/bin"]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { finished in
                state.resume(continuation, with: finished.terminationStatus == 0)
            }
            do {
                try process.run()
            } catch {
                state.resume(continuation, with: false)
            }
        }
    }
}

private final class ContinuationOnce<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var resumed = false

    func resume(_ continuation: CheckedContinuation<T, Never>, with value: T) {
        lock.lock()
        guard !resumed else {
            lock.unlock()
            return
        }
        resumed = true
        lock.unlock()
        continuation.resume(returning: value)
    }
}

/// Represents a user-imported Apple D3DMetal component.
public struct D3DMetalComponent: Codable, Sendable, Equatable {
    public let version: String
    public let rootURL: URL
    public let externalURL: URL
    public let wineURL: URL
    public let d3dSharedLibraryURL: URL?

    public init(
        version: String,
        rootURL: URL,
        externalURL: URL,
        wineURL: URL,
        d3dSharedLibraryURL: URL? = nil
    ) {
        self.version = version
        self.rootURL = rootURL
        self.externalURL = externalURL
        self.wineURL = wineURL
        self.d3dSharedLibraryURL = d3dSharedLibraryURL
    }
}

/// Pure-Swift Mach-O header inspector verifying 64-bit x86_64 slices (single or Universal/Fat).
public struct MachOInspector: Sendable {
    public static let cpuTypeX86_64: UInt32 = 0x0100_0007
    public static let cpuTypeARM64: UInt32 = 0x0100_000C

    private static let mhMagic32: UInt32 = 0xFEED_FACE
    private static let mhCigam32: UInt32 = 0xCEFA_EDFE
    private static let mhMagic64: UInt32 = 0xFEED_FACF
    private static let mhCigam64: UInt32 = 0xCFFA_EDFE
    private static let fatMagic: UInt32 = 0xCAFE_BABE
    private static let fatCigam: UInt32 = 0xBEBA_FECA
    private static let fatMagic64: UInt32 = 0xCAFE_BABF
    private static let fatCigam64: UInt32 = 0xBFBA_FECA

    public init() {}

    public func verifyX86_64MachO(at url: URL) throws {
        try Self.verifyX86_64MachO(at: url)
    }

    public static func verifyX86_64MachO(at url: URL) throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              !isDirectory.boolValue
        else {
            throw OpenWindowError.runtimeInvalid(path: url.path, reason: "Binary does not exist or is a directory.")
        }

        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw OpenWindowError.runtimeInvalid(
                path: url.path,
                reason: "Unable to open binary: \(error.localizedDescription)"
            )
        }
        defer { try? handle.close() }

        let fileSize: UInt64
        do {
            fileSize = try handle.seekToEnd()
            try handle.seek(toOffset: 0)
        } catch {
            throw OpenWindowError.runtimeInvalid(
                path: url.path,
                reason: "Unable to read binary size: \(error.localizedDescription)"
            )
        }

        guard fileSize >= 8 else {
            throw OpenWindowError.runtimeInvalid(path: url.path, reason: "File is too small to be a Mach-O binary.")
        }

        let headerBytes = try readBytes(from: handle, offset: 0, count: Int(min(fileSize, 4096)), path: url.path)
        guard let rawMagicBE = readUInt32BE(headerBytes, at: 0) else {
            throw OpenWindowError.runtimeInvalid(path: url.path, reason: "Failed to read Mach-O magic header.")
        }
        let rawMagicLE = rawMagicBE.byteSwapped

        // Single-arch 64-bit Mach-O (host little-endian on Apple platforms is MH_MAGIC_64 = 0xFEEDFACF)
        if rawMagicLE == mhMagic64 {
            guard let cpuType = readUInt32LE(headerBytes, at: 4) else {
                throw OpenWindowError.runtimeInvalid(path: url.path, reason: "Truncated Mach-O 64-bit header.")
            }
            try validateCPUType(cpuType, path: url.path)
            return
        }

        if rawMagicBE == mhMagic64 {
            guard let cpuType = readUInt32BE(headerBytes, at: 4) else {
                throw OpenWindowError.runtimeInvalid(path: url.path, reason: "Truncated Mach-O 64-bit header.")
            }
            try validateCPUType(cpuType, path: url.path)
            return
        }

        if rawMagicLE == mhMagic32 || rawMagicBE == mhMagic32 || rawMagicLE == mhCigam32 || rawMagicBE == mhCigam32 {
            throw OpenWindowError.runtimeInvalid(
                path: url.path,
                reason: "32-bit Mach-O binary is not supported; expected 64-bit x86_64 Mach-O."
            )
        }

        // Universal / Fat Mach-O (32-bit arch table)
        if rawMagicBE == fatMagic || rawMagicLE == fatMagic {
            let bigEndianTable = (rawMagicBE == fatMagic)
            try verifyFatMachO(
                handle: handle,
                fileSize: fileSize,
                is64BitTable: false,
                bigEndianTable: bigEndianTable,
                path: url.path
            )
            return
        }

        // Universal / Fat Mach-O (64-bit arch table)
        if rawMagicBE == fatMagic64 || rawMagicLE == fatMagic64 {
            let bigEndianTable = (rawMagicBE == fatMagic64)
            try verifyFatMachO(
                handle: handle,
                fileSize: fileSize,
                is64BitTable: true,
                bigEndianTable: bigEndianTable,
                path: url.path
            )
            return
        }

        // Explicitly catch MH_CIGAM_64 when rawMagicLE == 0xCFFAEDFE (covered by rawMagicBE == mhMagic64 above)
        _ = (mhCigam64, fatCigam, fatCigam64)
        throw OpenWindowError.runtimeInvalid(path: url.path, reason: "Not a valid Mach-O binary.")
    }

    private static func verifyFatMachO(
        handle: FileHandle,
        fileSize: UInt64,
        is64BitTable: Bool,
        bigEndianTable: Bool,
        path: String
    ) throws {
        let header = try readBytes(from: handle, offset: 0, count: 8, path: path)
        guard let nfatRaw = bigEndianTable ? readUInt32BE(header, at: 4) : readUInt32LE(header, at: 4) else {
            throw OpenWindowError.runtimeInvalid(path: path, reason: "Truncated Fat Mach-O header.")
        }
        guard nfatRaw > 0 && nfatRaw <= 64 else {
            throw OpenWindowError.runtimeInvalid(path: path, reason: "Invalid Fat Mach-O architecture count (\(nfatRaw)).")
        }

        let entrySize: UInt64 = is64BitTable ? 32 : 20
        let tableSize = UInt64(nfatRaw) * entrySize
        guard 8 + tableSize <= fileSize else {
            throw OpenWindowError.runtimeInvalid(path: path, reason: "Truncated Fat Mach-O architecture table.")
        }

        let tableBytes = try readBytes(from: handle, offset: 8, count: Int(tableSize), path: path)
        var foundX86_64 = false
        var foundArchitectures: [String] = []

        for index in 0..<Int(nfatRaw) {
            let base = index * Int(entrySize)
            guard let cpuType = bigEndianTable ? readUInt32BE(tableBytes, at: base) : readUInt32LE(tableBytes, at: base) else {
                continue
            }
            foundArchitectures.append(describeCPUType(cpuType))
            guard cpuType == cpuTypeX86_64 else {
                continue
            }

            let sliceOffset: UInt64
            let sliceSize: UInt64
            if is64BitTable {
                guard let off = bigEndianTable ? readUInt64BE(tableBytes, at: base + 8) : readUInt64LE(tableBytes, at: base + 8),
                      let sz = bigEndianTable ? readUInt64BE(tableBytes, at: base + 16) : readUInt64LE(tableBytes, at: base + 16)
                else {
                    throw OpenWindowError.runtimeInvalid(path: path, reason: "Truncated Fat64 slice descriptor.")
                }
                sliceOffset = off
                sliceSize = sz
            } else {
                guard let off = bigEndianTable ? readUInt32BE(tableBytes, at: base + 8) : readUInt32LE(tableBytes, at: base + 8),
                      let sz = bigEndianTable ? readUInt32BE(tableBytes, at: base + 12) : readUInt32LE(tableBytes, at: base + 12)
                else {
                    throw OpenWindowError.runtimeInvalid(path: path, reason: "Truncated Fat slice descriptor.")
                }
                sliceOffset = UInt64(off)
                sliceSize = UInt64(sz)
            }

            guard sliceSize >= 8, sliceOffset + sliceSize <= fileSize else {
                throw OpenWindowError.runtimeInvalid(path: path, reason: "Fat Mach-O x86_64 slice is out of bounds.")
            }

            let sliceHeader = try readBytes(from: handle, offset: sliceOffset, count: 8, path: path)
            guard let sliceMagicBE = readUInt32BE(sliceHeader, at: 0) else {
                throw OpenWindowError.runtimeInvalid(path: path, reason: "Unable to read x86_64 slice header.")
            }
            let sliceMagicLE = sliceMagicBE.byteSwapped
            let sliceCPU: UInt32?
            if sliceMagicLE == mhMagic64 {
                sliceCPU = readUInt32LE(sliceHeader, at: 4)
            } else if sliceMagicBE == mhMagic64 {
                sliceCPU = readUInt32BE(sliceHeader, at: 4)
            } else {
                sliceCPU = nil
            }
            guard let confirmedCPU = sliceCPU, confirmedCPU == cpuTypeX86_64 else {
                throw OpenWindowError.runtimeInvalid(
                    path: path,
                    reason: "Fat Mach-O x86_64 slice does not contain a valid 64-bit x86_64 Mach-O header."
                )
            }
            foundX86_64 = true
            break
        }

        if !foundX86_64 {
            let foundDesc = foundArchitectures.isEmpty ? "none" : foundArchitectures.joined(separator: ", ")
            throw OpenWindowError.runtimeInvalid(
                path: path,
                reason: "Universal Mach-O lacks an x86_64 slice (found: \(foundDesc))."
            )
        }
    }

    private static func validateCPUType(_ cpuType: UInt32, path: String) throws {
        if cpuType == cpuTypeX86_64 {
            return
        }
        throw OpenWindowError.runtimeInvalid(
            path: path,
            reason: "Expected x86_64 Mach-O binary, found \(describeCPUType(cpuType))."
        )
    }

    private static func describeCPUType(_ cpuType: UInt32) -> String {
        switch cpuType {
        case cpuTypeX86_64:
            return "x86_64"
        case cpuTypeARM64:
            return "arm64"
        default:
            return String(format: "0x%08X", cpuType)
        }
    }

    private static func readBytes(from handle: FileHandle, offset: UInt64, count: Int, path: String) throws -> [UInt8] {
        do {
            try handle.seek(toOffset: offset)
            guard let data = try handle.read(upToCount: count), data.count == count else {
                throw OpenWindowError.runtimeInvalid(path: path, reason: "Unexpected end of Mach-O file.")
            }
            return [UInt8](data)
        } catch let error as OpenWindowError {
            throw error
        } catch {
            throw OpenWindowError.runtimeInvalid(
                path: path,
                reason: "Failed reading Mach-O bytes: \(error.localizedDescription)"
            )
        }
    }

    private static func readUInt32LE(_ bytes: [UInt8], at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= bytes.count else { return nil }
        return UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    private static func readUInt32BE(_ bytes: [UInt8], at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= bytes.count else { return nil }
        return (UInt32(bytes[offset]) << 24)
            | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8)
            | UInt32(bytes[offset + 3])
    }

    private static func readUInt64LE(_ bytes: [UInt8], at offset: Int) -> UInt64? {
        guard offset >= 0, offset + 8 <= bytes.count else { return nil }
        var value: UInt64 = 0
        for i in 0..<8 {
            value |= UInt64(bytes[offset + i]) << (UInt64(i) * 8)
        }
        return value
    }

    private static func readUInt64BE(_ bytes: [UInt8], at offset: Int) -> UInt64? {
        guard offset >= 0, offset + 8 <= bytes.count else { return nil }
        var value: UInt64 = 0
        for i in 0..<8 {
            value = (value << 8) | UInt64(bytes[offset + i])
        }
        return value
    }
}

/// Represents a validated Wine runtime tree (ARCHITECTURE.md §4).
public struct WineRuntime: Sendable, Equatable {
    public let rootURL: URL
    public let source: RuntimeSource
    public let manifest: RuntimeManifest

    public init(rootURL: URL, source: RuntimeSource, manifest: RuntimeManifest) {
        self.rootURL = rootURL
        self.source = source
        self.manifest = manifest
    }

    public var binURL: URL {
        rootURL.appendingPathComponent("bin", isDirectory: true)
    }

    public var wineBinaryURL: URL {
        binURL.appendingPathComponent("wine", isDirectory: false)
    }

    public var wineserverBinaryURL: URL {
        binURL.appendingPathComponent("wineserver", isDirectory: false)
    }

    public var libURL: URL {
        rootURL.appendingPathComponent("lib", isDirectory: true)
    }

    public var wineLibURL: URL {
        libURL.appendingPathComponent("wine", isDirectory: true)
    }

    public var wineUnixLibURL: URL {
        libURL.appendingPathComponent("wine/x86_64-unix", isDirectory: true)
    }

    public var wine64WindowsLibURL: URL {
        libURL.appendingPathComponent("wine/x86_64-windows", isDirectory: true)
    }

    public var wine32WindowsLibURL: URL {
        libURL.appendingPathComponent("wine/i386-windows", isDirectory: true)
    }

    public var graphicsRootURL: URL {
        libURL.appendingPathComponent("graphics", isDirectory: true)
    }

    public var shareWineURL: URL {
        rootURL.appendingPathComponent("share/wine", isDirectory: true)
    }

    /// Discovers the Wine runtime using `OW_RUNTIME` -> `bundleResourceURL/runtime` -> `executableURL/../../Resources/runtime`.
    public static func locate(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        bundleResourceURL: URL? = Bundle.main.resourceURL,
        executableURL: URL? = Bundle.main.executableURL,
        verifyArchitecture: Bool = true
    ) throws -> WineRuntime {
        var searchedPaths: [String] = []
        let fm = FileManager.default

        if let rawOverride = environment["OW_RUNTIME"], !rawOverride.isEmpty {
            let overrideURL = URL(fileURLWithPath: rawOverride, isDirectory: true).standardizedFileURL
            searchedPaths.append(overrideURL.path)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: overrideURL.path, isDirectory: &isDir), isDir.boolValue else {
                throw OpenWindowError.runtimeNotFound(searchedPaths: searchedPaths)
            }
            return try load(at: overrideURL, source: .environmentOverride, verifyArchitecture: verifyArchitecture)
        }

        var candidates: [URL] = []
        if let bundleResourceURL {
            candidates.append(
                bundleResourceURL
                    .appendingPathComponent("runtime", isDirectory: true)
                    .standardizedFileURL
            )
        }
        if let executableURL {
            let exeDerived = executableURL
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Resources/runtime", isDirectory: true)
                .standardizedFileURL
            if !candidates.contains(where: { $0.path == exeDerived.path }) {
                candidates.append(exeDerived)
            }
        }

        for candidate in candidates {
            searchedPaths.append(candidate.path)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: candidate.path, isDirectory: &isDir), isDir.boolValue {
                return try load(at: candidate, source: .appBundle, verifyArchitecture: verifyArchitecture)
            }
        }

        throw OpenWindowError.runtimeNotFound(searchedPaths: searchedPaths)
    }

    /// Loads and validates a Wine runtime from an explicit directory.
    public static func load(
        at rootURL: URL,
        source: RuntimeSource = .explicitPath,
        verifyArchitecture: Bool = true
    ) throws -> WineRuntime {
        let fm = FileManager.default
        let standardizedRoot = rootURL.standardizedFileURL
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: standardizedRoot.path, isDirectory: &isDir), isDir.boolValue else {
            throw OpenWindowError.runtimeInvalid(
                path: standardizedRoot.path,
                reason: "Runtime directory does not exist."
            )
        }

        let manifestURL = standardizedRoot.appendingPathComponent("manifest.json", isDirectory: false)
        guard fm.fileExists(atPath: manifestURL.path) else {
            throw OpenWindowError.runtimeInvalid(
                path: standardizedRoot.path,
                reason: "Missing manifest.json."
            )
        }

        let manifestData: Data
        do {
            manifestData = try Data(contentsOf: manifestURL)
        } catch {
            throw OpenWindowError.runtimeInvalid(
                path: manifestURL.path,
                reason: "Unable to read manifest.json: \(error.localizedDescription)"
            )
        }

        let manifest: RuntimeManifest
        do {
            manifest = try JSONDecoder().decode(RuntimeManifest.self, from: manifestData)
        } catch {
            throw OpenWindowError.runtimeInvalid(
                path: manifestURL.path,
                reason: "Invalid manifest.json: \(error.localizedDescription)"
            )
        }

        let runtime = WineRuntime(rootURL: standardizedRoot, source: source, manifest: manifest)

        var isWineDir: ObjCBool = false
        guard fm.fileExists(atPath: runtime.wineBinaryURL.path, isDirectory: &isWineDir), !isWineDir.boolValue else {
            throw OpenWindowError.runtimeInvalid(
                path: runtime.wineBinaryURL.path,
                reason: "Missing bin/wine binary."
            )
        }

        var isServerDir: ObjCBool = false
        guard fm.fileExists(atPath: runtime.wineserverBinaryURL.path, isDirectory: &isServerDir), !isServerDir.boolValue else {
            throw OpenWindowError.runtimeInvalid(
                path: runtime.wineserverBinaryURL.path,
                reason: "Missing bin/wineserver binary."
            )
        }

        if verifyArchitecture {
            try MachOInspector.verifyX86_64MachO(at: runtime.wineBinaryURL)
            try MachOInspector.verifyX86_64MachO(at: runtime.wineserverBinaryURL)
        }

        return runtime
    }

    /// Lists concrete graphics backends available in this runtime (plus optional D3DMetal), in preference order.
    public func availableGraphicsBackends(d3dmetal: D3DMetalComponent?) -> [GraphicsBackend] {
        let fm = FileManager.default
        var backends: [GraphicsBackend] = []

        var dxmtIsDir: ObjCBool = false
        let dxmtURL = graphicsRootURL.appendingPathComponent("dxmt", isDirectory: true)
        if fm.fileExists(atPath: dxmtURL.path, isDirectory: &dxmtIsDir), dxmtIsDir.boolValue {
            backends.append(.dxmt)
        }

        if d3dmetal != nil {
            backends.append(.d3dmetal)
        }

        var dxvkIsDir: ObjCBool = false
        let dxvkURL = graphicsRootURL.appendingPathComponent("dxvk", isDirectory: true)
        if fm.fileExists(atPath: dxvkURL.path, isDirectory: &dxvkIsDir), dxvkIsDir.boolValue {
            backends.append(.dxvk)
        }

        backends.append(.wined3d)
        return backends
    }
}

/// Discovers and imports user-supplied Apple D3DMetal packages into `Components/d3dmetal/`.
public struct D3DMetalManager: Sendable {
    public let paths: OpenWindowPaths

    public init(paths: OpenWindowPaths = .live) {
        self.paths = paths
    }

    /// Discovers all valid imported D3DMetal versions, sorted newest first.
    public func discoverAll() throws -> [D3DMetalComponent] {
        let fm = FileManager.default
        let baseDir = paths.d3dmetalDirectory
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: baseDir.path, isDirectory: &isDir), isDir.boolValue else {
            return []
        }

        let entries: [URL]
        do {
            entries = try fm.contentsOfDirectory(
                at: baseDir,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )
        } catch {
            throw OpenWindowError.ioError(
                operation: "contentsOfDirectory",
                path: baseDir.path,
                underlying: error.localizedDescription
            )
        }

        var components: [D3DMetalComponent] = []
        for entry in entries {
            let values = try? entry.resourceValues(forKeys: [.isDirectoryKey])
            guard values?.isDirectory == true else { continue }
            let externalURL = entry.appendingPathComponent("external", isDirectory: true)
            let wineURL = entry.appendingPathComponent("wine", isDirectory: true)
            var extIsDir: ObjCBool = false
            var wineIsDir: ObjCBool = false
            guard fm.fileExists(atPath: externalURL.path, isDirectory: &extIsDir), extIsDir.boolValue,
                  fm.fileExists(atPath: wineURL.path, isDirectory: &wineIsDir), wineIsDir.boolValue
            else {
                continue
            }
            let sharedLib = Self.locateSharedLibrary(in: externalURL)
            components.append(
                D3DMetalComponent(
                    version: entry.lastPathComponent,
                    rootURL: entry,
                    externalURL: externalURL,
                    wineURL: wineURL,
                    d3dSharedLibraryURL: sharedLib
                )
            )
        }

        return components.sorted {
            $0.version.compare($1.version, options: .numeric) == .orderedDescending
        }
    }

    public func latest() throws -> D3DMetalComponent? {
        try discoverAll().first
    }

    /// Validates and imports D3DMetal from `{external,wine}`, `lib/{external,wine}`, or `redist/lib/{external,wine}`.
    public func importComponent(from sourceURL: URL, version: String? = nil) throws -> D3DMetalComponent {
        let fm = FileManager.default
        let standardizedSource = sourceURL.standardizedFileURL
        var srcIsDir: ObjCBool = false
        guard fm.fileExists(atPath: standardizedSource.path, isDirectory: &srcIsDir), srcIsDir.boolValue else {
            throw OpenWindowError.d3dmetalInvalid(
                path: standardizedSource.path,
                reason: "Source directory does not exist."
            )
        }

        let candidateParents = [
            standardizedSource,
            standardizedSource.appendingPathComponent("lib", isDirectory: true),
            standardizedSource.appendingPathComponent("redist/lib", isDirectory: true)
        ]

        var matchedPair: (external: URL, wine: URL)?
        for parent in candidateParents {
            let ext = parent.appendingPathComponent("external", isDirectory: true)
            let wine = parent.appendingPathComponent("wine", isDirectory: true)
            var extDir: ObjCBool = false
            var wineDir: ObjCBool = false
            if fm.fileExists(atPath: ext.path, isDirectory: &extDir), extDir.boolValue,
               fm.fileExists(atPath: wine.path, isDirectory: &wineDir), wineDir.boolValue {
                matchedPair = (ext, wine)
                break
            }
        }

        guard let pair = matchedPair else {
            throw OpenWindowError.d3dmetalInvalid(
                path: standardizedSource.path,
                reason: "Could not find 'external' and 'wine' directories (checked root, lib/, and redist/lib/)."
            )
        }

        try Self.validateD3DMetalPayload(externalURL: pair.external, wineURL: pair.wine, sourcePath: standardizedSource.path)

        let rawVersion: String
        if let version, !version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            rawVersion = version.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let plistVersion = Self.readFrameworkVersion(in: pair.external) {
            rawVersion = plistVersion
        } else {
            rawVersion = "imported"
        }

        let validVersion: String
        do {
            validVersion = try OpenWindowPaths.validateComponentName(rawVersion)
        } catch {
            throw OpenWindowError.d3dmetalInvalid(
                path: standardizedSource.path,
                reason: "Invalid D3DMetal version string '\(rawVersion)'."
            )
        }

        let destRoot = try paths.d3dmetalVersionDirectory(version: validVersion)
        try paths.assertContained(destRoot, within: paths.d3dmetalDirectory)
        try paths.assertContainedInFootprint(destRoot)
        try paths.ensureDirectoryExists(paths.d3dmetalDirectory)

        let stagingName = ".staging-\(UUID().uuidString)"
        let stagingDir = paths.d3dmetalDirectory.appendingPathComponent(stagingName, isDirectory: true)
        try paths.assertContained(stagingDir, within: paths.d3dmetalDirectory)

        defer {
            try? fm.removeItem(at: stagingDir)
        }

        do {
            try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            try fm.copyItem(at: pair.external, to: stagingDir.appendingPathComponent("external", isDirectory: true))
            try fm.copyItem(at: pair.wine, to: stagingDir.appendingPathComponent("wine", isDirectory: true))

            if fm.fileExists(atPath: destRoot.path) {
                try fm.removeItem(at: destRoot)
            }
            try fm.moveItem(at: stagingDir, to: destRoot)
        } catch let error as OpenWindowError {
            throw error
        } catch {
            throw OpenWindowError.ioError(
                operation: "importD3DMetal",
                path: destRoot.path,
                underlying: error.localizedDescription
            )
        }

        let destExternal = destRoot.appendingPathComponent("external", isDirectory: true)
        let destWine = destRoot.appendingPathComponent("wine", isDirectory: true)
        let sharedLib = Self.locateSharedLibrary(in: destExternal)

        return D3DMetalComponent(
            version: validVersion,
            rootURL: destRoot,
            externalURL: destExternal,
            wineURL: destWine,
            d3dSharedLibraryURL: sharedLib
        )
    }

    private static func validateD3DMetalPayload(externalURL: URL, wineURL: URL, sourcePath: String) throws {
        let fm = FileManager.default
        let hasExternalLib = locateSharedLibrary(in: externalURL) != nil
            || fm.fileExists(atPath: externalURL.appendingPathComponent("D3DMetal.framework").path)
            || directoryContainsFile(in: externalURL, extensions: ["dylib", "framework"])

        guard hasExternalLib else {
            throw OpenWindowError.d3dmetalInvalid(
                path: sourcePath,
                reason: "Missing D3DMetal libraries (libd3dshared.dylib / D3DMetal.framework) in external/."
            )
        }

        let hasWineLibs = directoryContainsFile(in: wineURL, extensions: ["dll", "so"])
        guard hasWineLibs else {
            throw OpenWindowError.d3dmetalInvalid(
                path: sourcePath,
                reason: "Missing D3DMetal Wine translation DLLs in wine/."
            )
        }
    }

    private static func locateSharedLibrary(in externalURL: URL) -> URL? {
        let fm = FileManager.default
        let direct = externalURL.appendingPathComponent("libd3dshared.dylib", isDirectory: false)
        if fm.fileExists(atPath: direct.path) {
            return direct
        }
        guard let enumerator = fm.enumerator(
            at: externalURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        for case let fileURL as URL in enumerator where fileURL.lastPathComponent == "libd3dshared.dylib" {
            return fileURL
        }
        return nil
    }

    private static func directoryContainsFile(in directory: URL, extensions: Set<String>) -> Bool {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return false
        }
        for case let fileURL as URL in enumerator {
            if extensions.contains(fileURL.pathExtension.lowercased()) {
                return true
            }
        }
        return false
    }

    private static func readFrameworkVersion(in externalURL: URL) -> String? {
        let plistURL = externalURL.appendingPathComponent("D3DMetal.framework/Resources/Info.plist", isDirectory: false)
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else {
            return nil
        }
        if let short = plist["CFBundleShortVersionString"] as? String, !short.isEmpty {
            return short
        }
        if let build = plist["CFBundleVersion"] as? String, !build.isEmpty {
            return build
        }
        return nil
    }
}
