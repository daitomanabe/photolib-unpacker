import Foundation
import ImageIO
import SwiftUI

@MainActor
class UnpackerEngine: ObservableObject {
    @Published var isRunning = false
    @Published var logs: [String] = []
    @Published var progressMessage: String = "Ready"

    private var task: Task<Void, Never>?
    private let extractor = ExifDateExtractor()
    private let fileManager = FileManager.default

    // MARK: - Logging
    private var logFileURL: URL?

    private func setupLogFile() {
        // User requested: One level up from .app (so, in the folder containing the app)
        let bundleURL = Bundle.main.bundleURL
        // .app bundle is a directory. deletingLastPathComponent gives the parent folder.
        logFileURL = bundleURL.deletingLastPathComponent().appendingPathComponent(
            "migration_debug_log.txt")

        // Create/Clear log file
        try? "".write(to: logFileURL!, atomically: true, encoding: .utf8)

        // Also print to console
        print("Log file initialized at: \(logFileURL?.path ?? "unknown")")
        // Log the path to the internal logs
        Task { @MainActor in
            logs.append("Log file path: \(logFileURL?.path ?? "unknown")")
        }
    }

    func log(_ message: String) {
        let timestamp = DateFormatter.localizedString(
            from: Date(), dateStyle: .none, timeStyle: .medium)
        let line = "[\(timestamp)] \(message)"

        Task { @MainActor in
            logs.append(line)
            if logs.count > 1000 {
                logs.removeFirst(100)
            }
        }

        // Write to file
        if let fileURL = logFileURL, let data = (line + "\n").data(using: .utf8) {
            if let handle = try? FileHandle(forWritingTo: fileURL) {
                handle.seekToEndOfFile()
                handle.write(data)
                handle.closeFile()
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        isRunning = false
        log("Process cancelled by user.")
        progressMessage = "Cancelled"
    }

    // MARK: - Phase 1: Consolidation

    func runPhase1(sources: [URL], destination: URL) {
        guard !isRunning else { return }
        isRunning = true
        progressMessage = "Starting Phase 1..."
        logs = []

        task = Task {
            do {
                log("Phase 1 Started.")
                log("Sources: \(sources.map { $0.lastPathComponent }.joined(separator: ", "))")
                log("Destination: \(destination.path)")

                var foundLibraries: [URL] = []
                let libraryExts = ["photoslibrary", "photolibrary"]

                // Deep scan sources for libraries
                for src in sources {
                    if Task.isCancelled { break }

                    // If src itself is a library
                    if libraryExts.contains(src.pathExtension.lowercased()) {
                        foundLibraries.append(src)
                        continue
                    }

                    // Recursive scan
                    log("Scanning \(src.lastPathComponent)...")
                    let enumerator = fileManager.enumerator(
                        at: src, includingPropertiesForKeys: nil,
                        options: [.skipsHiddenFiles, .skipsPackageDescendants])
                    while let url = enumerator?.nextObject() as? URL {
                        if Task.isCancelled { break }
                        if libraryExts.contains(url.pathExtension.lowercased()) {
                            foundLibraries.append(url)
                            enumerator?.skipDescendants()
                        }
                    }
                }

                if Task.isCancelled { throw CancellationError() }

                log("Found \(foundLibraries.count) libraries.")

                for (index, lib) in foundLibraries.enumerated() {
                    if Task.isCancelled { break }
                    progressMessage =
                        "Moving \(index + 1)/\(foundLibraries.count): \(lib.lastPathComponent)"

                    let name = lib.lastPathComponent
                    var destURL = destination.appendingPathComponent(name)

                    // Collision
                    var counter = 1
                    let baseName = (name as NSString).deletingPathExtension
                    let ext = (name as NSString).pathExtension

                    while fileManager.fileExists(atPath: destURL.path) {
                        let newName = "\(baseName)_v\(counter).\(ext)"
                        destURL = destination.appendingPathComponent(newName)
                        counter += 1
                    }

                    do {
                        try fileManager.moveItem(at: lib, to: destURL)
                        log("Moved: \(lib.lastPathComponent) -> \(destURL.lastPathComponent)")
                    } catch {
                        log("ERROR moving \(lib.path): \(error.localizedDescription)")
                    }
                }

                log("Phase 1 Complete.")
                progressMessage = "Phase 1 Complete."
            } catch {
                if error is CancellationError {
                    log("Operation cancelled.")
                } else {
                    log("Error: \(error.localizedDescription)")
                }
            }
            isRunning = false
        }
    }

    // MARK: - Phase 2: Extraction

    // MARK: - Phase 2: Extraction (Optimized)

    func runPhase2(sourceDir: URL, destinationRoot: URL) {
        guard !isRunning else { return }
        isRunning = true
        setupLogFile()
        progressMessage = "Starting Phase 2 (Parallel Mode)..."
        // logs = [] // Keep existing logs or reset? Resetting is safer for UI.
        Task { @MainActor in logs = [] }

        task = Task {
            do {
                log("Phase 2 Started (High Performance).")
                log("=== Configuration Verification ===")
                log("Input Source (Raw):        \(sourceDir.path)")
                log("Input Source (Resolved):   \(sourceDir.resolvingSymlinksInPath().path)")
                log("Input Source (Standard):   \(sourceDir.standardizedFileURL.path)")
                log("Destination Root:          \(destinationRoot.path)")
                log("==================================")

                // 1. Find libraries
                var libraries: [URL] = []
                let libraryExts = ["photoslibrary", "photolibrary"]

                // Security Scope Access
                let isScoped = sourceDir.startAccessingSecurityScopedResource()
                log("Security Scope Access: \(isScoped)")
                defer {
                    if isScoped { sourceDir.stopAccessingSecurityScopedResource() }
                }

                // Check if the sourceDir ITSELF is a library
                if libraryExts.contains(sourceDir.pathExtension.lowercased()) {
                    log("Input source is identified as a library immediately.")
                    libraries.append(sourceDir)
                } else {
                    log("Scanning contents of directory: \(sourceDir.path)")

                    // DEBUG: Run 'ls -la' via shell to verify OS visibility
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: "/bin/ls")
                    process.arguments = ["-la", sourceDir.path]
                    let pipe = Pipe()
                    process.standardOutput = pipe
                    process.standardError = pipe
                    do {
                        try process.run()
                        let data = pipe.fileHandleForReading.readDataToEndOfFile()
                        if let output = String(data: data, encoding: .utf8) {
                            log("Shell 'ls -la' output:\n\(output)")
                        }
                    } catch {
                        log("Failed to run shell ls: \(error)")
                    }

                    // DEBUG: Diagnostics
                    do {
                        let attrs = try fileManager.attributesOfItem(atPath: sourceDir.path)
                        log("Source Directory Attributes: \(attrs)")

                        let resourceValues = try sourceDir.resourceValues(forKeys: [
                            .isDirectoryKey, .isReadableKey, .isExecutableKey,
                        ])
                        log(
                            "Resource Values: isDirectory=\(resourceValues.isDirectory ?? false), isReadable=\(resourceValues.isReadable ?? false), isExecutable=\(resourceValues.isExecutable ?? false)"
                        )
                    } catch {
                        log("Failed to get attributes: \(error)")
                    }

                    // DEBUG: List top level contents first to verify visibility
                    // Try without options to see EVERYTHING
                    if let contents = try? fileManager.contentsOfDirectory(atPath: sourceDir.path) {
                        log("Raw contents (contentsOfDirectory): \(contents)")
                        if contents.count <= 1 && contents.contains(".DS_Store") {
                            log(
                                "WARNING: Directory appears empty. Check permissions or if folder is actually empty."
                            )
                        }
                    } else {
                        log(
                            "Could not list top-level contents of \(sourceDir.path). Check permissions."
                        )
                    }

                    // Scan contents using enumerator
                    let enumerator = fileManager.enumerator(
                        at: sourceDir,
                        includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
                        options: [.skipsHiddenFiles, .skipsPackageDescendants])

                    while let url = enumerator?.nextObject() as? URL {
                        if Task.isCancelled { break }

                        let name = url.lastPathComponent
                        let ext = url.pathExtension.lowercased()

                        // DEBUG: Log first few items to see what enumerator is doing
                        // log("  Enumerator saw: \(name) (\(ext))")

                        if libraryExts.contains(ext) {
                            log("  Found Candidate: \(name)")
                            libraries.append(url)
                            enumerator?.skipDescendants()
                        }
                    }
                }

                log("Found \(libraries.count) libraries.")

                // 2. Process libraries
                for (libIndex, lib) in libraries.enumerated() {
                    if Task.isCancelled { break }
                    log(
                        "Processing Library \(libIndex + 1)/\(libraries.count): \(lib.lastPathComponent)"
                    )

                    // Identify Masters/Originals
                    var scanRoots: [URL] = []

                    // Strategy 1: List contents (case-insensitive)
                    do {
                        let contents = try fileManager.contentsOfDirectory(
                            at: lib, includingPropertiesForKeys: [.isDirectoryKey],
                            options: [.skipsHiddenFiles])

                        log(
                            "  Contents of \(lib.lastPathComponent): \(contents.map { $0.lastPathComponent }.joined(separator: ", "))"
                        )

                        for item in contents {
                            let name = item.lastPathComponent.lowercased()
                            if name == "originals" || name == "masters" || name == "masters.legacy"
                            {
                                log("    Match found via listing: \(item.lastPathComponent)")
                                scanRoots.append(item)
                            }
                        }
                    } catch {
                        log("  Error reading library content listing: \(error)")
                    }

                    // Strategy 2: Direct path check (Fallback if listing failed or missed)
                    if scanRoots.isEmpty {
                        log("  Listing found nothing. Trying direct paths...")
                        let candidates = [
                            "Originals", "originals", "Masters", "masters", "Masters.legacy",
                        ]
                        for c in candidates {
                            let u = lib.appendingPathComponent(c)
                            var isDir: ObjCBool = false
                            if fileManager.fileExists(atPath: u.path, isDirectory: &isDir)
                                && isDir.boolValue
                            {
                                log("    Match found via direct check: \(c)")
                                scanRoots.append(u)
                            }
                        }
                    }

                    if scanRoots.isEmpty {
                        log("  [Skip] No 'Masters' or 'Originals' folder found in \(lib.path).")
                        // Debug: list contents
                        if let contents = try? fileManager.contentsOfDirectory(atPath: lib.path) {
                            log("  Contents were: \(contents.joined(separator: ", "))")
                        }
                        continue
                    }

                    // 3. Parallel Scan & Move
                    for root in scanRoots {
                        if Task.isCancelled { break }
                        log("  Scanning files in \(root.lastPathComponent)...")

                        try await withThrowingTaskGroup(of: Void.self) { group in
                            // Concurrency limiter
                            let maxConcurrency = 16
                            var activefiles = 0
                            var fileCount = 0

                            // Iterate FastScanner
                            for await candidate in FastScanner.scan(rootPath: root.path) {
                                if Task.isCancelled { break }
                                if candidate.isDir { continue }

                                // Ignore .DS_Store
                                if candidate.name == ".DS_Store" { continue }

                                activefiles += 1
                                fileCount += 1

                                if fileCount % 100 == 0 {
                                    log("    Scanned \(fileCount) files...")
                                }

                                // Reconstruct URL
                                let fileURL = root.appendingPathComponent(candidate.relativePath)

                                // Spawn task
                                group.addTask {
                                    // Extract Date
                                    let ymd = await self.extractDate(
                                        url: fileURL, fallbackMtime: candidate.mtime)
                                    // Move
                                    try self.moveFile(fileURL, to: destinationRoot, ymd: ymd)
                                }

                                // Backpressure
                                if activefiles >= maxConcurrency {
                                    try await group.next()
                                    activefiles -= 1
                                }
                            }

                            // Drain remaining
                            while try await group.next() != nil {}
                            log(
                                "  Finished scanning \(root.lastPathComponent). Total files processed: \(fileCount)"
                            )
                        }
                    }
                }

                log("Phase 2 Complete.")
                progressMessage = "Phase 2 Complete."

            } catch {
                if error is CancellationError {
                    log("Operation cancelled.")
                } else {
                    log("Error: \(error.localizedDescription)")
                }
            }
            isRunning = false
        }
    }

    nonisolated private func extractDate(url: URL, fallbackMtime: Int64? = nil) async -> String {
        let extractor = ExifDateExtractor()  // Create local instance or assume stateless
        // Actually ExifDateExtractor might be expensive to init?
        // Let's assume we can reuse a shared one if it's Sendable.
        // For now, new instance is safest if light.
        // Wait, ExifDateExtractor logic is just func calls on self usually.
        // Let's create a local one to be safe and independent.

        if let d = extractor.exifDateYMD(url) {
            return d
        }
        if let d = await extractor.videoDateYMD(url) {
            return d
        }
        // Fallback
        if let mtime = fallbackMtime {
            let dt = Date(timeIntervalSince1970: TimeInterval(mtime))
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd"
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            return formatter.string(from: dt)
        }
        return "1970-01-01"
    }

    nonisolated private func moveFile(_ src: URL, to root: URL, ymd: String) throws {
        let fm = FileManager.default  // Local ref
        let components = ymd.split(separator: "-")
        let (yyyy, mm, dd) = (components[0], components[1], components[2])
        let dayDir = root.appendingPathComponent("\(yyyy)/\(mm)/\(dd)")

        // Critical Section for Directory Creation (Optimistic)
        if !fm.fileExists(atPath: dayDir.path) {
            try? fm.createDirectory(at: dayDir, withIntermediateDirectories: true)
        }

        let fileName = src.lastPathComponent
        let baseName = (fileName as NSString).deletingPathExtension
        let ext = (fileName as NSString).pathExtension

        // Collision Handling with Retry
        // In parallel, two threads might pick same target name.
        // We assume fileManager.moveItem fails if exists.

        var counter = 1
        var moved = false

        while !moved {
            if Task.isCancelled { throw CancellationError() }

            // Calculate candidate name
            // Note: In high concurrency, simply checking fileExists(atPath:) is race-prone.
            // But for distinct source files, collisions only happen if filenames are identical.
            // We iterate until we find a free slot.

            let candidateName =
                (counter == 1)
                ? fileName
                : (ext.isEmpty ? "\(baseName)_v\(counter)" : "\(baseName)_v\(counter).\(ext)")
            let targetURL = dayDir.appendingPathComponent(candidateName)

            if !fm.fileExists(atPath: targetURL.path) {
                do {
                    try fm.moveItem(at: src, to: targetURL)
                    moved = true
                } catch {
                    let nsError = error as NSError
                    if nsError.domain == NSCocoaErrorDomain && nsError.code == 516 {
                        // File exists (race condition), retry
                    } else {
                        throw error
                    }
                }
            } else {
                // File exists (collision).
                // Check if they are identical (Content Duplicate)
                // If identical, we OVERWRITE (remove dest, move src).
                if counter == 1 && filesAreIdentical(src, targetURL) {
                    // Log? (Can't easily log from nonisolated async without MainActor call, skipping log for speed/safety)
                    do {
                        try fm.removeItem(at: targetURL)
                        try fm.moveItem(at: src, to: targetURL)
                        moved = true
                    } catch {
                        // Failed to overwrite, fallback to rename
                    }
                }
            }

            counter += 1
            if counter > 1000 { break }
        }
    }

    nonisolated private func filesAreIdentical(_ url1: URL, _ url2: URL) -> Bool {
        // Quick Check: Size
        guard let attrs1 = try? FileManager.default.attributesOfItem(atPath: url1.path),
            let attrs2 = try? FileManager.default.attributesOfItem(atPath: url2.path),
            let size1 = attrs1[.size] as? Int64,
            let size2 = attrs2[.size] as? Int64,
            size1 == size2
        else {
            return false
        }

        // Quick Hash Check: First 4KB AND Last 4KB
        do {
            let handle1 = try FileHandle(forReadingFrom: url1)
            let handle2 = try FileHandle(forReadingFrom: url2)
            defer {
                try? handle1.close()
                try? handle2.close()
            }

            // HEAD (Start)
            let head1 = try handle1.read(upToCount: 4096)
            let head2 = try handle2.read(upToCount: 4096)
            if head1 != head2 { return false }

            // TAIL (End)
            // If file is larger than 4KB, check the tail too.
            if size1 > 4096 {
                try handle1.seek(toOffset: UInt64(size1 - 4096))
                try handle2.seek(toOffset: UInt64(size2 - 4096))

                let tail1 = try handle1.read(upToCount: 4096)
                let tail2 = try handle2.read(upToCount: 4096)

                if tail1 != tail2 { return false }
            }

            return true
        } catch {
            return false
        }
    }
}
