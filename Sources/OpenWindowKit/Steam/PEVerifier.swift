import CryptoKit
import Foundation
import Security

/// Result of inspecting a Windows PE executable and any embedded Authenticode signature.
public struct PEVerificationResult: Codable, Sendable, Equatable {
    public let fileSizeBytes: UInt64
    public let sha256: String
    public let isPE32Plus: Bool
    public let hasAuthenticodeTable: Bool
    public let signerSubjects: [String]
    public let isValveSigned: Bool

    public init(
        fileSizeBytes: UInt64,
        sha256: String,
        isPE32Plus: Bool,
        hasAuthenticodeTable: Bool,
        signerSubjects: [String],
        isValveSigned: Bool
    ) {
        self.fileSizeBytes = fileSizeBytes
        self.sha256 = sha256
        self.isPE32Plus = isPE32Plus
        self.hasAuthenticodeTable = hasAuthenticodeTable
        self.signerSubjects = signerSubjects
        self.isValveSigned = isValveSigned
    }

    /// Returns `true` when any embedded Authenticode signer subject contains `"microsoft"` (case-insensitive).
    public var isMicrosoftSigned: Bool {
        isSigned(by: "microsoft")
    }

    /// Returns `true` when any embedded Authenticode signer subject contains `vendorSubstring` (case-insensitive).
    public func isSigned(by vendorSubstring: String) -> Bool {
        guard !vendorSubstring.isEmpty else { return false }
        return signerSubjects.contains {
            $0.localizedCaseInsensitiveContains(vendorSubstring)
        }
    }
}

/// Verifies Windows PE headers, computes SHA-256 digests, and extracts Authenticode signer subjects.
public struct PEVerifier: Sendable {
    private static let dosHeaderMinimumSize = 64
    private static let coffHeaderSize = 20
    private static let pe32Magic: UInt16 = 0x010B
    private static let pe32PlusMagic: UInt16 = 0x020B
    private static let securityDirectoryIndex = 4
    private static let maxCertificateTableBytes: UInt64 = 32 * 1024 * 1024

    // OID 1.2.840.113549.1.7.2 (pkcs7-signedData)
    private static let pkcs7SignedDataOID: [UInt8] = [
        0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x02,
    ]

    /// Verifies the PE file at `url` meets `minimumSizeBytes`, has valid DOS/PE/Optional headers,
    /// and inspects any Authenticode certificate table without calling deprecated Security APIs.
    public static func verify(
        fileAt url: URL,
        minimumSizeBytes: UInt64 = 512 * 1024
    ) throws -> PEVerificationResult {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            throw OpenWindowError.ioError(
                operation: "stat",
                path: url.path,
                underlying: "File does not exist"
            )
        }
        guard !isDirectory.boolValue else {
            throw OpenWindowError.installerVerificationFailed(
                reason: "Installer path is a directory: \(url.lastPathComponent)"
            )
        }

        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw OpenWindowError.ioError(
                operation: "open",
                path: url.path,
                underlying: error.localizedDescription
            )
        }
        defer { try? handle.close() }

        let (fileSizeBytes, sha256) = try hashFile(handle: handle, path: url.path)

        guard fileSizeBytes >= minimumSizeBytes else {
            throw OpenWindowError.installerVerificationFailed(
                reason: "Installer size (\(fileSizeBytes) bytes) is smaller than required minimum (\(minimumSizeBytes) bytes)"
            )
        }

        guard fileSizeBytes >= UInt64(dosHeaderMinimumSize) else {
            throw OpenWindowError.installerVerificationFailed(
                reason: "File is too small to contain a valid DOS header"
            )
        }

        let dosHeader = try readBytes(handle: handle, offset: 0, count: dosHeaderMinimumSize, path: url.path)
        guard dosHeader[dosHeader.startIndex] == 0x4D, dosHeader[dosHeader.startIndex + 1] == 0x5A else {
            throw OpenWindowError.installerVerificationFailed(
                reason: "Missing MZ DOS header signature"
            )
        }

        guard let eLfanew = readUInt32LE(dosHeader, at: 0x3C) else {
            throw OpenWindowError.installerVerificationFailed(
                reason: "Unable to read e_lfanew offset from DOS header"
            )
        }

        let peOffset = UInt64(eLfanew)
        let peHeaderPrefixSize = 4 + coffHeaderSize
        guard peOffset <= fileSizeBytes, fileSizeBytes - peOffset >= UInt64(peHeaderPrefixSize) else {
            throw OpenWindowError.installerVerificationFailed(
                reason: "PE header offset (0x\(String(peOffset, radix: 16))) is out of bounds"
            )
        }

        let pePrefix = try readBytes(handle: handle, offset: peOffset, count: peHeaderPrefixSize, path: url.path)
        let peSigBase = pePrefix.startIndex
        guard pePrefix[peSigBase] == 0x50,
              pePrefix[peSigBase + 1] == 0x45,
              pePrefix[peSigBase + 2] == 0x00,
              pePrefix[peSigBase + 3] == 0x00
        else {
            throw OpenWindowError.installerVerificationFailed(
                reason: "Missing PE\\0\\0 signature"
            )
        }

        // SizeOfOptionalHeader sits at byte 16 of the 20-byte COFF header (offset 4 + 16 = 20).
        guard let sizeOfOptionalHeader = readUInt16LE(pePrefix, at: 20) else {
            throw OpenWindowError.installerVerificationFailed(
                reason: "Unable to read SizeOfOptionalHeader"
            )
        }
        guard sizeOfOptionalHeader >= 2 else {
            throw OpenWindowError.installerVerificationFailed(
                reason: "Missing PE optional header"
            )
        }

        let optionalHeaderOffset = peOffset + UInt64(peHeaderPrefixSize)
        guard optionalHeaderOffset <= fileSizeBytes,
              fileSizeBytes - optionalHeaderOffset >= UInt64(sizeOfOptionalHeader)
        else {
            throw OpenWindowError.installerVerificationFailed(
                reason: "PE optional header extends past end of file"
            )
        }

        let optionalHeader = try readBytes(
            handle: handle,
            offset: optionalHeaderOffset,
            count: Int(sizeOfOptionalHeader),
            path: url.path
        )

        guard let magic = readUInt16LE(optionalHeader, at: 0) else {
            throw OpenWindowError.installerVerificationFailed(
                reason: "Unable to read PE optional header magic"
            )
        }

        let isPE32Plus: Bool
        let numberOfRvaAndSizesOffset: Int
        let dataDirectoryOffset: Int
        switch magic {
        case pe32Magic:
            isPE32Plus = false
            numberOfRvaAndSizesOffset = 92
            dataDirectoryOffset = 96
        case pe32PlusMagic:
            isPE32Plus = true
            numberOfRvaAndSizesOffset = 108
            dataDirectoryOffset = 112
        default:
            throw OpenWindowError.installerVerificationFailed(
                reason: "Unsupported PE optional header magic: 0x\(String(magic, radix: 16))"
            )
        }

        let securityDirOffset = dataDirectoryOffset + (securityDirectoryIndex * 8)
        let requiredOptSizeForSecurity = securityDirOffset + 8

        var hasAuthenticodeTable = false
        var signerSubjects: [String] = []

        if Int(sizeOfOptionalHeader) >= requiredOptSizeForSecurity,
           let numberOfRvaAndSizes = readUInt32LE(optionalHeader, at: numberOfRvaAndSizesOffset),
           numberOfRvaAndSizes > UInt32(securityDirectoryIndex)
        {
            guard let certFileOffset = readUInt32LE(optionalHeader, at: securityDirOffset),
                  let certTableSize = readUInt32LE(optionalHeader, at: securityDirOffset + 4)
            else {
                throw OpenWindowError.installerVerificationFailed(
                    reason: "Unable to read Security DataDirectory entry"
                )
            }

            if certFileOffset != 0 || certTableSize != 0 {
                guard certFileOffset != 0, certTableSize >= 8 else {
                    throw OpenWindowError.installerVerificationFailed(
                        reason: "Malformed PE Security DataDirectory entry (offset: \(certFileOffset), size: \(certTableSize))"
                    )
                }

                let tableOffset64 = UInt64(certFileOffset)
                let tableSize64 = UInt64(certTableSize)
                guard tableSize64 <= maxCertificateTableBytes else {
                    throw OpenWindowError.installerVerificationFailed(
                        reason: "Authenticode certificate table exceeds maximum supported size (\(tableSize64) bytes)"
                    )
                }
                guard tableOffset64 <= fileSizeBytes,
                      fileSizeBytes - tableOffset64 >= tableSize64
                else {
                    throw OpenWindowError.installerVerificationFailed(
                        reason: "Authenticode certificate table extends past end of file"
                    )
                }

                hasAuthenticodeTable = true
                let certTableData = try readBytes(
                    handle: handle,
                    offset: tableOffset64,
                    count: Int(certTableSize),
                    path: url.path
                )
                signerSubjects = try parseWinCertificateTable(certTableData)
            }
        }

        let isValveSigned = signerSubjects.contains {
            $0.localizedCaseInsensitiveContains("valve")
        }

        return PEVerificationResult(
            fileSizeBytes: fileSizeBytes,
            sha256: sha256,
            isPE32Plus: isPE32Plus,
            hasAuthenticodeTable: hasAuthenticodeTable,
            signerSubjects: signerSubjects,
            isValveSigned: isValveSigned
        )
    }

    // MARK: - Streaming SHA-256 & Safe File Reads

    private static func hashFile(handle: FileHandle, path: String) throws -> (UInt64, String) {
        do {
            try handle.seek(toOffset: 0)
            var hasher = SHA256()
            var totalBytes: UInt64 = 0
            while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty {
                hasher.update(data: chunk)
                totalBytes += UInt64(chunk.count)
            }
            let digest = hasher.finalize()
            let hex = digest.map { String(format: "%02x", $0) }.joined()
            return (totalBytes, hex)
        } catch {
            throw OpenWindowError.ioError(
                operation: "read",
                path: path,
                underlying: error.localizedDescription
            )
        }
    }

    private static func readBytes(
        handle: FileHandle,
        offset: UInt64,
        count: Int,
        path: String
    ) throws -> Data {
        do {
            try handle.seek(toOffset: offset)
            guard let data = try handle.read(upToCount: count), data.count == count else {
                throw OpenWindowError.installerVerificationFailed(
                    reason: "Unexpected EOF while reading \(count) bytes at offset 0x\(String(offset, radix: 16))"
                )
            }
            return data
        } catch let error as OpenWindowError {
            throw error
        } catch {
            throw OpenWindowError.ioError(
                operation: "read",
                path: path,
                underlying: error.localizedDescription
            )
        }
    }

    private static func readUInt16LE(_ data: Data, at offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= data.count else { return nil }
        let base = data.startIndex + offset
        return UInt16(data[base]) | (UInt16(data[base + 1]) << 8)
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        let base = data.startIndex + offset
        let b0 = UInt32(data[base])
        let b1 = UInt32(data[base + 1]) << 8
        let b2 = UInt32(data[base + 2]) << 16
        let b3 = UInt32(data[base + 3]) << 24
        return b0 | b1 | b2 | b3
    }

    // MARK: - WIN_CERTIFICATE Parsing

    private static func parseWinCertificateTable(_ data: Data) throws -> [String] {
        var subjects: [String] = []
        var seenSubjects = Set<String>()
        var cursor = 0

        while cursor + 8 <= data.count {
            guard let dwLength = readUInt32LE(data, at: cursor),
                  let wRevision = readUInt16LE(data, at: cursor + 4),
                  let wCertificateType = readUInt16LE(data, at: cursor + 6)
            else {
                throw OpenWindowError.installerVerificationFailed(
                    reason: "Truncated WIN_CERTIFICATE header"
                )
            }

            guard dwLength >= 8 else {
                throw OpenWindowError.installerVerificationFailed(
                    reason: "Invalid WIN_CERTIFICATE length (\(dwLength))"
                )
            }

            let entryEnd = UInt64(cursor) + UInt64(dwLength)
            guard entryEnd <= UInt64(data.count) else {
                throw OpenWindowError.installerVerificationFailed(
                    reason: "WIN_CERTIFICATE entry extends past certificate table"
                )
            }

            guard wRevision == 0x0200 || wRevision == 0x0100 else {
                throw OpenWindowError.installerVerificationFailed(
                    reason: "Unsupported WIN_CERTIFICATE revision 0x\(String(wRevision, radix: 16))"
                )
            }

            let certStart = data.startIndex + cursor + 8
            let certEnd = data.startIndex + Int(entryEnd)
            let payload = data.subdata(in: certStart..<certEnd)

            let extractedCerts: [Data]
            switch wCertificateType {
            case 0x0002: // WIN_CERT_TYPE_PKCS_SIGNED_DATA
                extractedCerts = try extractX509CertificatesFromPKCS7(payload)
            case 0x0001: // WIN_CERT_TYPE_X509
                extractedCerts = [payload]
            default:
                extractedCerts = []
            }

            for certData in extractedCerts {
                guard let cert = SecCertificateCreateWithData(nil, certData as CFData) else {
                    throw OpenWindowError.installerVerificationFailed(
                        reason: "Embedded X.509 certificate in Authenticode signature is invalid"
                    )
                }
                if let summary = SecCertificateCopySubjectSummary(cert) as String?,
                   !summary.isEmpty,
                   seenSubjects.insert(summary).inserted
                {
                    subjects.append(summary)
                }
            }

            let alignedLength = (UInt64(dwLength) + 7) & ~UInt64(7)
            let nextCursor = UInt64(cursor) + alignedLength
            guard nextCursor <= UInt64(Int.max) else { break }
            cursor = Int(nextCursor)
        }

        return subjects
    }

    // MARK: - Pure-Swift ASN.1 DER/BER Scanner for PKCS#7 SignedData

    private struct ASN1Element {
        let tag: UInt8
        let totalRange: Range<Int>
        let contentRange: Range<Int>
    }

    private static func extractX509CertificatesFromPKCS7(_ data: Data) throws -> [Data] {
        guard !data.isEmpty else {
            throw OpenWindowError.installerVerificationFailed(
                reason: "Empty PKCS#7 SignedData payload"
            )
        }

        // ContentInfo ::= SEQUENCE { contentType OID, content [0] EXPLICIT SignedData }
        let contentInfo = try readASN1Element(in: data, at: 0, limit: data.count, depth: 0)
        guard contentInfo.tag == 0x30 else {
            throw OpenWindowError.installerVerificationFailed(
                reason: "Authenticode PKCS#7 ContentInfo is not an ASN.1 SEQUENCE"
            )
        }

        let contentInfoChildren = try readASN1Children(
            in: data,
            range: contentInfo.contentRange,
            depth: 1
        )
        guard contentInfoChildren.count >= 2 else {
            throw OpenWindowError.installerVerificationFailed(
                reason: "Malformed PKCS#7 ContentInfo structure"
            )
        }

        let oidElement = contentInfoChildren[0]
        guard oidElement.tag == 0x06 else {
            throw OpenWindowError.installerVerificationFailed(
                reason: "Expected OID in PKCS#7 ContentInfo"
            )
        }
        let oidStart = data.startIndex + oidElement.contentRange.lowerBound
        let oidEnd = data.startIndex + oidElement.contentRange.upperBound
        let oidBytes = Array(data[oidStart..<oidEnd])
        guard oidBytes == pkcs7SignedDataOID else {
            throw OpenWindowError.installerVerificationFailed(
                reason: "Authenticode PKCS#7 ContentInfo is not SignedData"
            )
        }

        let explicitContent = contentInfoChildren[1]
        guard explicitContent.tag == 0xA0 else {
            throw OpenWindowError.installerVerificationFailed(
                reason: "Expected [0] EXPLICIT SignedData content in PKCS#7 ContentInfo"
            )
        }

        let signedData = try readASN1Element(
            in: data,
            at: explicitContent.contentRange.lowerBound,
            limit: explicitContent.contentRange.upperBound,
            depth: 2
        )
        guard signedData.tag == 0x30 else {
            throw OpenWindowError.installerVerificationFailed(
                reason: "PKCS#7 SignedData is not an ASN.1 SEQUENCE"
            )
        }

        let signedDataChildren = try readASN1Children(
            in: data,
            range: signedData.contentRange,
            depth: 3
        )
        // SignedData has: version (INTEGER), digestAlgorithms (SET), contentInfo (SEQUENCE),
        // then optional [0] certificates, [1] crls, signerInfos (SET).
        guard signedDataChildren.count >= 3 else {
            throw OpenWindowError.installerVerificationFailed(
                reason: "Truncated PKCS#7 SignedData fields"
            )
        }

        var certificates: [Data] = []
        let base = data.startIndex

        for child in signedDataChildren.dropFirst(3) where child.tag == 0xA0 {
            let certElements = try readASN1Children(in: data, range: child.contentRange, depth: 4)
            for certElement in certElements where certElement.tag == 0x30 {
                let start = base + certElement.totalRange.lowerBound
                let end = base + certElement.totalRange.upperBound
                certificates.append(data.subdata(in: start..<end))
            }
        }

        return certificates
    }

    private static func readASN1Children(
        in data: Data,
        range: Range<Int>,
        depth: Int
    ) throws -> [ASN1Element] {
        var children: [ASN1Element] = []
        var cursor = range.lowerBound
        while cursor < range.upperBound {
            let element = try readASN1Element(
                in: data,
                at: cursor,
                limit: range.upperBound,
                depth: depth
            )
            children.append(element)
            cursor = element.totalRange.upperBound
        }
        return children
    }

    private static func readASN1Element(
        in data: Data,
        at offset: Int,
        limit: Int,
        depth: Int
    ) throws -> ASN1Element {
        guard depth <= 64 else {
            throw OpenWindowError.installerVerificationFailed(
                reason: "ASN.1 nesting depth exceeded maximum limit"
            )
        }
        guard offset >= 0, offset < limit, limit <= data.count else {
            throw OpenWindowError.installerVerificationFailed(
                reason: "Truncated ASN.1 element header"
            )
        }

        let base = data.startIndex
        let tag0 = data[base + offset]
        var cursor = offset + 1

        // Support multi-byte high-tag-number form safely.
        if (tag0 & 0x1F) == 0x1F {
            var tagBytes = 0
            while true {
                guard cursor < limit, tagBytes < 4 else {
                    throw OpenWindowError.installerVerificationFailed(
                        reason: "Invalid ASN.1 multi-byte tag"
                    )
                }
                let nextByte = data[base + cursor]
                cursor += 1
                tagBytes += 1
                if (nextByte & 0x80) == 0 {
                    break
                }
            }
        }

        guard cursor < limit else {
            throw OpenWindowError.installerVerificationFailed(
                reason: "Truncated ASN.1 length field"
            )
        }

        let lenByte = data[base + cursor]
        cursor += 1

        if lenByte < 0x80 {
            let length = Int(lenByte)
            guard length <= limit - cursor else {
                throw OpenWindowError.installerVerificationFailed(
                    reason: "ASN.1 element length exceeds container bounds"
                )
            }
            let contentEnd = cursor + length
            return ASN1Element(
                tag: tag0,
                totalRange: offset..<contentEnd,
                contentRange: cursor..<contentEnd
            )
        }

        if lenByte == 0x80 {
            // Indefinite BER length: allowed only on constructed tags.
            guard (tag0 & 0x20) != 0 else {
                throw OpenWindowError.installerVerificationFailed(
                    reason: "Indefinite BER length used on primitive ASN.1 tag"
                )
            }
            let contentStart = cursor
            var scan = contentStart
            while true {
                guard scan + 1 < limit else {
                    throw OpenWindowError.installerVerificationFailed(
                        reason: "Unterminated indefinite-length ASN.1 element"
                    )
                }
                if data[base + scan] == 0x00, data[base + scan + 1] == 0x00 {
                    return ASN1Element(
                        tag: tag0,
                        totalRange: offset..<(scan + 2),
                        contentRange: contentStart..<scan
                    )
                }
                let child = try readASN1Element(in: data, at: scan, limit: limit, depth: depth + 1)
                scan = child.totalRange.upperBound
            }
        }

        let numLengthBytes = Int(lenByte & 0x7F)
        guard numLengthBytes >= 1, numLengthBytes <= 4, numLengthBytes <= limit - cursor else {
            throw OpenWindowError.installerVerificationFailed(
                reason: "Unsupported or truncated ASN.1 long length encoding"
            )
        }

        var length: UInt64 = 0
        for _ in 0..<numLengthBytes {
            length = (length << 8) | UInt64(data[base + cursor])
            cursor += 1
        }

        guard length <= UInt64(limit - cursor) else {
            throw OpenWindowError.installerVerificationFailed(
                reason: "ASN.1 long element length exceeds container bounds"
            )
        }

        let contentEnd = cursor + Int(length)
        return ASN1Element(
            tag: tag0,
            totalRange: offset..<contentEnd,
            contentRange: cursor..<contentEnd
        )
    }
}
