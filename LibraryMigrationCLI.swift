import Foundation
import ImageIO

// NOTE: Compile with:
// swiftc -o migration_tool LibraryMigrationCLI.swift ExifDateExtractor.swift VolumeResolver.swift

@main
struct LibraryMigrationCLI {
    static func main() async {
        print("==========================================")
        print("   Photo Library Migration Tool v1.0")
        print("==========================================")
        print("Select Phase:")
        print("1. Phase 1: Library Discovery & Consolidation (Move .photoslibrary/.photolibrary)")
        print("2. Phase 2: Master File Extraction (Extract Originals to YYYY/MM/DD)")
        print("q. Quit")
        
        print("\nInput selection: ", terminator: "")
        guard let input = readLine(), !input.isEmpty else { return }
        
        switch input {
        case "1":
            await runPhase1()
        case "2":
            await runPhase2()
        case "q":
            print("Bye.")
            return
        default:
            print("Invalid input.")
        }
    }
    
    // MARK: - Phase 1
    
    static func runPhase1() async {
        print("\n--- Phase 1: Library Discovery ---")
        print("Enter Source Directories (comma separated, or drag & drop):")
        guard let srcLine = readLine() else { return }
        let sources = parsePaths(srcLine)
        
        print("Enter Destination Directory:")
        guard let destLine = readLine(), let dest = parsePaths(destLine).first else {
            print("Invalid destination.")
            return
        }
        
        print("\nScanning sources: \(sources.map { $0.path })")
        print("Destination: \(dest.path)")
        
        var foundLibraries: [URL] = []
        let fm = FileManager.default
        let libraryExts = ["photoslibrary", "photolibrary"]
        
        for src in sources {
            let enumerator = fm.enumerator(at: src, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants])
            while let url = enumerator?.nextObject() as? URL {
                if libraryExts.contains(url.pathExtension.lowercased()) {
                    foundLibraries.append(url)
                    enumerator?.skipDescendants() // Treat bundle as file
                }
            }
        }
        
        print("Found \(foundLibraries.count) libraries.")
        
        if foundLibraries.isEmpty { return }
        
        print("Proceed to move? (y/n): ", terminator: "")
        guard readLine() == "y" else { return }
        
        for lib in foundLibraries {
            let name = lib.lastPathComponent
            var destURL = dest.appendingPathComponent(name)
            
            // Collision handling
            var counter = 1
            let baseName = (name as NSString).deletingPathExtension
            let ext = (name as NSString).pathExtension
            
            while fm.fileExists(atPath: destURL.path) {
                let newName = "\(baseName)_v\(counter).\(ext)"
                destURL = dest.appendingPathComponent(newName)
                counter += 1
            }
            
            do {
                print("Moving: \(lib.lastPathComponent) -> \(destURL.lastPathComponent)")
                try fm.moveItem(at: lib, to: destURL)
            } catch {
                print("Error moving \(lib.path): \(error.localizedDescription)")
            }
        }
        print("Phase 1 Complete.")
    }
    
    // MARK: - Phase 2
    
    static func runPhase2() async {
        print("\n--- Phase 2: Master Extraction & Organization ---")
        print("Enter Directory containing Libraries (or drag folder):")
        guard let srcLine = readLine(), let srcRoot = parsePaths(srcLine).first else { return }
        
        print("Enter Destination Root for Originals (e.g. /daito-lab/OrganizedPhotos):")
        guard let destLine = readLine(), let destRoot = parsePaths(destLine).first else { return }
        
        print("\nSearching for libraries in \(srcRoot.path)...")
        
        let fm = FileManager.default
        var libraries: [URL] = []
        let libraryExts = ["photoslibrary", "photolibrary"]
        
        // Find libraries at top level (or deep scan? User said "iPhoto, photolibrary inside specified folder" so likely deep scan or direct)
        // Let's do a deep scan for libraries within the input folder
        let enumerator = fm.enumerator(at: srcRoot, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants])
        while let url = enumerator?.nextObject() as? URL {
            if libraryExts.contains(url.pathExtension.lowercased()) {
                libraries.append(url)
                enumerator?.skipDescendants()
            }
        }
        
        print("Found \(libraries.count) libraries.")
        
        let extractor = ExifDateExtractor()
        
        for lib in libraries {
            print("\nProcessing Library: \(lib.lastPathComponent)")
            
            // Identify Masters/Originals
            // Photos App: "Originals"
            // iPhoto: "Masters" or "Originals"
            // We search inside.
            let possibleDirs = ["Originals", "Masters"]
            var candidates: [URL] = []
            
            for d in possibleDirs {
                let u = lib.appendingPathComponent(d)
                if fm.fileExists(atPath: u.path) {
                    candidates.append(u)
                }
            }
            // Fallback: Check for "Masters.legacy" etc?
            // Or just crawl the whole bundle if specific folders not found?
            // Safer to stick to known structure for now.
            
            if candidates.isEmpty {
                print("Skipping \(lib.lastPathComponent): No 'Masters' or 'Originals' folder found.")
                continue
            }
            
            for originalsDir in candidates {
                print("  Scanning \(originalsDir.path)...")
                
                // Deep scan for files
                let fileEnum = fm.enumerator(at: originalsDir, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
                while let fileURL = fileEnum?.nextObject() as? URL {
                    // Check if file
                    guard let res = try? fileURL.resourceValues(forKeys: [.isRegularFileKey]),
                          res.isRegularFile == true else { continue }
                    
                    // Simple exclusion of obviously system files (DS_Store etc - handled by skipsHiddenFiles usually)
                    if fileURL.lastPathComponent == ".DS_Store" { continue }
                    
                    // Extract Date
                    let ymd: String
                    if let d = extractor.exifDateYMD(fileURL) {
                        ymd = d
                    } else if let d = await extractor.videoDateYMD(fileURL) {
                        ymd = d
                    } else {
                        // MTime fallback
                        let attrs = try? fm.attributesOfItem(atPath: fileURL.path)
                        if let mtime = attrs?[.creationDate] as? Date {
                            let formatter = DateFormatter()
                            formatter.dateFormat = "yyyy-MM-dd"
                            formatter.timeZone = TimeZone(secondsFromGMT: 0)
                            ymd = formatter.string(from: mtime)
                        } else {
                            ymd = "1970-01-01"
                        }
                    }
                    
                    // Build dest path: DestRoot/YYYY/MM/DD/Filename
                    let components = ymd.split(separator: "-")
                    let (yyyy, mm, dd) = (components[0], components[1], components[2])
                    let dayDir = destRoot.appendingPathComponent("\(yyyy)/\(mm)/\(dd)")
                    
                    if !fm.fileExists(atPath: dayDir.path) {
                        try? fm.createDirectory(at: dayDir, withIntermediateDirectories: true)
                    }
                    
                    // Collision handling
                    let fileName = fileURL.lastPathComponent
                    let baseName = (fileName as NSString).deletingPathExtension
                    let ext = (fileName as NSString).pathExtension
                    
                    var targetURL = dayDir.appendingPathComponent(fileName)
                    var counter = 1
                    
                    while fm.fileExists(atPath: targetURL.path) {
                        let newName: String
                        if ext.isEmpty {
                            newName = "\(baseName)_v\(counter)"
                        } else {
                            newName = "\(baseName)_v\(counter).\(ext)"
                        }
                        targetURL = dayDir.appendingPathComponent(newName)
                        counter += 1
                    }
                    
                    // Move
                    do {
                        try fm.moveItem(at: fileURL, to: targetURL)
                        // print("    Moved: \(fileName) -> \(ymd)/\(targetURL.lastPathComponent)")
                    } catch {
                        print("    Error moving \(fileName): \(error.localizedDescription)")
                    }
                }
            }
        }
        
        print("Phase 2 Complete.")
    }
    
    // MARK: - Helpers
    
    static func parsePaths(_ input: String) -> [URL] {
        // Strip quotes and split by comma if multiple
        // Also handle the case where user drags multiple files and terminal puts spaces with escapes.
        // Simple approach: split by comma, assume no commas in filenames for now.
        // Better: handle the escaped space style from terminal.
        
        // Basic clean up
        let refined = input.replacingOccurrences(of: "\\ ", with: " ")
                           .replacingOccurrences(of: "\"", with: "")
                           .trimmingCharacters(in: .whitespacesAndNewlines)
        
        let paths = refined.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
        return paths.map { URL(fileURLWithPath: $0) }
    }
}
