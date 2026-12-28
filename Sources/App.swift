import AVFoundation
import QuickLook
import RealityKit
import SwiftUI

@main
struct ScannerApp: App {
    var body: some SwiftUI.Scene { WindowGroup { ContentView() } }
}

struct ContentView: View {
    @State private var session: ObjectCaptureSession?
    @State private var folder: URL?
    @State private var model: URL?
    @State private var stl: URL?
    @State private var resized: URL?
    @State private var cleaned: URL?
    @State private var smoothing = Smoothing.light
    @State private var trimBottom = 0.0
    @State private var record: ScanRecord?
    @State private var checks: [PrintCheck] = []
    @State private var look = LookDirection()
    @AppStorage("canTurnOver") private var canTurnOver = true
    @State private var modelLength: Double?
    @State private var realLength: Double?
    @State private var storage = ""
    @State private var allPhotos = 0 // bytes, in every scan
    @State private var status = ""
    @State private var building = false
    @State private var reviewing = false
    @State private var preview: URL?
    @State private var confirmDelete = false
    @State private var torchOn = false
    @State private var torchLevel: Float = 0.3 // starts dim, to limit glare
    @AppStorage("highSensitivity") private var highSensitivity = true
    @FocusState private var typing: Bool

    private let cacheNames = ["Checkpoints", "Checkpoints-high", "Checkpoints-normal"]

    var body: some View {
        if !ObjectCaptureSession.isSupported {
            Text("This app needs an iPhone or iPad with LiDAR.").padding()
        } else if let session {
            capture(session)
        } else {
            home
        }
    }

    private var hasPhotos: Bool {
        guard let folder else { return false }
        let images = folder.appending(path: "Images").path
        return !((try? FileManager.default.contentsOfDirectory(atPath: images)) ?? []).isEmpty
    }

    private var home: some View {
        ScrollView {
            VStack(spacing: 20) {
                Button("New scan", action: start)
                    .buttonStyle(.borderedProminent)
                    .disabled(building)
                Toggle("Object can be laid on its side", isOn: $canTurnOver)
                    .disabled(building)
                Text(status).multilineTextAlignment(.center)
                if !checks.isEmpty { checkResults }
                if let model {
                    Text("Showing \(model.lastPathComponent)").font(.footnote)
                    Button("View model (3D or AR)") { preview = model }
                    ShareLink("Share model (USDZ)", item: model)
                }
                if let stl { ShareLink("Share for 3D printing (STL, mm)", item: stl) }
                if model != nil { resizeControls }
                if model != nil { cleanupControls }
                if hasPhotos {
                    Toggle("High feature sensitivity (slower)", isOn: $highSensitivity)
                        .disabled(building)
                    Button("Rebuild model from photos", action: build)
                        .disabled(building)
                }
                if allPhotos > 0 {
                    Button("Delete photos", role: .destructive) { confirmDelete = true }
                        .disabled(building)
                }
                if let file = folder?.appending(path: "log.txt"),
                   FileManager.default.fileExists(atPath: file.path) {
                    ShareLink("Share log", item: file)
                }
                Text(storage).font(.footnote)
                Text("Photos and models are also in Files > On My iPhone > Object Scanner.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding()
        }
        .scrollDismissesKeyboard(.interactively)
        .onAppear(perform: loadLastScan)
        .onReceive(memoryWarning) { _ in log("memory warning") }
        .quickLookPreview($preview)
        .confirmationDialog("Delete photos?", isPresented: $confirmDelete, titleVisibility: .visible) {
            if hasPhotos, let folder {
                Button("This scan only", role: .destructive) { deletePhotos(from: [folder]) }
            }
            Button("All scans (\(sizeText(allPhotos)))", role: .destructive) { deletePhotos(from: scans) }
        } message: {
            Text("Finished models stay, but can't be rebuilt. A scan that has no model yet is lost.")
        }
    }

    private var checkResults: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(checks.allSatisfy(\.passed) ? "Enough to print" : "Not yet enough to print").font(.headline)
            ForEach(checks, id: \.self) { check in
                Label(check.text, systemImage: check.passed ? "checkmark.circle" : "exclamationmark.triangle")
                    .foregroundStyle(check.passed ? Color.primary : Color.orange)
                    .accessibilityLabel("\(check.passed ? "Passed" : "Problem"): \(check.text)")
            }
            if record?.canTurnOver == false {
                Label("Underside not scanned, so its shape is a guess", systemImage: "info.circle")
            }
            Text("Checks coverage and holes, not size.").font(.footnote).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func runChecks() {
        checks = []
        guard let model else { return }
        let record = self.record
        Task {
            do {
                let health = try await Task.detached { try readMesh(from: model).welded().health }.value
                guard self.model == model else { return } // another scan was opened meanwhile
                checks = printChecks(record: record, mesh: health)
                log("print check: " + checks.map { ($0.passed ? "ok " : "PROBLEM ") + $0.text }.joined(separator: "; "))
            } catch {
                log("print check failed: \(error)")
            }
        }
    }

    private var resizeControls: some View {
        VStack(spacing: 8) {
            Text("Resize the STL from one length (mm)").font(.headline)
            TextField("Length on the model (height after a build)", value: $modelLength, format: .number)
            TextField("Same length on the real object", value: $realLength, format: .number)
            Button("Make resized STL", action: resize)
                .disabled(building || modelLength == nil || realLength == nil)
            if let resized { ShareLink("Share resized STL", item: resized) }
        }
        .textFieldStyle(.roundedBorder)
        .keyboardType(.decimalPad)
        .focused($typing)
    }

    private var cleanupControls: some View {
        VStack(spacing: 8) {
            Text("Clean up the STL").font(.headline)
            Picker("Smoothing", selection: $smoothing) {
                ForEach(Smoothing.allCases) { Text($0.rawValue.capitalized).tag($0) }
            }
            .pickerStyle(.segmented)
            Stepper("Cut off bottom: \(String(format: "%.1f", trimBottom)) mm",
                    value: $trimBottom, in: 0...30, step: 0.5)
            Button("Make cleaned STL", action: cleanUp)
                .disabled(building || (smoothing == .off && trimBottom == 0))
            if let cleaned {
                Button("View cleaned STL") { preview = cleaned }
                ShareLink("Share cleaned STL", item: cleaned)
            }
            Text("The original STL is kept. Resize lengths, if filled in, are applied too.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func cleanUp() {
        typing = false
        cleaned = nil
        guard let model else { return }
        var factor = 1.0
        if let modelLength, let realLength {
            guard let valid = scaleFactor(model: modelLength, real: realLength) else {
                status = "Check the two resize lengths, or clear the second one."
                return
            }
            factor = valid
        }
        let file = stlURL(for: model, suffix: "-cleaned")
        let (level, cut, scale) = (smoothing, Float(trimBottom), Float(factor))
        building = true
        status = "Cleaning up..."
        Task {
            defer { building = false }
            do {
                let result = try await Task.detached {
                    try writeSTL(from: model, to: file, scale: scale, smoothing: level, trimBottom: cut)
                }.value
                cleaned = file
                status = result.openEdges == 0
                    ? "Cleaned STL ready."
                    : "Cleaned STL ready, but it has holes. Repair it in your slicer."
                log("cleanup: smoothing \(level.rawValue), cut \(cut) mm, open edges \(result.openEdges)")
                updateStorage()
            } catch {
                status = "Cleanup failed: \(error.localizedDescription)"
                log("cleanup failed: \(error)")
            }
        }
    }

    private func resize() {
        typing = false
        resized = nil
        guard let model, let modelLength, let realLength,
              let factor = scaleFactor(model: modelLength, real: realLength) else {
            status = "Check the two lengths. Both must be in mm and no more than 2x apart."
            return
        }
        let file = stlURL(for: model, suffix: "-resized")
        building = true
        Task {
            defer { building = false }
            do {
                try await Task.detached { _ = try writeSTL(from: model, to: file, scale: Float(factor)) }.value
                resized = file
                status = "Resized by \(String(format: "%.1f", (factor - 1) * 100))%."
                updateStorage()
            } catch {
                status = "Resize failed: \(error.localizedDescription)"
                log("resize failed: \(error)")
            }
        }
    }

    private func stlURL(for model: URL, suffix: String = "") -> URL {
        let name = model.deletingPathExtension().lastPathComponent + suffix + ".stl"
        return model.deletingLastPathComponent().appending(path: name)
    }

    /// Newest first.
    private var scans: [URL] {
        ((try? FileManager.default.contentsOfDirectory(atPath: URL.documentsDirectory.path)) ?? [])
            .filter { $0.hasPrefix("scan-") }
            .sorted(by: >)
            .map { URL.documentsDirectory.appending(path: $0) }
    }

    private func remove(_ names: [String], from scan: URL) throws {
        for name in names {
            let url = scan.appending(path: name)
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
        }
    }

    private func deletePhotos(from scans: [URL]) {
        do {
            for scan in scans { try remove(["Images"] + cacheNames, from: scan) }
            status = "Photos deleted."
        } catch {
            status = "Could not delete the photos: \(error.localizedDescription)"
        }
        updateStorage()
    }

    private func bytes(in url: URL) -> Int {
        let key = URLResourceKey.totalFileAllocatedSizeKey
        let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [key])
        var total = 0
        while let file = files?.nextObject() as? URL {
            total += (try? file.resourceValues(forKeys: [key]))?.totalFileAllocatedSize ?? 0
        }
        return total
    }

    private func sizeText(_ count: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file)
    }

    private func updateStorage() {
        let scans = self.scans
        allPhotos = scans.reduce(0) { $0 + bytes(in: $1.appending(path: "Images")) }
        guard let folder else { storage = ""; return }
        let images = bytes(in: folder.appending(path: "Images"))
        let cache = cacheNames.reduce(0) { $0 + bytes(in: folder.appending(path: $1)) }
        storage = "This scan uses \(sizeText(bytes(in: folder))): photos \(sizeText(images)), "
            + "build cache \(sizeText(cache)).\n"
            + "All \(scans.count) scans use \(sizeText(scans.reduce(0) { $0 + bytes(in: $1) }))."
    }

    // Lets a scan be rebuilt after the app was closed or crashed.
    private func loadLastScan() {
        guard folder == nil else { return }
        let files = FileManager.default
        let scans = self.scans
        // The cache only speeds up a build, so it is kept just for a shown scan that has no model yet.
        defer {
            for scan in scans where scan != folder || model != nil { try? remove(cacheNames, from: scan) }
            updateStorage()
        }
        let preferred = highSensitivity ? ["model-high", "model-normal"] : ["model-normal", "model-high"]
        for url in scans {
            folder = url
            model = (preferred + ["model"]).map { url.appending(path: $0 + ".usdz") }
                .first { files.fileExists(atPath: $0.path) }
            if model == nil && !hasPhotos { continue }
            stl = model.map { stlURL(for: $0) }.flatMap { files.fileExists(atPath: $0.path) ? $0 : nil }
            record = (try? Data(contentsOf: url.appending(path: "record.json")))
                .flatMap { try? JSONDecoder().decode(ScanRecord.self, from: $0) }
            runChecks()
            return
        }
        folder = nil
    }

    private func capture(_ session: ObjectCaptureSession) -> some View {
        ZStack(alignment: .bottom) {
            if reviewing {
                ObjectCapturePointCloudView(session: session)
            } else {
                ObjectCaptureView(session: session)
            }
            VStack(spacing: 12) {
                if reviewing {
                    Button("Back to camera") {
                        reviewing = false
                        session.resume()
                    }
                } else {
                    let messages = session.feedback.compactMap(hint).sorted() + [status]
                    ForEach(messages.filter { !$0.isEmpty }, id: \.self) {
                        Text($0).padding(8).background(.regularMaterial, in: Capsule())
                    }
                    switch session.state {
                    case .ready:
                        Button("Find object") {
                            status = session.startDetecting() ? "" : "No object found. Aim at it and try again."
                        }
                    case .detecting:
                        Button("Start capture") { session.startCapturing() }
                    case .capturing:
                        Text("\(session.numberOfShotsTaken) of \(session.maximumNumberOfInputImages) photos")
                            .padding(8)
                            .background(.regularMaterial, in: Capsule())
                        if session.userCompletedScanPass || circleDone {
                            Button("Check coverage") {
                                setTorch(false)
                                session.pause()
                                reviewing = true
                            }
                            if let record, record.canTurnOver, let next = record.next {
                                Button("Object is now \(next.title)") {
                                    self.record?.advance()
                                    session.beginNewScanPassAfterFlip()
                                }
                            }
                            Button("Another pass") {
                                // Lying circles start with the button above; only the height changes here.
                                if circleDone && record?.canTurnOver == false { record?.advance() }
                                session.beginNewScanPass()
                            }
                        }
                        Button("Finish") {
                            log("finish: torch \(torchOn ? String(torchLevel) : "off")")
                            session.finish()
                        }
                    default:
                        ProgressView()
                    }
                    Button(torchOn ? "Light off" : "Light on") { setTorch(!torchOn) }
                    Button("Cancel", role: .destructive) {
                        log("cancelled by user, photos \(session.numberOfShotsTaken)")
                        session.cancel()
                        endCapture()
                    }
                }
            }
            .buttonStyle(.borderedProminent)
            .padding()
        }
        // At the top, clear of the capture dial and the light slider.
        .overlay(alignment: .top) {
            if case .capturing = session.state, !reviewing {
                TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                    Text(guidance)
                        .font(.callout)
                        .multilineTextAlignment(.center)
                        .padding(8)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
                .padding(.horizontal, 56)
            }
        }
        // Vertical, at the top right, so it stays clear of the capture dial.
        .overlay(alignment: .topTrailing) {
            if torchOn && !reviewing {
                Slider(value: $torchLevel, in: 0.1...1) { Text("Light brightness") }
                    .frame(width: 220)
                    .rotationEffect(.degrees(-90))
                    .frame(width: 44, height: 240)
                    .background(.regularMaterial, in: Capsule())
                    .onChange(of: torchLevel) { setTorch(true) }
                    .padding(.top, 60)
                    .padding(.trailing, 4)
            }
        }
        .onAppear { look.start() }
        .onDisappear {
            setTorch(false)
            look.stop()
        }
        .onChange(of: session.numberOfShotsTaken) { old, new in
            // The counter may restart after the object is turned.
            record?.photos += new >= old ? new - old : new
            if let place = look.now { record?.addPicture(azimuth: place.azimuth, elevation: place.elevation) }
        }
        .onReceive(memoryWarning) { _ in log("memory warning") }
        .onChange(of: session.feedback) {
            log("warnings: \(session.feedback.compactMap(hint).sorted().joined(separator: ", "))")
        }
        .onChange(of: session.userCompletedScanPass) {
            log("pass complete: \(session.userCompletedScanPass), photos \(session.numberOfShotsTaken)")
        }
        .task {
            for await state in session.stateUpdates {
                log("capture state: \(state), photos \(session.numberOfShotsTaken), heat \(heat)")
                if case .completed = state {
                    self.session = nil // frees memory before reconstruction
                    saveRecord()
                    build()
                    return // releases the capture session while the model builds
                } else if case .failed(let error) = state {
                    status = "Capture failed: \(error.localizedDescription)"
                    endCapture()
                }
            }
        }
    }

    private var circleDone: Bool {
        record.map { $0.largestGap($0.current) <= ScanRecord.largestAllowedGap } ?? false
    }

    private var guidance: String {
        guard let record else { return "" }
        let title = "Circle \(record.position) of \(record.plan.count), \(record.current.title): "
            + "\(record.percent(record.current))%"
        if circleDone {
            guard let next = record.next else { return title + "\nAll circles done. Tap Finish." }
            return title + (record.canTurnOver
                ? "\nDone. Now turn the object so it is \(next.title)."
                : "\nDone. Tap Another pass, then circle with the \(next.title).")
        }
        guard let height = look.now?.elevation else { return title + "\nWalk all the way around it." }
        if height > record.current.heights.upperBound { return title + "\nHold the phone lower." }
        if height < record.current.heights.lowerBound { return title + "\nHold the phone higher." }
        return title + "\nGood height. Walk all the way around it."
    }

    private func saveRecord() {
        guard let folder, let record else { return }
        do {
            try JSONEncoder().encode(record).write(to: folder.appending(path: "record.json"), options: .atomic)
        } catch {
            log("could not save camera angles: \(error)")
        }
    }

    private var memoryWarning: NotificationCenter.Publisher {
        NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)
    }

    private var heat: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: "normal"
        case .fair: "warm"
        case .serious: "hot"
        case .critical: "critical"
        @unknown default: "unknown"
        }
    }

    // Written line by line, so it survives the app being killed.
    private func log(_ message: String) {
        guard let folder else { return }
        let url = folder.appending(path: "log.txt")
        let line = Data("\(Date().ISO8601Format()) \(message)\n".utf8)
        if let file = try? FileHandle(forWritingTo: url) {
            defer { try? file.close() }
            _ = try? file.seekToEnd()
            try? file.write(contentsOf: line)
        } else {
            try? line.write(to: url)
        }
    }

    private var deviceSummary: String {
        let app = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        let key = URLResourceKey.volumeAvailableCapacityForImportantUsageKey
        let free = (try? URL.documentsDirectory.resourceValues(forKeys: [key]))?
            .volumeAvailableCapacityForImportantUsage ?? 0
        return "app build \(app), \(UIDevice.current.systemName) \(UIDevice.current.systemVersion), "
            + "free \(ByteCountFormatter.string(fromByteCount: free, countStyle: .file))"
    }

    private func endCapture() {
        session = nil
        folder = nil // so the home screen reloads the latest usable scan
        record = nil
        checks = []
        model = nil
        stl = nil
    }

    private func setTorch(_ on: Bool) {
        guard let camera = AVCaptureDevice.default(for: .video), camera.hasTorch,
              (try? camera.lockForConfiguration()) != nil else { return }
        defer { camera.unlockForConfiguration() }
        if on && camera.isTorchAvailable {
            try? camera.setTorchModeOn(level: torchLevel)
        } else {
            camera.torchMode = .off
        }
        torchOn = camera.torchMode == .on
    }

    private func hint(_ feedback: ObjectCaptureSession.Feedback) -> String? {
        switch feedback {
        case .objectTooClose: "Move further away"
        case .objectTooFar: "Move closer"
        case .movingTooFast: "Move slower"
        case .environmentLowLight, .environmentTooDark: "Add more light"
        case .outOfFieldOfView: "Keep the object in view"
        default: nil
        }
    }

    private func start() {
        do {
            let new = URL.documentsDirectory.appending(path: "scan-\(Int(Date().timeIntervalSince1970))")
            for name in ["Images", "Checkpoints"] {
                try FileManager.default.createDirectory(
                    at: new.appending(path: name), withIntermediateDirectories: true)
            }
            var config = ObjectCaptureSession.Configuration()
            config.checkpointDirectory = new.appending(path: "Checkpoints")
            let capture = ObjectCaptureSession()
            capture.start(imagesDirectory: new.appending(path: "Images"), configuration: config)
            folder = new
            model = nil
            stl = nil
            resized = nil
            cleaned = nil
            record = ScanRecord(canTurnOver: canTurnOver)
            checks = []
            modelLength = nil
            realLength = nil
            storage = ""
            status = ""
            reviewing = false
            session = capture
            log("new scan: \(deviceSummary)")
        } catch {
            status = "Could not start: \(error.localizedDescription)"
        }
    }

    // Runs in its own Task: the capture view's task is cancelled when that view goes away.
    private func build() {
        guard let folder else { return }
        let mode = highSensitivity ? "high" : "normal"
        building = true
        Task {
            UIApplication.shared.isIdleTimerDisabled = true
            // Each setting gets its own copy of the capture cache, so the two builds stay comparable.
            let cache = folder.appending(path: "Checkpoints-\(mode)")
            defer {
                UIApplication.shared.isIdleTimerDisabled = false
                building = false
                updateStorage()
            }
            do {
                let files = FileManager.default
                if !files.fileExists(atPath: cache.path) {
                    let captured = folder.appending(path: "Checkpoints")
                    if files.fileExists(atPath: captured.path) {
                        try files.copyItem(at: captured, to: cache)
                    } else {
                        try files.createDirectory(at: cache, withIntermediateDirectories: true)
                    }
                }
                var config = PhotogrammetrySession.Configuration()
                config.checkpointDirectory = cache
                // High finds more on plain surfaces such as paint, but builds more slowly.
                config.featureSensitivity = mode == "high" ? .high : .normal
                let builder = try PhotogrammetrySession(
                    input: folder.appending(path: "Images"), configuration: config)
                // Build beside the old model so a failed rebuild does not destroy it.
                let temporary = folder.appending(path: "building.usdz")
                let output = folder.appending(path: "model-\(mode).usdz")
                try? files.removeItem(at: temporary)
                status = "Building model. Keep the app open."
                let began = Date()
                var logged = 0
                let count = (try? files.contentsOfDirectory(atPath: folder.appending(path: "Images").path))?.count ?? 0
                log("build start: \(mode) sensitivity, \(count) image files, heat \(heat), \(deviceSummary)")
                try builder.process(requests: [.modelFile(url: temporary)])
                for try await message in builder.outputs {
                    switch message {
                    case .requestProgress(_, let fraction):
                        // Only when the number changes: every update redraws the whole home screen.
                        let text = "Building model: \(Int(fraction * 100))%. Keep the app open."
                        if text != status { status = text }
                        if Int(fraction * 10) > logged {
                            logged = Int(fraction * 10)
                            log("build \(logged * 10)%, heat \(heat)")
                        }
                    case .requestError(_, let error):
                        throw error
                    case .processingCancelled:
                        status = "Cancelled. The photos are saved."
                        log("build cancelled")
                        return
                    case .processingComplete:
                        if files.fileExists(atPath: output.path) { try files.removeItem(at: output) }
                        try files.moveItem(at: temporary, to: output)
                        model = output
                        stl = nil
                        resized = nil
                        cleaned = nil
                        try? remove(cacheNames, from: folder)
                        let done = "Done in \(Int(Date().timeIntervalSince(began))) s (\(mode) sensitivity)."
                        log("\(done) heat \(heat)")
                        runChecks()
                        do {
                            let file = stlURL(for: output)
                            // Off the main thread so the screen does not freeze.
                            let height = try await Task.detached { try writeSTL(from: output, to: file).height }.value
                            stl = file
                            modelLength = (Double(height) * 10).rounded() / 10
                            status = done
                        } catch {
                            status = "Model saved, but STL export failed: \(error.localizedDescription)"
                            log("STL export failed: \(error)")
                        }
                        return
                    default:
                        break
                    }
                }
            } catch {
                try? FileManager.default.removeItem(at: cache) // a bad cache would fail every retry
                status = "Model failed: \(error.localizedDescription). The photos are saved."
                log("build failed: \(error), heat \(heat)")
            }
        }
    }
}
