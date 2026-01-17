import Foundation

struct LibraryMigrationCLI {
    static func main() async {
        let engine = UnpackerEngine()
        
        print("--- PhotoLibrary Migration/Rescue CLI ---")
        print("1. Phase 1: Consolidate Libraries")
        print("2. Phase 2: Extract Originals/Masters from Libraries")
        print("3. Phase 3: Loose Media Rescue (Deep Scan)")
        print("Q. Quit")
        print("Select an option: ", terminator: "")
        
        guard let input = readLine()?.lowercased() else { return }
        
        switch input {
        case "1":
            await runPhase1(engine: engine)
        case "2":
            await runPhase2(engine: engine)
        case "3":
            await runPhase3(engine: engine)
        case "q":
            return
        default:
            print("Invalid option.")
        }
    }
    
    static func runPhase1(engine: UnpackerEngine) async {
        print("Enter source paths (comma separated): ", terminator: "")
        guard let srcInput = readLine() else { return }
        let sources = parsePaths(srcInput)
        
        print("Enter destination path: ", terminator: "")
        guard let destInput = readLine() else { return }
        let destination = URL(fileURLWithPath: destInput)
        
        engine.runPhase1(sources: sources, destination: destination)
        await waitAndPrintLogs(engine: engine)
    }
    
    static func runPhase2(engine: UnpackerEngine) async {
        print("Enter source directory/library: ", terminator: "")
        guard let srcInput = readLine() else { return }
        let sourceDir = URL(fileURLWithPath: srcInput)
        
        print("Enter destination ROOT: ", terminator: "")
        guard let destInput = readLine() else { return }
        let destination = URL(fileURLWithPath: destInput)
        
        engine.runPhase2(sourceDir: sourceDir, destinationRoot: destination)
        await waitAndPrintLogs(engine: engine)
    }

    static func runPhase3(engine: UnpackerEngine) async {
        print("Enter source directories (comma separated): ", terminator: "")
        guard let srcInput = readLine() else { return }
        let sources = parsePaths(srcInput)
        
        print("Enter destination ROOT: ", terminator: "")
        guard let destInput = readLine() else { return }
        let destination = URL(fileURLWithPath: destInput)
        
        print("Running Phase 3 with all supported image and video formats...")
        engine.runPhase3(sources: sources, destinationRoot: destination)
        await waitAndPrintLogs(engine: engine)
    }
    
    static func parsePaths(_ input: String) -> [URL] {
        return input.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.map { URL(fileURLWithPath: $0) }
    }
    
    static func waitAndPrintLogs(engine: UnpackerEngine) async {
        var lastLogCount = 0
        while true {
            if !engine.isRunning && engine.progressMessage.contains("Complete") {
                break
            }
            if !engine.isRunning && engine.progressMessage == "Cancelled" {
                break
            }
            
            let currentLogs = engine.logs
            if currentLogs.count > lastLogCount {
                for i in lastLogCount..<currentLogs.count {
                    print(currentLogs[i])
                }
                lastLogCount = currentLogs.count
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
    }
}

// Check for CLI mode
if CommandLine.arguments.contains("--cli") {
    Task {
        await LibraryMigrationCLI.main()
        exit(0)
    }
    RunLoop.main.run()
}
