import Darwin
import Foundation

/// User-selected files only. Reject special files before reading, cap
/// reads even if the file grows, and never truncate an existing path.
enum RecoveryFile {
    struct DirectoryID: Hashable {
        let volume: UInt64
        let inode: UInt64

        init(volume: UInt64, inode: UInt64) {
            self.volume = volume
            self.inode = inode
        }
        init?(_ url: URL) {
            guard url.isFileURL,
                let attrs = try? FileManager.default.attributesOfItem(
                    atPath: url.resolvingSymlinksInPath().standardizedFileURL.path),
                attrs[.type] as? FileAttributeType == .typeDirectory,
                let volume = attrs[.systemNumber] as? NSNumber, let inode = attrs[.systemFileNumber] as? NSNumber
            else { return nil }
            self.init(volume: volume.uint64Value, inode: inode.uint64Value)
        }
        fileprivate init(descriptor: Int32) throws {
            var status = stat()
            guard fstat(descriptor, &status) == 0, (status.st_mode & S_IFMT) == S_IFDIR else {
                throw RecoveryFile.cannotWrite
            }
            self.init(volume: UInt64(UInt32(bitPattern: status.st_dev)), inode: status.st_ino)
        }
    }

    private static let cannotWrite = CosetError("Can’t save the recovery file here. Choose another folder.")
    private static let cannotRead = CosetError("Can’t read that file. Choose the recovery file saved by Coset.")
    private static let directoryFlags = O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW

    /// Walk from the actual open directory rather than comparing path
    /// strings. Case aliases and symbolic links must not bypass the check.
    private static func check(_ folder: Int32, excluding projects: Set<DirectoryID>) throws {
        var current = fcntl(folder, F_DUPFD_CLOEXEC, 0)
        guard current >= 0 else { throw cannotWrite }
        defer { close(current) }
        var id = try DirectoryID(descriptor: current)
        for _ in 0..<512 {
            guard !projects.contains(id) else {
                throw CosetError("Save the recovery file outside your Coset project folders.")
            }
            let parent = openat(current, "..", directoryFlags)
            guard parent >= 0 else { throw cannotWrite }
            close(current)
            current = parent
            let parentID = try DirectoryID(descriptor: parent)
            if parentID == id { return }
            id = parentID
        }
        throw cannotWrite
    }

    private static let exists = CosetError("A file with that name already exists. Choose a new name.")
    private static func withDestination<T>(
        _ url: URL, excluding projects: Set<DirectoryID>,
        _ body: (Int32, String) throws -> T
    ) throws -> T {
        let filename = url.lastPathComponent
        guard url.isFileURL, !url.hasDirectoryPath, !url.path.utf8.contains(0), !filename.contains("/"),
            url.pathExtension.lowercased() == AccountRecovery.fileExtension
        else { throw CosetError("Save the file with the .\(AccountRecovery.fileExtension) extension.") }
        let directory = url.deletingLastPathComponent().resolvingSymlinksInPath()
        let folder = Darwin.open(directory.path, directoryFlags)
        guard folder >= 0 else { throw cannotWrite }
        defer { close(folder) }
        try check(folder, excluding: projects)
        return try body(folder, filename)
    }

    /// Reject occupied names in the save panel too. The writer still
    /// opens exclusively because this result can become stale at any time.
    static func validateDestination(_ url: URL, excluding projects: Set<DirectoryID>) throws {
        try withDestination(url, excluding: projects) { folder, name in
            var status = stat()
            guard fstatat(folder, name, &status, AT_SYMLINK_NOFOLLOW) != 0 else { throw exists }
            guard errno == ENOENT else { throw cannotWrite }
        }
    }

    static func write(_ data: Data, to url: URL, excluding projects: Set<DirectoryID>) throws {
        try AccountRecovery.validate(data)
        let descriptor = try withDestination(url, excluding: projects) { folder, name in
            let opened = openat(folder, name, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard opened >= 0 else {
                if errno == EEXIST { throw exists }
                throw cannotWrite
            }
            return opened
        }
        defer { close(descriptor) }
        do {
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.seek(toOffset: 0)
            guard try handle.read(upToCount: AccountRecovery.size + 1) == data else { throw cannotWrite }
        } catch { throw cannotWrite }
    }

    static func read(_ url: URL) throws -> Data {
        guard url.isFileURL, !url.hasDirectoryPath, !url.path.utf8.contains(0) else { throw cannotRead }
        let descriptor = Darwin.open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else { throw cannotRead }
        defer { close(descriptor) }
        var status = stat()
        guard fstat(descriptor, &status) == 0, status.st_mode & S_IFMT == S_IFREG,
            status.st_size == AccountRecovery.size
        else { throw AccountRecovery.invalid }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        guard let data = try? handle.read(upToCount: AccountRecovery.size + 1) else { throw cannotRead }
        try AccountRecovery.validate(data)
        return data
    }
}
