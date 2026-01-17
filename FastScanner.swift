import Darwin

/// A high-performance directory scanner using pure Darwin calls (`opendir`, `readdir`, `lstat`).
/// Eliminates `Foundation` overhead.
struct FastScanner {

    struct Candidate: Sendable {
        let name: String
        let relativePath: String
        let size: Int64
        let mtime: Int64
        let isDir: Bool
    }

    /// Recursively scan the directory at `rootPath`.
    /// - Parameter rootPath: The absolute path string.
    /// - Returns: An AsyncStream yielding candidates found in the subtree.
    static func scan(rootPath: String) -> AsyncStream<Candidate> {
        AsyncStream { continuation in
            let scanner = RecursiveScanner(rootPath: rootPath) { cand in
                continuation.yield(cand)
            }
            scanner.start()
            continuation.finish()
        }
    }
}

// MARK: - Internal Implementation

private final class RecursiveScanner {
    private let rootPath: String
    private let callback: (FastScanner.Candidate) -> Void

    init(rootPath: String, callback: @escaping (FastScanner.Candidate) -> Void) {
        // Ensure strictly no trailing slash unless root is "/"
        if rootPath.count > 1 && rootPath.hasSuffix("/") {
            self.rootPath = String(rootPath.dropLast())
        } else {
            self.rootPath = rootPath
        }
        self.callback = callback
    }

    func start() {
        scanDirectory(fullPath: rootPath, relativePath: "")
    }

    private func scanDirectory(fullPath: String, relativePath: String) {
        guard let dir = opendir(fullPath) else { return }
        defer { closedir(dir) }

        while let entry = readdir(dir) {
            // entry is UnsafeMutablePointer<dirent>
            // d_name is a tuple (Int8, Int8, ... 1024).

            var dName = entry.pointee.d_name
            let nameStr = withUnsafePointer(to: &dName) { ptr in
                return String(cString: ptr.withMemoryRebound(to: CChar.self, capacity: 1024) { $0 })
            }

            if nameStr == "." || nameStr == ".." { continue }
            if nameStr.isEmpty { continue }

            // Construct paths
            let childFullPath = fullPath + "/" + nameStr
            let childRelPath = relativePath.isEmpty ? nameStr : relativePath + "/" + nameStr

            // lstat to get info
            var st = stat()
            if lstat(childFullPath, &st) == 0 {
                let mode = st.st_mode
                let isDir = (mode & S_IFMT) == S_IFDIR
                let isReg = (mode & S_IFMT) == S_IFREG

                if isReg {
                    callback(
                        .init(
                            name: nameStr,
                            relativePath: childRelPath,
                            size: Int64(st.st_size),
                            mtime: Int64(st.st_mtimespec.tv_sec),
                            isDir: false
                        ))
                } else if isDir {
                    scanDirectory(fullPath: childFullPath, relativePath: childRelPath)
                }
            }
        }
    }
}
