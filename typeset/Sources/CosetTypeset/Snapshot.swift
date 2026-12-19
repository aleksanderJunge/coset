import CryptoKit
import Foundation

/// A snapshot is complete. Paths are relative to the project root. Only the
/// opaque assets are read from disk, with their contents checked on first use.
public struct BuildInput: Sendable {
    public let root: URL
    public let master: String
    public let source: [String: Data]
    public let assets: [String: String]
    public let full: Bool

    public init(
        root: URL, master: String, source: [String: Data], assets: [String: String] = [:], full: Bool = false
    ) {
        self.root = root
        self.master = master
        self.source = source
        self.assets = assets
        self.full = full
    }

    /// The standalone library defaults to SHA-256. A host with an existing
    /// content-addressed asset store can supply its own digest to Typesetter.
    public static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    var job: String { ((master as NSString).lastPathComponent as NSString).deletingPathExtension }

    static func validPath(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix("/") && !name.contains("\0")
            && name.split(separator: "/", omittingEmptySubsequences: false)
                .allSatisfy { !$0.isEmpty && !$0.hasPrefix(".") }
    }
}

/// A hint about the next likely edit. A wrong or stale hint cannot authorize
/// reusing any bytes of an input.
public struct TypesetFocus: Sendable, Equatable {
    public let path: String
    public let line: Int

    public init(path: String, line: Int) {
        self.path = path
        self.line = line
    }
}

public struct Diagnostic: Identifiable, Sendable {
    public let id = UUID()
    public let path: String
    public let line: Int
    public let message: String
}

public struct TypesetResult: Sendable {
    public internal(set) var pdf: Data?
    public internal(set) var log: String
    public internal(set) var problems: [Diagnostic] = []
    public internal(set) var duration: Int
    public internal(set) var passes: Int
    public internal(set) var bibliography: Bool
    /// A temporary location for SyncTeX. Use pdf for the stable byte snapshot.
    public internal(set) var pdfFile: URL?
    /// Stable source mapping for this PDF, independent of subsequent builds.
    public internal(set) var navigation: SyncTeXIndex?
    /// Basenames reported by a successful normal pass. No project paths
    /// or speculative preview inputs are used to refine editor completions.
    public internal(set) var installedPackages: Set<String>?
    public internal(set) var waitingForAsset = false
    public internal(set) var accelerated = false
    public internal(set) var resumed = false
    public internal(set) var fromCheckpoint = false
    public internal(set) var previewDuration: Int?
    public var elapsed: Int { previewDuration ?? duration }
}

struct TypesetError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct Stopwatch {
    private let start = DispatchTime.now().uptimeNanoseconds
    var milliseconds: Int { Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000) }
}

/// Session-local, copy-on-write copies on APFS. No shared writable cache or
/// project checkout is ever used as a compiler working directory.
final class Scratch {
    let url: URL
    /// A resumed pdfTeX process may have opened inputs before its completed
    /// scratch directory moved. Only these worker-owned roots are aliases.
    private(set) var navigationRoots = [URL]()

    static func location(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("Coset-\(name)-\(UUID().uuidString)", isDirectory: true)
    }

    init(copying original: URL, as name: String) throws {
        url = Self.location(name)
        if clonefile(original.path, url.path, UInt32(CLONE_NOFOLLOW)) != 0 {
            try FileManager.default.copyItem(at: original, to: url)
        }
    }

    init(empty name: String) throws {
        url = Self.location(name)
        try FileManager.default.createDirectory(
            at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }

    init(taking original: URL, as name: String, navigationRoots: [URL] = []) throws {
        url = Self.location(name)
        self.navigationRoots = navigationRoots + [original]
        try FileManager.default.moveItem(at: original, to: url)
    }

    deinit { try? FileManager.default.removeItem(at: url) }
}
