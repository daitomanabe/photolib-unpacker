import Foundation
import ImageIO
import SwiftUI

@MainActor
class UnpackerEngine: ObservableObject {
    @Published var isRunning = false
    @Published var logs: [String] = []
    @Published var progressMessage: String = "Ready"
    @Published var minFileSizeKB: Double = 0.0

    // permission handling
    @Published var permissionNeededURL: URL?
    private var pendingContinuations: [URL: [CheckedContinuation<Bool, Never>]] = [:]

    private var task: Task<Void, Never>?
    private let extractor = ExifDateExtractor()
    private let fileManager = FileManager.default

    // MARK: - Extension Constants
    static let imageExtensions = ["jpg", "jpeg", "png", "heic", "tiff", "dng", "gif", "bmp", "arw", "cr2", "nef", "orf", "raf"]
    static let videoExtensions = ["mp4", "mov", "avi", "mts", "m2ts", "wmv", "flv", "mkv", "3gp", "m4v"]

    // MARK: - Logging
    private var logFileURL: URL?

    private func setupLogFile() {
        let bundleURL = Bundle.main.bundleURL
        logFileURL = bundleURL.deletingLastPathComponent().appendingPathComponent(
            "migration_debug_log.txt")

        try? "".write(to: logFileURL!, atomically: true, encoding: .utf8)

        print("Log file initialized at: \(logFileURL?.path ?? "unknown")")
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
        
        // Resume all pending permission waits so they can exit
        for (_, continuations) in pendingContinuations {
            for c in continuations {
                c.resume(returning: false)
            }
        }
        pendingContinuations.removeAll()
        permissionNeededURL = nil
    }

    // MARK: - Permission Granting (Called from UI)
    func grantPermission() {
        guard let url = permissionNeededURL else { return }
        let continuations = pendingContinuations[url] ?? []
        pendingContinuations.removeValue(forKey: url)
        permissionNeededURL = nil
        
        for c in continuations {
            c.resume(returning: true)
        }
        
        // Check if there are other URLs waiting
        if let nextURL = pendingContinuations.keys.first {
            permissionNeededURL = nextURL
        }
    }

    func skipPermission() {
        guard let url = permissionNeededURL else { return }
        let continuations = pendingContinuations[url] ?? []
        pendingContinuations.removeValue(forKey: url)
        permissionNeededURL = nil
        
        for c in continuations {
            c.resume(returning: false)
        }
        
        // Check if there are other URLs waiting
        if let nextURL = pendingContinuations.keys.first {
            permissionNeededURL = nextURL
        }
    }

    private func askForPermission(url: URL) async -> Bool {
        return await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                if var queue = self.pendingContinuations[url] {
                    queue.append(continuation)
                    self.pendingContinuations[url] = queue
                    return
                }
                
                self.pendingContinuations[url] = [continuation]
                
                if self.permissionNeededURL == nil {
                    self.permissionNeededURL = url
                }
            }
        }
    }

    func checkAccess(url: URL) async -> Bool {
        let isScoped = url.startAccessingSecurityScopedResource()
        defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
        
        // Simple write test
        let testFile = url.appendingPathComponent(".permission_test_\(UUID().uuidString)")
        do {
            try "test".write(to: testFile, atomically: true, encoding: .utf8)
            try fileManager.removeItem(at: testFile)
            return true
        } catch {
            return await askForPermission(url: url)
        }
    }

    // MARK: - Public API

    func runPhase1(sources: [URL], destination: URL) {
        guard !isRunning else { return }
        isRunning = true
        progressMessage = "Starting Phase 1..."
        logs = []

        task = Task {
            do {
                try await performPhase1(sources: sources, destination: destination)
                log("Phase 1 Complete.")
                progressMessage = "Phase 1 Complete."
            } catch is CancellationError {
                log("Operation cancelled.")
            } catch {
                log("Error: \(error.localizedDescription)")
            }
            isRunning = false
        }
    }

    func runPhase2(sourceDir: URL, destinationRoot: URL) {
        guard !isRunning else { return }
        isRunning = true
        setupLogFile()
        progressMessage = "Starting Phase 2..."
        Task { @MainActor in logs = [] }

        task = Task {
            do {
                try await performPhase2(sourceDir: sourceDir, destinationRoot: destinationRoot)
                log("Phase 2 Complete.")
                progressMessage = "Phase 2 Complete."
            } catch is CancellationError {
                log("Operation cancelled.")
            } catch {
                log("Error: \(error.localizedDescription)")
            }
            isRunning = false
        }
    }

    func runCombined(sources: [URL], destination: URL) {
        guard !isRunning else { return }
        isRunning = true
        setupLogFile()
        progressMessage = "Starting Combined Phase 1 & 2..."
        logs = []

        task = Task {
            do {
                log("=== Combined Operation Started ===")
                
                // Phase 1
                try await performPhase1(sources: sources, destination: destination)
                
                if Task.isCancelled { throw CancellationError() }
                
                // Phase 2
                log("\n--- Transitioning to Phase 2 ---")
                let extractionDest = destination.deletingLastPathComponent().appendingPathComponent(
                    destination.lastPathComponent + "_extracted")
                
                try fileManager.createDirectory(at: extractionDest, withIntermediateDirectories: true)
                
                try await performPhase2(sourceDir: destination, destinationRoot: extractionDest)
                
                log("=== Combined Operation Complete ===")
                progressMessage = "All Phases Complete."
            } catch is CancellationError {
                log("Operation cancelled.")
            } catch {
                log("Error: \(error.localizedDescription)")
            }
            isRunning = false
        }
    }

    func runPhase3(sources: [URL], destinationRoot: URL, extensions: Set<String>? = nil) {
        guard !isRunning else { return }
        isRunning = true
        setupLogFile()
        progressMessage = "Starting Phase 3 (Loose Media rescue)..."
        Task { @MainActor in logs = [] }

        task = Task {
            do {
                try await performPhase3(sources: sources, destinationRoot: destinationRoot, extensions: extensions)
                log("Phase 3 Complete.")
                progressMessage = "Phase 3 Complete."
            } catch is CancellationError {
                log("Operation cancelled.")
            } catch {
                log("Error: \(error.localizedDescription)")
            }
            isRunning = false
        }
    }

    // MARK: - Core Logic

    private func performPhase1(sources: [URL], destination: URL) async throws {
        log("Phase 1: Consolidation Started.")
        log("Sources: \(sources.map { $0.lastPathComponent }.joined(separator: ", "))")
        log("Destination: \(destination.path)")

        let isDestScoped = destination.startAccessingSecurityScopedResource()
        defer { if isDestScoped { destination.stopAccessingSecurityScopedResource() } }

        var foundLibraries: [URL] = []
        let libraryExts = ["photoslibrary", "photolibrary"]

        for src in sources {
            if Task.isCancelled { break }
            let isSrcScoped = src.startAccessingSecurityScopedResource()
            
            if libraryExts.contains(src.pathExtension.lowercased()) {
                foundLibraries.append(src)
                if isSrcScoped { src.stopAccessingSecurityScopedResource() }
                continue
            }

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
            if isSrcScoped { src.stopAccessingSecurityScopedResource() }
        }

        if Task.isCancelled { throw CancellationError() }
        log("Found \(foundLibraries.count) libraries.")

        for (index, lib) in foundLibraries.enumerated() {
            if Task.isCancelled { throw CancellationError() }
            progressMessage = "Phase 1: Moving \(index + 1)/\(foundLibraries.count): \(lib.lastPathComponent)"

            let name = lib.lastPathComponent
            var destURL = destination.appendingPathComponent(name)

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
    }

    private func performPhase2(sourceDir: URL, destinationRoot: URL) async throws {
        log("Phase 2: Extraction Started.")
        log("Source: \(sourceDir.path)")
        log("Destination: \(destinationRoot.path)")

        var libraries: [URL] = []
        let libraryExts = ["photoslibrary", "photolibrary"]

        let isSrcScoped = sourceDir.startAccessingSecurityScopedResource()
        defer { if isSrcScoped { sourceDir.stopAccessingSecurityScopedResource() } }

        let isDestScoped = destinationRoot.startAccessingSecurityScopedResource()
        defer { if isDestScoped { destinationRoot.stopAccessingSecurityScopedResource() } }

        if libraryExts.contains(sourceDir.pathExtension.lowercased()) {
            libraries.append(sourceDir)
        } else {
            let enumerator = fileManager.enumerator(
                at: sourceDir,
                includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants])

            while let url = enumerator?.nextObject() as? URL {
                if Task.isCancelled { break }
                if libraryExts.contains(url.pathExtension.lowercased()) {
                    libraries.append(url)
                    enumerator?.skipDescendants()
                }
            }
        }

        if Task.isCancelled { throw CancellationError() }
        log("Found \(libraries.count) libraries in source.")

        for (libIndex, lib) in libraries.enumerated() {
            if Task.isCancelled { throw CancellationError() }
            log("Processing Library \(libIndex + 1)/\(libraries.count): \(lib.lastPathComponent)")

            var scanRoots: [URL] = []
            if let contents = try? fileManager.contentsOfDirectory(at: lib, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
                for item in contents {
                    let name = item.lastPathComponent.lowercased()
                    if name == "originals" || name == "masters" || name == "masters.legacy" {
                        scanRoots.append(item)
                    }
                }
            }

            if scanRoots.isEmpty {
                let candidates = ["Originals", "originals", "Masters", "masters", "Masters.legacy"]
                for c in candidates {
                    let u = lib.appendingPathComponent(c)
                    var isDir: ObjCBool = false
                    if fileManager.fileExists(atPath: u.path, isDirectory: &isDir) && isDir.boolValue {
                        scanRoots.append(u)
                    }
                }
            }

            for root in scanRoots {
                if Task.isCancelled { throw CancellationError() }
                log("  Scanning files in \(root.lastPathComponent)...")

                try await withThrowingTaskGroup(of: Void.self) { group in
                    let maxConcurrency = 16
                    var activefiles = 0
                    var fileCount = 0

                    for await candidate in FastScanner.scan(rootPath: root.path) {
                        if Task.isCancelled { break }
                        if candidate.isDir || candidate.name == ".DS_Store" { continue }

                        // Size Filter
                        let minBytes = Int64(self.minFileSizeKB * 1024)
                        if candidate.size < minBytes { continue }

                        activefiles += 1
                        fileCount += 1
                        if fileCount % 100 == 0 {
                            progressMessage = "Phase 2: Scanned \(fileCount) files in \(lib.lastPathComponent)"
                        }

                        let fileURL = root.appendingPathComponent(candidate.relativePath)
                        group.addTask {
                            let ymd = await self.extractDate(url: fileURL, fallbackMtime: candidate.mtime)
                            var retryCount = 0
                            var success = false
                            
                            while !success && retryCount < 2 {
                                do {
                                    try self.moveFile(fileURL, to: destinationRoot, ymd: ymd)
                                    success = true
                                } catch {
                                    let nsError = error as NSError
                                    if nsError.domain == NSCocoaErrorDomain && (nsError.code == 513 || nsError.code == 257) {
                                        // Permission denied
                                        await self.log("Permission denied for \"\(fileURL.lastPathComponent)\". Waiting for user...")
                                        if await self.askForPermission(url: destinationRoot) {
                                            retryCount += 1
                                            continue
                                        }
                                    }
                                    await self.log("Error: Skipping \"\(fileURL.lastPathComponent)\": \(error.localizedDescription)")
                                    break
                                }
                            }
                        }

                        if activefiles >= maxConcurrency {
                            try await group.next()
                            activefiles -= 1
                        }
                    }
                    while try await group.next() != nil {}
                }
            }
        }
    }

    private func performPhase3(sources: [URL], destinationRoot: URL, extensions: Set<String>? = nil) async throws {
        log("Phase 3: Loose Media Rescue Started.")
        log("Sources: \(sources.map { $0.path }.joined(separator: ", "))")
        log("Destination: \(destinationRoot.path)")

        let mediaExtensions: Set<String>
        if let provided = extensions, !provided.isEmpty {
            mediaExtensions = Set(provided.map { $0.lowercased() })
        } else {
            // Default list if none provided
            mediaExtensions = Set((UnpackerEngine.imageExtensions + UnpackerEngine.videoExtensions).map { $0.lowercased() })
        }
        
        log("Enabled Extensions: \(mediaExtensions.sorted().joined(separator: ", "))")

        let isDestScoped = destinationRoot.startAccessingSecurityScopedResource()
        defer { if isDestScoped { destinationRoot.stopAccessingSecurityScopedResource() } }

        var totalFileCount = 0
        
        for sourceDir in sources {
            if Task.isCancelled { break }
            log("Scanning source: \(sourceDir.path)")
            
            let isSrcScoped = sourceDir.startAccessingSecurityScopedResource()
            
            try await withThrowingTaskGroup(of: Void.self) { group in
                let maxConcurrency = 16
                var activefiles = 0
                var fileCount = 0

                for await candidate in FastScanner.scan(rootPath: sourceDir.path) {
                    if Task.isCancelled { break }
                    if candidate.isDir { continue }
                    
                    // Size Filter
                    let minBytes = Int64(self.minFileSizeKB * 1024)
                    if candidate.size < minBytes { continue }

                    let ext = (candidate.name as NSString).pathExtension.lowercased()
                    guard mediaExtensions.contains(ext) else { continue }
                    
                    if candidate.relativePath.contains(".photoslibrary/") || candidate.relativePath.contains(".photolibrary/") {
                        continue
                    }

                    activefiles += 1
                    fileCount += 1
                    totalFileCount += 1
                    if totalFileCount % 100 == 0 {
                        progressMessage = "Phase 3: Found \(totalFileCount) media files..."
                    }

                    let fileURL = sourceDir.appendingPathComponent(candidate.relativePath)
                    group.addTask {
                        let ymd = await self.extractDate(url: fileURL, fallbackMtime: candidate.mtime)
                        var retryCount = 0
                        var success = false
                        
                        while !success && retryCount < 2 {
                            do {
                                try self.moveFile(fileURL, to: destinationRoot, ymd: ymd)
                                success = true
                            } catch {
                                let nsError = error as NSError
                                if nsError.domain == NSCocoaErrorDomain && (nsError.code == 513 || nsError.code == 257) {
                                    // Permission denied
                                    await self.log("Permission denied for \"\(fileURL.lastPathComponent)\". Waiting for user...")
                                    if await self.askForPermission(url: destinationRoot) {
                                        retryCount += 1
                                        continue
                                    }
                                }
                                await self.log("Error: Skipping \"\(fileURL.lastPathComponent)\": \(error.localizedDescription)")
                                break
                            }
                        }
                    }

                    if activefiles >= maxConcurrency {
                        try await group.next()
                        activefiles -= 1
                    }
                }
                while try await group.next() != nil {}
                log("  Source complete: \(sourceDir.lastPathComponent). Found \(fileCount) files.")
            }
            
            if isSrcScoped { sourceDir.stopAccessingSecurityScopedResource() }
        }
        
        log("Phase 3: Finished scanning all sources. Total media files processed: \(totalFileCount)")
    }

    nonisolated private func extractDate(url: URL, fallbackMtime: Int64? = nil) async -> String {
        let localExtractor = ExifDateExtractor()
        // 1. Image EXIF
        if let d = localExtractor.exifDateYMD(url) { return d }
        // 2. Video Metadata
        if let d = await localExtractor.videoDateYMD(url) { return d }
        // 3. File Creation/Birth Date (Best fallback for loose files)
        if let d = localExtractor.fileAttributeDateYMD(url) { return d }
        
        // 4. MTime from FastScanner (Epoch)
        if let mtime = fallbackMtime {
            return ExifDateExtractor.ymdFromEpochUTC(mtime)
        }
        return "1970-01-01"
    }

    nonisolated private func moveFile(_ src: URL, to root: URL, ymd: String) throws {
        let fm = FileManager.default
        let components = ymd.split(separator: "-")
        let (yyyy, mm, dds) = (components[0], components[1], components[2])
        let dayDir = root.appendingPathComponent("\(yyyy)/\(mm)/\(dds)")

        // Re-access scope if possible (though we prefer it process-wide)
        let isScoped = root.startAccessingSecurityScopedResource()
        defer { if isScoped { root.stopAccessingSecurityScopedResource() } }

        if !fm.fileExists(atPath: dayDir.path) {
            do {
                try fm.createDirectory(at: dayDir, withIntermediateDirectories: true)
            } catch {
                throw error
            }
        }

        let fileName = src.lastPathComponent
        let baseName = (fileName as NSString).deletingPathExtension
        let ext = (fileName as NSString).pathExtension

        var counter = 1
        var moved = false

        while !moved {
            if Task.isCancelled { throw CancellationError() }
            let candidateName = (counter == 1) ? fileName : (ext.isEmpty ? "\(baseName)_v\(counter)" : "\(baseName)_v\(counter).\(ext)")
            let targetURL = dayDir.appendingPathComponent(candidateName)

            if !fm.fileExists(atPath: targetURL.path) {
                do {
                    try fm.moveItem(at: src, to: targetURL)
                    moved = true
                } catch {
                    let nsError = error as NSError
                    if nsError.domain == NSCocoaErrorDomain && nsError.code == 516 { continue }
                    throw error
                }
            } else {
                if counter == 1 && filesAreIdentical(src, targetURL) {
                    try? fm.removeItem(at: targetURL)
                    try? fm.moveItem(at: src, to: targetURL)
                    moved = true
                }
            }
            counter += 1
            if counter > 1000 { break }
        }
    }

    nonisolated private func filesAreIdentical(_ url1: URL, _ url2: URL) -> Bool {
        guard let attrs1 = try? FileManager.default.attributesOfItem(atPath: url1.path),
            let attrs2 = try? FileManager.default.attributesOfItem(atPath: url2.path),
            let size1 = attrs1[.size] as? Int64,
            let size2 = attrs2[.size] as? Int64,
            size1 == size2
        else { return false }

        do {
            let handle1 = try FileHandle(forReadingFrom: url1)
            let handle2 = try FileHandle(forReadingFrom: url2)
            defer { try? handle1.close(); try? handle2.close() }

            let head1 = try handle1.read(upToCount: 4096)
            let head2 = try handle2.read(upToCount: 4096)
            if head1 != head2 { return false }

            if size1 > 4096 {
                try handle1.seek(toOffset: UInt64(size1 - 4096))
                try handle2.seek(toOffset: UInt64(size2 - 4096))
                let tail1 = try handle1.read(upToCount: 4096)
                let tail2 = try handle2.read(upToCount: 4096)
                if tail1 != tail2 { return false }
            }
            return true
        } catch { return false }
    }
}
