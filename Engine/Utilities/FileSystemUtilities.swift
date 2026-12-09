import Foundation
import Darwin

public struct CapturedFileIdentity: Equatable, Sendable {
    public var inode: Int64
    public var volumeUUID: String
    public var volumeLabel: String?
    public var path: String
    public var fileName: String
    public var fileExtension: String?
    public var byteSize: Int64
    public var createdAt: Date
    public var modifiedAt: Date

    public init(
        inode: Int64,
        volumeUUID: String,
        volumeLabel: String?,
        path: String,
        fileName: String,
        fileExtension: String?,
        byteSize: Int64,
        createdAt: Date,
        modifiedAt: Date
    ) {
        self.inode = inode
        self.volumeUUID = volumeUUID
        self.volumeLabel = volumeLabel
        self.path = path
        self.fileName = fileName
        self.fileExtension = fileExtension
        self.byteSize = byteSize
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
    }
}

public enum FileSystemIdentityError: Error, Equatable, Sendable {
    case missingFile(String)
    case missingVolumeUUID(String)
    case statFailed(String, Int32)
}

public enum FileSystemUtilities {
    public static func standardizedPath(for url: URL) -> String {
        url.standardizedFileURL.path
    }

    public static func captureFileIdentity(at url: URL) throws -> CapturedFileIdentity {
        let fileURL = url.standardizedFileURL
        let path = fileURL.path
        var status = stat()
        guard stat(path, &status) == 0 else {
            let code = errno
            if code == ENOENT {
                throw FileSystemIdentityError.missingFile(path)
            }
            throw FileSystemIdentityError.statFailed(path, code)
        }

        let values = try fileURL.resourceValues(forKeys: [
            .volumeUUIDStringKey,
            .volumeNameKey,
            .fileSizeKey,
            .creationDateKey,
            .contentModificationDateKey
        ])

        guard let volumeUUID = values.volumeUUIDString else {
            throw FileSystemIdentityError.missingVolumeUUID(path)
        }

        return CapturedFileIdentity(
            inode: Int64(status.st_ino),
            volumeUUID: volumeUUID,
            volumeLabel: values.volumeName,
            path: standardizedPath(for: fileURL),
            fileName: fileURL.lastPathComponent,
            fileExtension: fileURL.pathExtension.isEmpty ? nil : fileURL.pathExtension,
            byteSize: Int64(values.fileSize ?? Int(status.st_size)),
            createdAt: values.creationDate ?? Date(),
            modifiedAt: values.contentModificationDate ?? Date()
        )
    }

    public static func volumeUUID(for url: URL) -> String? {
        try? url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
    }

    public static func volumeFileSystemType(for url: URL) -> String? {
        var info = statfs()
        guard statfs(url.path, &info) == 0 else {
            return nil
        }
        var bytes: [CChar] = []
        for child in Mirror(reflecting: info.f_fstypename).children {
            guard let value = child.value as? CChar, value != 0 else {
                continue
            }
            bytes.append(value)
        }
        return String(decoding: bytes.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    public static func inode(for url: URL) -> Int64? {
        var status = stat()
        guard stat(url.path, &status) == 0 else {
            return nil
        }
        return Int64(status.st_ino)
    }

    /// Mount point path of the volume containing the URL, from statfs (e.g. "/" or "/Volumes/Backup").
    public static func volumeMountPoint(for url: URL) -> String? {
        var info = statfs()
        guard statfs(url.path, &info) == 0 else {
            return nil
        }
        var bytes: [CChar] = []
        for child in Mirror(reflecting: info.f_mntonname).children {
            guard let value = child.value as? CChar, value != 0 else {
                continue
            }
            bytes.append(value)
        }
        let result = String(decoding: bytes.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return result.isEmpty ? nil : result
    }

    public static func availableCapacity(for url: URL) -> Int64? {
        guard let value = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]) else {
            return nil
        }
        return value.volumeAvailableCapacityForImportantUsage
    }
}
