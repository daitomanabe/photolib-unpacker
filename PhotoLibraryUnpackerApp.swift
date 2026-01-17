import SwiftUI
import UniformTypeIdentifiers

// To compile:
// swiftc -o "MigrationGUI" MigrationApp.swift MigrationEngine.swift ExifDateExtractor.swift VolumeResolver.swift

@main
struct PhotoLibraryUnpackerApp: App {
    @StateObject private var engine = UnpackerEngine()

    var body: some Scene {
        WindowGroup {
            ContentView(engine: engine)
                .frame(minWidth: 800, minHeight: 600)
                .navigationTitle("PhotoLibrary Unpacker")
        }
        .windowResizability(.contentSize)
    }
}

struct ContentView: View {
    @ObservedObject var engine: UnpackerEngine

    @State private var sources: [URL] = []
    @State private var destination: URL?

    var body: some View {
        VStack(spacing: 20) {
            // Header
            Text("PhotoLibrary Unpacker")
                .font(.largeTitle)
                .padding(.top)

            Divider()

            // Inputs
            VStack(alignment: .leading) {
                Text("1. Input Sources (Libraries or Folders containing them)")
                    .font(.headline)

                HStack {
                    List {
                        ForEach(sources, id: \.self) { url in
                            HStack {
                                Image(systemName: "folder")
                                Text(url.path)
                                Spacer()
                            }
                        }
                        .onDelete { idx in
                            sources.remove(atOffsets: idx)
                        }
                    }
                    .frame(height: 120)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.gray.opacity(0.3)))
                    .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                        loadFileURLs(from: providers) { urls in
                            sources.append(contentsOf: urls)
                            // Dedup
                            sources = Array(Set(sources))
                        }
                        return true
                    }

                    VStack {
                        Button("Add...") {
                            openFilePanel(multiple: true, directoriesOnly: false) { urls in
                                sources.append(contentsOf: urls)
                                sources = Array(Set(sources))
                            }
                        }
                        Button("Clear") {
                            sources.removeAll()
                        }
                    }
                }
            }
            .padding(.horizontal)

            // Output
            VStack(alignment: .leading) {
                Text("2. Output Directory")
                    .font(.headline)

                HStack {
                    HStack {
                        Image(systemName: "folder.fill")
                            .foregroundStyle(.blue)
                        Text(destination?.path ?? "Target Folder...")
                            .foregroundStyle(destination == nil ? .secondary : .primary)
                        Spacer()
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.gray.opacity(0.1)))
                    .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                        loadFileURLs(from: providers) { urls in
                            if let first = urls.first {
                                destination = first
                            }
                        }
                        return true
                    }

                    Button("Select...") {
                        openFilePanel(multiple: false, directoriesOnly: true) { urls in
                            destination = urls.first
                        }
                    }
                }
            }
            .padding(.horizontal)

            Divider()

            // Actions
            HStack(spacing: 40) {
                Button(action: {
                    guard let d = destination else { return }
                    engine.runPhase1(sources: sources, destination: d)
                }) {
                    VStack {
                        Text("Phase 1")
                            .font(.headline)
                        Text("Move Libraries Here")
                            .font(.caption)
                    }
                    .frame(width: 150, height: 50)
                }
                .disabled(sources.isEmpty || destination == nil || engine.isRunning)

                Button(action: {
                    guard let d = destination else { return }
                    // For Phase 2, we usually iterate all sources as "roots" to find libraries
                    // Or we assume sources ARE the libraries.
                    // Engine expects a single root usually? No, let's adapt engine or just loop here.
                    // The engine `runPhase2` takes `sourceDir`. If we have multiple sources, we might need a loop?
                    // Let's modify engine call or loop here.
                    // Actually, engine currently takes single `sourceDir`.
                    // We can just loop in engine or just call it sequentially? Engine is async.
                    // Let's call for specific first source or change engine to accept [URL].
                    // For now, let's assume the user selects a FOLDER containing libraries for Phase 2, which matches Phase 1 intent.
                    // But if they picked multiple folders...
                    // Let's just pick the first one or warn?
                    // Let's call for specific first source or warn?
                    // Better: Update Engine to accept [URL].
                    // Logic update: Engine's runPhase2 now expects a directory.
                    // Let's safeguard: We will map sources to finding libraries in them.

                    // Hack for this snippet: Just fail if multiple or take first.
                    // Or better, let's just pass sources[0] as root if it's directory.
                    // FIX: User workflow expects Phase 2 to process the "Destination" of Phase 1 (where libs were moved).
                    // So we use 'd' (destination) as the SOURCE for Phase 2.
                    // And we auto-generate a new Output path for the extraction.

                    let extractionDest = d.deletingLastPathComponent().appendingPathComponent(
                        d.lastPathComponent + "_extracted")

                    // Create extraction destination if needed
                    try? FileManager.default.createDirectory(
                        at: extractionDest, withIntermediateDirectories: true)

                    print(
                        "UI: invoking runPhase2 with source: \(d.path) (Logic Swapped) destination: \(extractionDest.path)"
                    )
                    engine.log(
                        "UI Request: Phase 2 with Source (From UI Dest)=\(d.path), Target=\(extractionDest.path)"
                    )
                    engine.runPhase2(sourceDir: d, destinationRoot: extractionDest)
                }) {
                    VStack {
                        Text("Phase 2")
                            .font(.headline)
                        Text("Extract Originals")
                    }
                    .frame(width: 150, height: 50)
                }
                .disabled(sources.isEmpty || destination == nil || engine.isRunning)
            }

            // Status & Logs
            VStack(alignment: .leading) {
                HStack {
                    Text("Status: \(engine.progressMessage)")
                        .bold()
                    Spacer()
                    if engine.isRunning {
                        Button("Cancel") { engine.stop() }
                    }
                }

                ScrollView {
                    LazyVStack(alignment: .leading) {
                        ForEach(engine.logs, id: \.self) { log in
                            Text(log)
                                .font(.caption)
                                .lineLimit(1)
                        }
                    }
                }
                .background(Color.black.opacity(0.8))
                .cornerRadius(4)
            }
            .padding()
            .frame(height: 150)

            Text("Build: 2026-01-16 21:50")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.bottom, 5)
        }
        .padding()
    }

    // MARK: - Helpers
    func openFilePanel(
        multiple: Bool, directoriesOnly: Bool = false, completion: @escaping ([URL]) -> Void
    ) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = !directoriesOnly
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = multiple
        panel.canCreateDirectories = true
        panel.begin { response in
            if response == .OK {
                completion(panel.urls)
            }
        }
    }

    func loadFileURLs(from providers: [NSItemProvider], completion: @escaping ([URL]) -> Void) {
        let group = DispatchGroup()
        var urls: [URL] = []

        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                group.enter()
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) {
                    (item, error) in
                    if let data = item as? Data,
                        let url = URL(dataRepresentation: data, relativeTo: nil)
                    {
                        DispatchQueue.main.async { urls.append(url) }
                    } else if let url = item as? URL {
                        DispatchQueue.main.async { urls.append(url) }
                    }
                    group.leave()
                }
            }
        }

        group.notify(queue: .main) {
            completion(urls)
        }
    }
}
