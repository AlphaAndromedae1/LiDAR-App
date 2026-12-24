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
    @State private var status = ""
    @State private var building = false
    @State private var preview: URL?
    @State private var photos: URL?
    @State private var confirmDelete = false
    @State private var torchOn = false
    @State private var torchLevel: Float = 0.3 // starts dim, to limit glare

    var body: some View {
        if !ObjectCaptureSession.isSupported {
            Text("This app needs an iPhone or iPad with LiDAR.").padding()
        } else if let session {
            capture(session)
        } else {
            VStack(spacing: 20) {
                Button("New scan", action: start)
                    .buttonStyle(.borderedProminent)
                    .disabled(building)
                Text(status).multilineTextAlignment(.center)
                if let model {
                    Button("View model (3D or AR)") { preview = model }
                    ShareLink("Share model (USDZ)", item: model)
                }
                if let stl { ShareLink("Share for 3D printing (STL, mm)", item: stl) }
                if photos != nil {
                    Button("Delete photos to save space", role: .destructive) { confirmDelete = true }
                }
                Text("Photos and models are also in Files > On My iPhone > Object Scanner.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding()
            .quickLookPreview($preview)
            .confirmationDialog("Delete this scan's photos?", isPresented: $confirmDelete,
                                titleVisibility: .visible) {
                Button("Delete photos", role: .destructive, action: deletePhotos)
            } message: {
                Text("The models stay, but you can't rebuild them in more detail without the photos.")
            }
        }
    }

    private func deletePhotos() {
        guard let photos else { return }
        do {
            try FileManager.default.removeItem(at: photos)
            self.photos = nil
            status = "Photos deleted."
        } catch {
            status = "Could not delete the photos: \(error.localizedDescription)"
        }
    }

    private func capture(_ session: ObjectCaptureSession) -> some View {
        ZStack(alignment: .bottom) {
            ObjectCaptureView(session: session)
            VStack(spacing: 12) {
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
                    Text("\(session.numberOfShotsTaken) photos")
                    if session.userCompletedScanPass {
                        Button("Another pass") { session.beginNewScanPass() }
                        Button("I flipped the object") { session.beginNewScanPassAfterFlip() }
                    }
                    Button("Finish") { session.finish() }
                default:
                    ProgressView()
                }
                Button(torchOn ? "Light off" : "Light on") { setTorch(!torchOn) }
                if torchOn {
                    Slider(value: $torchLevel, in: 0.1...1) { Text("Light brightness") }
                        .padding(.horizontal)
                        .background(.regularMaterial, in: Capsule())
                        .onChange(of: torchLevel) { setTorch(true) }
                }
                Button("Cancel", role: .destructive) {
                    session.cancel()
                    self.session = nil
                }
            }
            .buttonStyle(.borderedProminent)
            .padding()
        }
        .onDisappear { setTorch(false) }
        .task {
            for await state in session.stateUpdates {
                if case .completed = state {
                    self.session = nil // frees memory before reconstruction
                    await build()
                    return // releases the capture session while the model builds
                } else if case .failed(let error) = state {
                    self.session = nil
                    status = "Capture failed: \(error.localizedDescription)"
                }
            }
        }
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
            photos = nil
            status = ""
            session = capture
        } catch {
            status = "Could not start: \(error.localizedDescription)"
        }
    }

    // Runs in its own Task: the capture view's task is cancelled when that view goes away.
    private func build() async {
        guard let folder else { return }
        building = true
        Task {
            UIApplication.shared.isIdleTimerDisabled = true
            defer {
                UIApplication.shared.isIdleTimerDisabled = false
                building = false
            }
            do {
                var config = PhotogrammetrySession.Configuration()
                config.checkpointDirectory = folder.appending(path: "Checkpoints")
                // Finds more detail on plain surfaces such as paint, but builds more slowly.
                config.featureSensitivity = .high
                let builder = try PhotogrammetrySession(
                    input: folder.appending(path: "Images"), configuration: config)
                let output = folder.appending(path: "model.usdz")
                status = "Building model. Keep the app open."
                try builder.process(requests: [.modelFile(url: output)])
                for try await message in builder.outputs {
                    switch message {
                    case .requestProgress(_, let fraction):
                        status = "Building model: \(Int(fraction * 100))%. Keep the app open."
                    case .requestError(_, let error):
                        throw error
                    case .processingCancelled:
                        status = "Cancelled. The photos are saved."
                        return
                    case .processingComplete:
                        model = output
                        photos = folder.appending(path: "Images")
                        do {
                            let file = folder.appending(path: "model.stl")
                            // Off the main thread so the screen does not freeze.
                            try await Task.detached { try writeSTL(from: output, to: file) }.value
                            stl = file
                            status = "Done."
                            // Only needed to resume a build; the photos are kept.
                            try? FileManager.default.removeItem(at: folder.appending(path: "Checkpoints"))
                        } catch {
                            status = "Model saved, but STL export failed: \(error.localizedDescription)"
                        }
                        return
                    default:
                        break
                    }
                }
            } catch {
                status = "Model failed: \(error.localizedDescription). The photos are saved."
            }
        }
    }
}
