@preconcurrency import AVFoundation
import AppKit
import UniformTypeIdentifiers

// Session configuration and blocking start/stop calls share one serial queue.
private final class LocalCapture: @unchecked Sendable {
    let session = AVCaptureSession()
    let movie = AVCaptureMovieFileOutput()
    let photo = AVCapturePhotoOutput()
    let queue = DispatchQueue(label: "macassistant.camera.session", qos: .userInitiated)

    func start(videoID: String, audioID: String?, completion: @escaping @MainActor @Sendable (String?) -> Void) {
        queue.async { [self] in
            do {
                session.beginConfiguration()
                defer { session.commitConfiguration() }
                for input in session.inputs { session.removeInput(input) }
                for output in session.outputs { session.removeOutput(output) }
                for id in [videoID, audioID].compactMap({ $0 }) {
                    guard let device = AVCaptureDevice(uniqueID: id) else { throw ToolIssue("所选设备已断开") }
                    let input = try AVCaptureDeviceInput(device: device)
                    guard session.canAddInput(input) else { throw ToolIssue("无法连接设备") }
                    session.addInput(input)
                }
                guard session.canAddOutput(movie) else { throw ToolIssue("无法录制视频") }
                session.addOutput(movie)
                if session.canAddOutput(photo) { session.addOutput(photo) }
            } catch {
                let message = error.localizedDescription
                Task { @MainActor in completion(message) }
                return
            }
            session.startRunning()
            let message = session.isRunning ? nil : "启动失败，请检查设备是否被占用"
            Task { @MainActor in completion(message) }
        }
    }

    func stop() {
        queue.async { [self] in
            if movie.isRecording { movie.stopRecording() }
            if session.isRunning { session.stopRunning() }
            for input in session.inputs { session.removeInput(input) }
        }
    }
}

@MainActor final class CameraToolView: NSStackView, AVCaptureFileOutputRecordingDelegate, AVCapturePhotoCaptureDelegate
{
    private let capture = LocalCapture()
    private let cameras = MacSelectControl()
    private let microphones = MacSelectControl()
    private let status = MacAssistantUI.caption("开启预览时请求摄像头权限，默认关闭麦克风", size: 12)
    private let start = MacTextButton(title: "开启预览", role: .primary)
    private let snapshot = MacTextButton(title: "拍照")
    private let record = MacTextButton(title: "录制")
    private let pause = MacTextButton(title: "暂停")
    private var video = [AVCaptureDevice]()
    private var audio = [AVCaptureDevice]()
    private var generation = 0
    private var running = false
    private var recording = false
    private var photoURL: URL?

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 12
        let screen = NSView()
        screen.wantsLayer = true
        let preview = AVCaptureVideoPreviewLayer(session: capture.session)
        preview.videoGravity = .resizeAspect
        preview.backgroundColor = NSColor.black.cgColor
        preview.cornerRadius = 12
        preview.masksToBounds = true
        screen.layer = preview
        screen.heightAnchor.constraint(equalToConstant: 300).isActive = true
        if #available(macOS 14, *) {
            video =
                AVCaptureDevice.DiscoverySession(
                    deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera], mediaType: .video,
                    position: .unspecified
                ).devices
            audio =
                AVCaptureDevice.DiscoverySession(
                    deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified
                ).devices
        } else {
            video =
                AVCaptureDevice.DiscoverySession(
                    deviceTypes: [.builtInWideAngleCamera, .externalUnknown], mediaType: .video, position: .unspecified
                ).devices
            audio =
                AVCaptureDevice.DiscoverySession(
                    deviceTypes: [.builtInMicrophone, .externalUnknown], mediaType: .audio, position: .unspecified
                ).devices
        }
        cameras.items = video.isEmpty ? ["未发现摄像头"] : video.map(\.localizedName)
        microphones.items = ["关闭麦克风"] + audio.map(\.localizedName)
        let selectors = NSStackView(views: [cameras, microphones])
        selectors.distribution = .fillEqually
        addArrangedSubview(selectors)
        addArrangedSubview(screen)
        selectors.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        screen.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        let buttons = [start, snapshot, record, pause]
        for (i, b) in buttons.enumerated() {
            b.tag = i
            b.target = self
            b.action = #selector(command(_:))
        }
        addArrangedSubview(NSStackView(views: buttons))
        status.lineBreakMode = .byTruncatingMiddle
        addArrangedSubview(status)
        status.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        refresh()
    }

    required init?(coder: NSCoder) { nil }

    private func refresh() {
        start.isEnabled = !video.isEmpty
        cameras.isEnabled = !running
        microphones.isEnabled = !running
        start.title = running ? "关闭设备" : "开启预览"
        snapshot.isEnabled = running && !recording && photoURL == nil && capture.photo.connection(with: .video) != nil
        record.isEnabled = running
        record.title = recording ? "结束录制" : "录制"
        pause.isEnabled = recording
        pause.title = capture.movie.isRecordingPaused ? "继续" : "暂停"
    }

    func stop() {
        generation += 1
        capture.stop()
        running = false
        recording = false
        status.stringValue = "设备已关闭"
        refresh()
    }

    private func destination(_ video: Bool) -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = video ? [.quickTimeMovie] : [.jpeg]
        panel.nameFieldStringValue = "Mac助手-\(Int(Date().timeIntervalSince1970))" + (video ? ".mov" : ".jpg")
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        guard !FileManager.default.fileExists(atPath: url.path) else {
            status.stringValue = "请使用新文件名"
            return nil
        }
        return url
    }

    @objc private func command(_ sender: MacTextButton) {
        switch sender.tag {
        case 0:
            if running {
                stop()
                return
            }
            let id = video[cameras.selectedIndex].uniqueID
            let mic = microphones.selectedIndex == 0 ? nil : audio[microphones.selectedIndex - 1].uniqueID
            start.isEnabled = false
            cameras.isEnabled = false
            microphones.isEnabled = false
            status.stringValue = "正在连接设备…"
            let token = generation
            Task { [weak self] in
                var allowed = await AVCaptureDevice.requestAccess(for: .video)
                guard self?.generation == token else { return }
                if allowed && mic != nil { allowed = await AVCaptureDevice.requestAccess(for: .audio) }
                guard let self, self.generation == token else { return }
                guard allowed else {
                    self.status.stringValue = "请在系统设置的隐私与安全性中允许所选设备"
                    self.refresh()
                    return
                }
                self.capture.start(videoID: id, audioID: mic) { [weak self] error in
                    guard let self, self.generation == token else { return }
                    self.running = error == nil
                    self.status.stringValue = error ?? (mic == nil ? "预览中 · 无声音" : "预览中 · 麦克风已开启")
                    self.refresh()
                }
            }
        case 1:
            guard let url = destination(false) else { return }
            photoURL = url
            refresh()
            capture.photo.capturePhoto(
                with: AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg]), delegate: self)
        case 2:
            if recording {
                capture.movie.stopRecording()
                record.isEnabled = false
                pause.isEnabled = false
            } else if let url = destination(true) {
                capture.movie.startRecording(to: url, recordingDelegate: self)
                status.stringValue = "录制中"
                recording = true
                refresh()
            }
        default:
            if capture.movie.isRecordingPaused {
                capture.movie.resumeRecording()
                status.stringValue = "录制中"
                pause.title = "暂停"
            } else {
                capture.movie.pauseRecording()
                status.stringValue = "已暂停"
                pause.title = "继续"
            }
        }
    }

    nonisolated func fileOutput(
        _ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL, from connections: [AVCaptureConnection],
        error: Error?
    ) {
        let message = error?.localizedDescription ?? "已保存至 \(outputFileURL.path)"
        Task { @MainActor [weak self] in
            self?.status.stringValue = message
            self?.recording = false
            self?.refresh()
        }
    }

    nonisolated func photoOutput(
        _ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?
    ) {
        let data = photo.fileDataRepresentation()
        let message = error?.localizedDescription
        Task { @MainActor [weak self] in
            guard let self, let url = self.photoURL else { return }
            defer {
                self.photoURL = nil
                self.refresh()
            }
            do {
                guard let data else { throw ToolIssue(message ?? "拍照失败") }
                try data.write(to: url, options: .withoutOverwriting)
                self.status.stringValue = "已保存至 \(url.path)"
            } catch { self.status.stringValue = error.localizedDescription }
        }
    }
}
