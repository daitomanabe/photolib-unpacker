import SwiftUI
import UniformTypeIdentifiers

@main
struct PhotoLibraryUnpackerApp: App {
    @StateObject private var engine = UnpackerEngine()

    var body: some Scene {
        WindowGroup {
            ContentView(engine: engine)
                .frame(minWidth: 850, minHeight: 800)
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

    // Extensions selection
    @State private var selectedImages: Set<String> = Set(UnpackerEngine.imageExtensions)
    @State private var selectedVideos: Set<String> = Set(UnpackerEngine.videoExtensions)

    var body: some View {
        ZStack {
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
                        .frame(height: 100)
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.gray.opacity(0.3)))
                        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                            loadFileURLs(from: providers) { urls in
                                Task {
                                    for url in urls {
                                        let _ = await engine.checkAccess(url: url)
                                        sources.append(url)
                                    }
                                    sources = Array(Set(sources))
                                }
                            }
                            return true
                        }

                        VStack {
                            Button("Add...") {
                                openFilePanel(
                                    multiple: true,
                                    message: "推奨: 外付けドライブの場合は、そのボリューム（ドライブ）自体を選択するとアクセス許可が一度で済みます。"
                                ) { urls in
                                    Task {
                                        for url in urls {
                                            let _ = await engine.checkAccess(url: url)
                                            sources.append(url)
                                        }
                                        sources = Array(Set(sources))
                                    }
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
                                    Task {
                                        let ok = await engine.checkAccess(url: first)
                                        if ok { destination = first }
                                    }
                                }
                            }
                            return true
                        }

                        Button("Select...") {
                            openFilePanel(
                                multiple: false, directoriesOnly: true,
                                message: "出力先を選択してください。外付けドライブの場合はドライブ全体を選択しておくとスムーズです。"
                            ) { urls in
                                if let first = urls.first {
                                    Task {
                                        let ok = await engine.checkAccess(url: first)
                                        if ok { destination = first }
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal)

                Divider()

                // Extensions selection (Phase 3 only)
                VStack(alignment: .leading, spacing: 10) {
                    Text("3. Phase 3 Options: Extensions to Rescue")
                        .font(.headline)

                    HStack(alignment: .top, spacing: 30) {
                        VStack(alignment: .leading) {
                            Text("Images").font(.subheadline).bold()
                            LazyVGrid(
                                columns: [GridItem(.adaptive(minimum: 70))], alignment: .leading
                            ) {
                                ForEach(UnpackerEngine.imageExtensions, id: \.self) { ext in
                                    Toggle(
                                        ext.uppercased(),
                                        isOn: Binding(
                                            get: { selectedImages.contains(ext) },
                                            set: {
                                                if $0 {
                                                    selectedImages.insert(ext)
                                                } else {
                                                    selectedImages.remove(ext)
                                                }
                                            }
                                        )
                                    )
                                    .toggleStyle(.checkbox)
                                }
                            }
                        }

                        Divider()

                        VStack(alignment: .leading) {
                            Text("Videos").font(.subheadline).bold()
                            LazyVGrid(
                                columns: [GridItem(.adaptive(minimum: 70))], alignment: .leading
                            ) {
                                ForEach(UnpackerEngine.videoExtensions, id: \.self) { ext in
                                    Toggle(
                                        ext.uppercased(),
                                        isOn: Binding(
                                            get: { selectedVideos.contains(ext) },
                                            set: {
                                                if $0 {
                                                    selectedVideos.insert(ext)
                                                } else {
                                                    selectedVideos.remove(ext)
                                                }
                                            }
                                        )
                                    )
                                    .toggleStyle(.checkbox)
                                }
                            }
                        }
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.gray.opacity(0.05)))
                }
                .padding(.horizontal)

                Divider()

                // Filters
                VStack(alignment: .leading, spacing: 10) {
                    Text("4. Filters (Global)")
                        .font(.headline)

                    HStack {
                        Text("Minimum File Size: \(Int(engine.minFileSizeKB)) KB")
                            .frame(width: 180, alignment: .leading)

                        Slider(value: $engine.minFileSizeKB, in: 0...10240, step: 100) {
                            Text("Min Size")
                        } minimumValueLabel: {
                            Text("0 KB")
                        } maximumValueLabel: {
                            Text("10 MB")
                        }
                    }
                    Text("これより小さいファイルは移動・抽出されません（サムネイルなどを除外）。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal)

                // Mode Toggle
                HStack {
                    Toggle("Auto-run Phase 2 after Phase 1", isOn: $autoRunPhase2)
                        .toggleStyle(.checkbox)
                    Spacer()
                }
                .padding(.horizontal)

                // Actions
                HStack(spacing: 20) {
                    Button(action: {
                        guard let d = destination else { return }
                        if autoRunPhase2 {
                            engine.runCombined(sources: sources, destination: d)
                        } else {
                            engine.runPhase1(sources: sources, destination: d)
                        }
                    }) {
                        VStack {
                            Text(autoRunPhase2 ? "PHASES 1+2" : "Phase 1")
                            Text(autoRunPhase2 ? "Consolidate & Extract" : "Consolidate Libs").font(
                                .caption)
                        }
                        .frame(width: 160, height: 50)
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
                            Text("Extract Originals").font(.caption)
                        }
                        .frame(width: 160, height: 50)
                    }
                    .disabled(sources.isEmpty || destination == nil || engine.isRunning)

                    Button(action: {
                        guard let d = destination, !sources.isEmpty else { return }
                        let allSelected = selectedImages.union(selectedVideos)
                        engine.runPhase3(
                            sources: sources, destinationRoot: d, extensions: allSelected)
                    }) {
                        VStack {
                            Text("Phase 3")
                            Text("Loose Media Rescue").font(.caption)
                        }
                        .frame(width: 160, height: 50)
                    }
                    .disabled(
                        sources.isEmpty || destination == nil || engine.isRunning
                            || (selectedImages.isEmpty && selectedVideos.isEmpty))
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

                Text("Build: 2026-01-17 18:00 (v1.6)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 5)
            }
            .padding()
            .blur(radius: engine.permissionNeededURL != nil ? 5 : 0)
            .disabled(engine.permissionNeededURL != nil)

            // Permission Overlay
            if let targetURL = engine.permissionNeededURL {
                Color.black.opacity(0.4)
                    .ignoresSafeArea()

                VStack(spacing: 20) {
                    Image(systemName: "lock.shield")
                        .font(.system(size: 50))
                        .foregroundStyle(.orange)

                    Text("Permission Required")
                        .font(.headline)

                    Text("The app needs permission to access:")
                        .font(.subheadline)

                    Text(targetURL.path)
                        .font(.system(.caption, design: .monospaced))
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 4).fill(Color.gray.opacity(0.2)))
                        .multilineTextAlignment(.center)

                    Text("推奨: 下のボタンからこのフォルダ（またはこのフォルダが含まれるボリューム自体）を選択してください。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)

                    HStack(spacing: 20) {
                        Button("Grant Access") {
                            let panel = NSOpenPanel()
                            panel.directoryURL = targetURL
                            panel.canChooseFiles = false
                            panel.canChooseDirectories = true
                            panel.allowsMultipleSelection = false
                            panel.message =
                                "アクセス許可のため、この場所を選択してください: \(targetURL.lastPathComponent)"

                            panel.begin { response in
                                if response == .OK {
                                    engine.grantPermission()
                                }
                            }
                        }
                        .keyboardShortcut(.defaultAction)

                        Button("Skip File") {
                            engine.skipPermission()
                        }
                        .buttonStyle(.borderless)
                    }
                }
                .padding(30)
                .frame(width: 450)
                .background(
                    RoundedRectangle(cornerRadius: 12).fill(Color(NSColor.windowBackgroundColor))
                )
                .shadow(radius: 20)
            }
        }
    }

    // MARK: - Helpers
    func openFilePanel(
        multiple: Bool, directoriesOnly: Bool = false, message: String? = nil,
        completion: @escaping ([URL]) -> Void
    ) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = !directoriesOnly
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = multiple
        panel.canCreateDirectories = true
        if let msg = message { panel.message = msg }
        panel.begin { response in
            if response == .OK { completion(panel.urls) }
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
        group.notify(queue: .main) { completion(urls) }
    }
}
