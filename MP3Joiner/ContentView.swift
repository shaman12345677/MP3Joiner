import SwiftUI
import AVFoundation
import Foundation
import UniformTypeIdentifiers

struct CustomButtonStyle: ButtonStyle {
    let isDisabled: Bool
    let backgroundColor: Color?
    let foregroundColor: Color?
    
    init(isDisabled: Bool, backgroundColor: Color? = nil, foregroundColor: Color? = nil) {
        self.isDisabled = isDisabled
        self.backgroundColor = backgroundColor
        self.foregroundColor = foregroundColor
    }
    
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(
                backgroundColor ?? (isDisabled ? 
                Color.gray.opacity(0.3) : 
                Color.accentColor)
            )
            .foregroundColor(
                foregroundColor ?? (isDisabled ? 
                Color.black : 
                Color.white)
            )
            .cornerRadius(8)
            .scaleEffect(configuration.isPressed ? 0.95 : 1.0)
            .animation(.easeInOut(duration: 0.1), value: configuration.isPressed)
    }
}

struct FileItemView: View {
    let file: URL
    let index: Int
    let isDragging: Bool
    let isDropTarget: Bool
    let isSelected: Bool
    let onRemove: () -> Void
    let onSelect: () -> Void
    
    var body: some View {
        HStack(spacing: 12) {
            // File icon
            Image(systemName: "music.note")
                .font(.system(size: 16))
                .foregroundColor(.blue)
                .frame(width: 20)
            
            // File info
            Text(file.lastPathComponent)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.black)
                .lineLimit(1)
            
            Spacer()
            
            // Order number
            Text("\(index + 1)")
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(.gray)
                .frame(width: 20)
            
            // Remove button
            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundColor(.red)
                    .font(.system(size: 16))
            }
            .buttonStyle(PlainButtonStyle())
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            Group {
                if isSelected {
                    Color.blue.opacity(0.3)
                } else if isDragging {
                    Color.blue.opacity(0.2)
                } else {
                    Color.gray.opacity(0.05)
                }
            }
        )
        .cornerRadius(6)
        .scaleEffect(isDragging ? 1.05 : 1.0)
        .opacity(isDragging ? 0.7 : 1.0)
        .animation(.easeInOut(duration: 0.2), value: isDragging)
        .animation(.easeInOut(duration: 0.2), value: isDropTarget)
        .animation(.easeInOut(duration: 0.2), value: isSelected)
        .onTapGesture {
            onSelect()
        }
    }
}

struct FileListView: View {
    @Binding var selectedFiles: [URL]
    @Binding var bookmarkedFiles: [URL]
    @Binding var isDragOver: Bool
    @Binding var showOpenFileButton: Bool
    @Binding var outputPath: String
    @State private var selectedFileIndex: Int? = nil
    
    let onRemoveFile: (Int) -> Void
    let onSelectFiles: () -> Void
    let onSortFiles: () -> Void
    let onDropFiles: ([URL]) -> Void
    let onSelectOutputPath: () -> Void
    
    private func moveSelectedFileUp() {
        guard let index = selectedFileIndex, index > 0 else { return }
        let file = selectedFiles[index]
        let bookmark = bookmarkedFiles[index]
        
        selectedFiles.remove(at: index)
        bookmarkedFiles.remove(at: index)
        
        selectedFiles.insert(file, at: index - 1)
        bookmarkedFiles.insert(bookmark, at: index - 1)
        
        // Update selected index
        selectedFileIndex = index - 1
    }
    
    private func moveSelectedFileDown() {
        guard let index = selectedFileIndex, index < selectedFiles.count - 1 else { return }
        let file = selectedFiles[index]
        let bookmark = bookmarkedFiles[index]
        
        selectedFiles.remove(at: index)
        bookmarkedFiles.remove(at: index)
        
        selectedFiles.insert(file, at: index + 1)
        bookmarkedFiles.insert(bookmark, at: index + 1)
        
        // Update selected index
        selectedFileIndex = index + 1
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Text("Seznam souborů")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundColor(.black)
                Spacer()
                Button("Vymazat seznam") {
                    // Stop accessing all bookmarked files
                    for url in bookmarkedFiles {
                        url.stopAccessingSecurityScopedResource()
                    }
                    bookmarkedFiles.removeAll()
                    selectedFiles.removeAll()
                    showOpenFileButton = false
                }
                .buttonStyle(CustomButtonStyle(isDisabled: false, backgroundColor: Color.red.opacity(0.1), foregroundColor: .red))
            }
            
            VStack(spacing: 15) {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(Array(selectedFiles.enumerated()), id: \.offset) { index, file in
                            FileItemView(
                                file: file,
                                index: index,
                                isDragging: false,
                                isDropTarget: false,
                                isSelected: selectedFileIndex == index,
                                onRemove: { onRemoveFile(index) },
                                onSelect: { selectedFileIndex = index }
                            )
                        }
                    }
                }
                .frame(maxHeight: 300)
                
            }
            
            HStack(spacing: 10) {
                Button("Přidat další") {
                    onSelectFiles()
                }
                .buttonStyle(CustomButtonStyle(isDisabled: false))
                
                Button("Seřadit A-Z") {
                    onSortFiles()
                }
                .buttonStyle(CustomButtonStyle(isDisabled: false))
                
                // Arrow controls - always visible
                Button(action: moveSelectedFileUp) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 16))
                        .foregroundColor(.white)
                        .padding(8)
                        .background(Color.blue)
                        .cornerRadius(6)
                }
                .buttonStyle(PlainButtonStyle())
                .disabled(selectedFileIndex == nil || selectedFileIndex == 0)
                .opacity((selectedFileIndex == nil || selectedFileIndex == 0) ? 0.5 : 1.0)
                
                Button(action: moveSelectedFileDown) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 16))
                        .foregroundColor(.white)
                        .padding(8)
                        .background(Color.blue)
                        .cornerRadius(6)
                }
                .buttonStyle(PlainButtonStyle())
                .disabled(selectedFileIndex == nil || selectedFileIndex == selectedFiles.count - 1)
                .opacity((selectedFileIndex == nil || selectedFileIndex == selectedFiles.count - 1) ? 0.5 : 1.0)
                
                // Output path in same row
                Text("Výstupní:")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.black)
                
                Text(outputPath.isEmpty ? "vyberte výstupní soubor" : URL(fileURLWithPath: outputPath).lastPathComponent)
                    .font(.system(size: 12))
                    .foregroundColor(outputPath.isEmpty ? .gray : .black)
                    .lineLimit(1)
                    .frame(maxWidth: 400, alignment: .leading)
                    .help(outputPath)
                
                Button(action: onSelectOutputPath) {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 12))
                        .foregroundColor(.white)
                        .padding(6)
                        .background(Color.blue)
                        .cornerRadius(4)
                }
                .buttonStyle(PlainButtonStyle())
                .help("Vybrat výstupní soubor")
                
                Spacer()
            }
        }
    }
}

struct ContentView: View {
    @State private var selectedFiles: [URL] = []
    @State private var outputPath: String = {
        let documentsPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.path ?? ""
        return documentsPath + "/spojene_mp3.mp3"
    }()
    @State private var outputAccessURL: URL?
    @State private var isProcessing = false
    @State private var progress: Double = 0.0
    @State private var progressText = "Připravuji..."
    @State private var showOpenFileButton = false
    @State private var outputFileURL: URL?
    @State private var bookmarkedFiles: [URL] = []
    @State private var isDragOver = false
    
    var body: some View {
        VStack(spacing: 0) {
            // Header
            VStack(spacing: 10) {
                HStack {
                    Text("🎵")
                        .font(.system(size: 40))
                    Text("MP3 Joiner")
                        .font(.system(size: 40, weight: .bold))
                        .foregroundColor(.white)
                }
                Text("Spojte MP3 soubory pomocí ffmpeg")
                    .font(.system(size: 18))
                    .foregroundColor(.white.opacity(0.9))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 30)
            .background(
                LinearGradient(
                    gradient: Gradient(colors: [Color(red: 0.4, green: 0.49, blue: 0.92), Color(red: 0.46, green: 0.29, blue: 0.64)]),
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            
            // Main Content
            VStack(spacing: 30) {
                // File Input Section
                VStack(spacing: 20) {
                    if selectedFiles.isEmpty {
                        Button(action: selectFiles) {
                            VStack(spacing: 20) {
                                Text("📁")
                                    .font(.system(size: 60))
                                Text("Přetáhněte MP3 soubory sem")
                                    .font(.system(size: 24, weight: .medium))
                                    .foregroundColor(.black)
                            }
                            .frame(maxWidth: .infinity, minHeight: 200)
                            .background(isDragOver ? Color.blue.opacity(0.1) : Color.gray.opacity(0.05))
                            .cornerRadius(15)
                            .overlay(
                                RoundedRectangle(cornerRadius: 15)
                                    .stroke(isDragOver ? Color.blue : Color.gray.opacity(0.3), style: StrokeStyle(lineWidth: 3, dash: [10]))
                            )
                        }
                        .buttonStyle(PlainButtonStyle())
                        .dropDestination(for: URL.self) { urls, location in
                            print("Drop received: \(urls.count) files")
                            handleFileDrop(urls)
                            return true
                        } isTargeted: { isTargeted in
                            isDragOver = isTargeted
                        }
                    } else {
                        FileListView(
                            selectedFiles: $selectedFiles,
                            bookmarkedFiles: $bookmarkedFiles,
                            isDragOver: $isDragOver,
                            showOpenFileButton: $showOpenFileButton,
                            outputPath: $outputPath,
                            onRemoveFile: removeFile,
                            onSelectFiles: selectFiles,
                            onSortFiles: sortFilesAlphabetically,
                            onDropFiles: handleFileDrop,
                            onSelectOutputPath: selectOutputPath
                        )
                    }
                }
            
                
                // Action Section
                HStack(spacing: 20) {
                    Button("🔗 Spojit (kopírovat)") {
                        joinFiles(useCopy: true)
                    }
                    .buttonStyle(CustomButtonStyle(isDisabled: selectedFiles.isEmpty || outputPath.isEmpty || isProcessing))
                    .controlSize(.large)
                    .disabled(selectedFiles.isEmpty || outputPath.isEmpty || isProcessing)
                    
                    Button("🔄 Spojit a překódovat (128k)") {
                        joinFiles(useCopy: false)
                    }
                    .buttonStyle(CustomButtonStyle(isDisabled: selectedFiles.isEmpty || outputPath.isEmpty || isProcessing))
                    .controlSize(.large)
                    .disabled(selectedFiles.isEmpty || outputPath.isEmpty || isProcessing)
                }
                
                // Progress Section
                if isProcessing || showOpenFileButton {
                    VStack(spacing: 20) {
                        VStack(spacing: 10) {
                            ProgressView(value: progress, total: 100)
                                .progressViewStyle(LinearProgressViewStyle())
                                .frame(height: 20)
                            
                            Text(progressText)
                                .font(.system(size: 16, weight: .medium))
                                .foregroundColor(.black)
                        }
                        
                        if showOpenFileButton {
                            Button("Otevřít soubor") {
                                openOutputFile()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                            .foregroundColor(.white)
                        }
                    }
                }
            }
            .padding(30)
            .background(Color.white)
            .cornerRadius(20)
            .shadow(color: .black.opacity(0.1), radius: 20, x: 0, y: 10)
        }
        .frame(width: 900)
        .frame(minHeight: 700)
        .background(
            LinearGradient(
                gradient: Gradient(colors: [Color(red: 0.4, green: 0.49, blue: 0.92), Color(red: 0.46, green: 0.29, blue: 0.64)]),
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .overlay(
            VStack {
                Spacer()
                HStack {
                    Spacer()
                    Text("Copyright © 2025 Tomáš Samek. All rights reserved.")
                        .font(.system(size: 10))
                        .foregroundColor(.white.opacity(0.8))
                        .padding(.bottom, 10)
                        .padding(.trailing, 20)
                    Spacer()
                }
            }
        )
        .onAppear {
            // Check for updates in background when app starts
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                print("Background update check...")
            }
        }
    }
    
    private func selectFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.mp3]
        
        if panel.runModal() == .OK {
            let accepted = panel.urls.filter(isSafeAudioInput)
            for url in accepted {
                _ = url.startAccessingSecurityScopedResource()
                bookmarkedFiles.append(url)
            }
            selectedFiles.append(contentsOf: accepted)
            if accepted.count < panel.urls.count {
                progressText = "Přidány jen soubory .mp3 (\(accepted.count) z \(panel.urls.count))."
            }
        }
    }
    
    private func selectOutputPath() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mp3]
        panel.nameFieldStringValue = "spojene_mp3.mp3"
        
        if panel.runModal() == .OK, let url = panel.url {
            outputAccessURL?.stopAccessingSecurityScopedResource()
            _ = url.startAccessingSecurityScopedResource()
            outputAccessURL = url
            outputPath = url.path
        }
    }
    
    private func removeFile(at index: Int) {
        if index < bookmarkedFiles.count {
            bookmarkedFiles[index].stopAccessingSecurityScopedResource()
            bookmarkedFiles.remove(at: index)
        }
        selectedFiles.remove(at: index)
    }
    
    private func handleFileDrop(_ urls: [URL]) {
        for url in urls {
            guard isSafeAudioInput(url), !selectedFiles.contains(url) else { continue }
            DispatchQueue.main.async {
                _ = url.startAccessingSecurityScopedResource()
                bookmarkedFiles.append(url)
                selectedFiles.append(url)
                print("Added file: \(url.lastPathComponent)")
            }
        }
    }

    private func isSafeAudioInput(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        let forbidden = CharacterSet.newlines.union(.controlCharacters)
        guard url.pathExtension.lowercased() == "mp3" else { return false }
        guard name.rangeOfCharacter(from: forbidden) == nil else { return false }
        guard !url.path.contains("\0") else { return false }
        return true
    }

    private func isSafeOutputPath(_ path: String) -> Bool {
        let forbidden = CharacterSet.newlines.union(.controlCharacters)
        guard !path.isEmpty, path.rangeOfCharacter(from: forbidden) == nil else { return false }
        let url = URL(fileURLWithPath: path)
        return url.pathExtension.lowercased() == "mp3"
    }
    
    
    private func joinFiles(useCopy: Bool) {
        guard !selectedFiles.isEmpty, isSafeOutputPath(outputPath) else { return }
        guard selectedFiles.allSatisfy(isSafeAudioInput) else {
            progressText = "Neplatný vstupní soubor (název obsahuje zakázané znaky)."
            return
        }
        
        isProcessing = true
        progress = 0.0
        progressText = "Připravuji..."
        showOpenFileButton = false
        
        // Check if ffmpeg is available
        guard checkFFmpeg() else {
            isProcessing = false
            progressText = "ffmpeg není nainstalován!"
            return
        }
        
        // Copy inputs into a controlled temp dir and use concat -safe 1 (relative paths only).
        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mp3joiner-work-\(UUID().uuidString)", isDirectory: true)
        let listFile = workDir.appendingPathComponent("mp3list.txt")
        
        do {
            try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
            var relativeNames: [String] = []
            for (index, file) in selectedFiles.enumerated() {
                let name = String(format: "input_%04d.mp3", index)
                let dest = workDir.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: dest.path) {
                    try FileManager.default.removeItem(at: dest)
                }
                try FileManager.default.copyItem(at: file, to: dest)
                relativeNames.append(name)
            }
            let fileList = relativeNames.map { "file '\($0)'" }.joined(separator: "\n")
            try fileList.write(to: listFile, atomically: true, encoding: .utf8)
            print("Created file list at: \(listFile.path)")
        } catch {
            isProcessing = false
            progressText = "Chyba při přípravě souborů: \(error.localizedDescription)"
            print("Error creating file list: \(error)")
            try? FileManager.default.removeItem(at: workDir)
            return
        }
        
        // Build ffmpeg command (-safe 1: only relative paths from the list file directory)
        var arguments = ["-v", "info", "-f", "concat", "-safe", "1", "-i", listFile.path]
        
        if useCopy {
            arguments.append(contentsOf: ["-c", "copy"])
        } else {
            arguments.append(contentsOf: ["-c:a", "libmp3lame", "-b:a", "128k"])
        }
        
        let resolvedOutput = outputAccessURL?.path ?? outputPath
        arguments.append(contentsOf: ["-y", resolvedOutput])
        
        // Run ffmpeg
        let process = Process()
        
        // Find ffmpeg path
        let ffmpegPath = findFFmpegPath()
        guard let ffmpegURL = ffmpegPath else {
            isProcessing = false
            progressText = "ffmpeg nenalezen!"
            print("FFmpeg not found in any of the expected paths")
            try? FileManager.default.removeItem(at: workDir)
            return
        }
        
        print("Using ffmpeg at: \(ffmpegURL.path)")
        print("FFmpeg command: \(ffmpegURL.path) \(arguments.joined(separator: " "))")
        
        process.executableURL = ffmpegURL
        process.arguments = arguments
        process.currentDirectoryURL = workDir
        
        let pipe = Pipe()
        process.standardError = pipe
        process.standardOutput = pipe
        
        // Read output in real-time
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if !data.isEmpty {
                let output = String(data: data, encoding: .utf8) ?? ""
                print("FFmpeg output: \(output)", terminator: "")
            }
        }
        
        process.terminationHandler = { process in
            DispatchQueue.main.async {
                try? FileManager.default.removeItem(at: workDir)
                pipe.fileHandleForReading.readabilityHandler = nil
                
                print("FFmpeg process terminated with status: \(process.terminationStatus)")
                
                if process.terminationStatus == 0 {
                    self.isProcessing = false
                    self.progress = 100.0
                    self.progressText = "Dokončeno!"
                    self.showOpenFileButton = true
                    self.outputFileURL = self.outputAccessURL ?? URL(fileURLWithPath: self.outputPath)
                } else {
                    self.isProcessing = false
                    self.progressText = "Chyba při spojování souborů (kód: \(process.terminationStatus))"
                }
            }
        }
        
        do {
            print("Starting ffmpeg process...")
            try process.run()
            print("FFmpeg process started successfully")
            
            // Add timeout
            DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
                if process.isRunning {
                    print("\nFFmpeg timeout - terminating process")
                    process.terminate()
                    self.isProcessing = false
                    self.progressText = "Timeout - proces byl ukončen"
                }
            }
            
            // Monitor progress
            _ = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { timer in
                if !process.isRunning {
                    timer.invalidate()
                    return
                }
                
                // Simple progress simulation
                if self.progress < 90 {
                    self.progress += 2.0
                    self.progressText = "Zpracovávám... \(Int(self.progress))%"
                }
            }
        } catch {
            isProcessing = false
            progressText = "Chyba při spouštění ffmpeg: \(error.localizedDescription)"
            print("Error starting ffmpeg: \(error)")
            try? FileManager.default.removeItem(at: workDir)
        }
    }
    
    private func checkFFmpeg() -> Bool {
        return findFFmpegPath() != nil
    }
    
    private func findFFmpegPath() -> URL? {
        // Only allowlisted paths (must match entitlements temporary-exception).
        let possiblePaths = [
            "/opt/homebrew/bin/ffmpeg",
            "/usr/local/bin/ffmpeg",
            "/usr/bin/ffmpeg"
        ]
        
        for path in possiblePaths {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue {
                print("Found ffmpeg at: \(path)")
                return URL(fileURLWithPath: path)
            }
        }
        
        print("FFmpeg not found in allowlisted paths")
        return nil
    }
    
    private func openOutputFile() {
        if let url = outputFileURL {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }
    
    private func sortFilesAlphabetically() {
        let sortedPairs = zip(selectedFiles, bookmarkedFiles).enumerated().sorted {
            $0.element.0.lastPathComponent < $1.element.0.lastPathComponent
        }
        
        var newSelectedFiles: [URL] = []
        var newBookmarkedFiles: [URL] = []
        
        for (_, pair) in sortedPairs {
            newSelectedFiles.append(pair.0)
            newBookmarkedFiles.append(pair.1)
        }
        
        selectedFiles = newSelectedFiles
        bookmarkedFiles = newBookmarkedFiles
    }
}

#Preview {
    ContentView()
}