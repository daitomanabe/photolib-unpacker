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
    @State private var autoRunPhase2 = false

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

            // Mode Toggle
            HStack {
                Toggle("Auto-run Phase 2 (Extraction) after Phase 1", isOn: $autoRunPhase2)
                    .toggleStyle(.checkbox)
                Spacer()
            }
            .padding(.horizontal)

            // Actions
            HStack(spacing: 40) {
                Button(action: {
                    guard let d = destination else { return }
                    if autoRunPhase2 {
                        engine.runCombined(sources: sources, destination: d)
                    } else {
                        engine.runPhase1(sources: sources, destination: d)
                    }
                }) {
                    VStack {
                        Text(autoRunPhase2 ? "Full Process" : "Phase 1")
                            .font(.headline)
                        Text(autoRunPhase2 ? "Move & Extract" : "Move Libraries")
                            .font(.caption)
                    }
                    .frame(width: 150, height: 50)
                }
                .disabled(sources.isEmpty || destination == nil || engine.isRunning)

                Button(action: {
                    guard let d = destination else { return }
                    let extractionDest = d.deletingLastPathComponent().appendingPathComponent(
                        d.lastPathComponent + "_extracted")

                    try? FileManager.default.createDirectory(
                        at: extractionDest, withIntermediateDirectories: true)

                    engine.runPhase2(sourceDir: d, destinationRoot: extractionDest)
                }) {
                    VStack {
                        Text("Phase 2 Only")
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

            Text("Build: 2026-01-17 11:08")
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
