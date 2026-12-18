import AVFoundation
import SwiftUI
import UIKit

enum CameraCaptureError: LocalizedError {
    case cameraPermissionDenied
    case noBackCamera
    case emptyPhotoData
    case captureInProgress

    var errorDescription: String? {
        switch self {
        case .cameraPermissionDenied:
            return "没有相机权限：到 设置 › 声记·课堂 里打开"
        case .noBackCamera:
            return "找不到可用的后置摄像头"
        case .emptyPhotoData:
            return "拍到的照片数据为空"
        case .captureInProgress:
            return "正在拍照，请稍候"
        }
    }
}

/// 后置长焦拍照控制器：
/// - 绝不接管 AVAudioSession（automaticallyConfiguresApplicationAudioSession = false，只加视频输入）；
/// - 镜头回退：长焦 → 双摄 → 广角；
/// - 拍照前等待对焦与曝光稳定最多 2 秒，超时仍继续拍并在返回值标出供日志记录；
/// - 拍完或关窗在串口队列立即 stopRunning。
final class TelephotoCamera: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate {
    let session = AVCaptureSession()

    @Published var lensName = "准备中"
    @Published var currentZoom: CGFloat = 1.0
    @Published var availableZooms: [CGFloat] = [1.0]
    @Published var isReady = false
    @Published var isCapturing = false
    @Published var statusMessage = ""
    @Published var errorMessage = ""

    private let sessionQueue = DispatchQueue(label: "shengji.verify.camera")
    private let photoOutput = AVCapturePhotoOutput()
    private var videoDevice: AVCaptureDevice?
    private var isConfigured = false
    private var focusPoint = CGPoint(x: 0.5, y: 0.5)
    private var photoContinuation: CheckedContinuation<Data, Error>?
    private var isStopped = false

    func start() {
        Task {
            let granted = await requestVideoPermission()
            guard granted else {
                await MainActor.run {
                    self.errorMessage = CameraCaptureError.cameraPermissionDenied.localizedDescription
                }
                return
            }
            sessionQueue.async { [weak self] in
                guard let self else { return }
                self.isStopped = false
                self.configureAndStartLocked()
            }
        }
    }

    func stop() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.isStopped = true
            if let cont = self.photoContinuation {
                self.photoContinuation = nil
                cont.resume(throwing: CancellationError())
            }
            if self.session.isRunning {
                self.session.stopRunning()
            }
        }
    }

    func setZoom(_ factor: CGFloat) {
        sessionQueue.async { [weak self] in
            guard let self, let device = self.videoDevice else { return }
            let clamped = min(max(factor, device.minAvailableVideoZoomFactor), min(device.maxAvailableVideoZoomFactor, 8.0))
            do {
                try device.lockForConfiguration()
                device.videoZoomFactor = clamped
                device.unlockForConfiguration()
                DispatchQueue.main.async {
                    self.currentZoom = clamped
                }
            } catch {
                // 忽略单次变焦锁失败
            }
        }
    }

    func focus(at point: CGPoint) {
        sessionQueue.async { [weak self] in
            guard let self, let device = self.videoDevice else { return }
            self.focusPoint = point
            self.triggerAutoFocusAndExposureLocked(device: device, at: point)
        }
    }

    /// 拍照并产出方向已校正、长边 ≤ 2048、质量 0.85 的 JPEG 数据（不再直接写相册）。
    func capture() async throws -> (jpeg: Data, settled: Bool) {
        let alreadyBusy = await MainActor.run { () -> Bool in
            if self.isCapturing { return true }
            self.isCapturing = true
            self.errorMessage = ""
            self.statusMessage = "对焦中…"
            return false
        }
        if alreadyBusy {
            throw CameraCaptureError.captureInProgress
        }
        defer {
            Task { @MainActor in
                self.isCapturing = false
            }
        }

        // 1. 触发对焦/测光，最多等待 2 秒稳定，超时照拍
        let settled = try await prepareFocusAndLock(maxWait: 2.0)

        await MainActor.run {
            self.statusMessage = settled ? "正在保存…" : "对焦超时，继续拍摄…"
        }

        // 2. 执行拍照拿到照片字节
        let rawData = try await capturePhotoData()

        // 3. 立即停相机释放硬件与电量（若此时已被外部关窗取消，直接抛 CancellationError）
        let cancelledDuringCapture: Bool = await withCheckedContinuation { cont in
            sessionQueue.async { [weak self] in
                guard let self else {
                    cont.resume(returning: true)
                    return
                }
                if self.isStopped {
                    cont.resume(returning: true)
                    return
                }
                if self.session.isRunning {
                    self.session.stopRunning()
                }
                cont.resume(returning: false)
            }
        }
        if cancelledDuringCapture || Task.isCancelled {
            throw CancellationError()
        }

        // 4. 在后台线程校正 EXIF 方向并缩放到长边 ≤ 2048、质量 0.85
        let processed: Data? = await Task.detached(priority: .userInitiated) {
            Self.makeCourseJPEG(rawData)
        }.value
        guard let jpeg = processed, !jpeg.isEmpty else {
            throw CameraCaptureError.emptyPhotoData
        }
        return (jpeg, settled)
    }

    /// 方向校正 + 长边 ≤ 2048 等比缩放 + JPEG 0.85 编码。
    static func makeCourseJPEG(_ raw: Data, maxLongEdge: CGFloat = 2048, quality: CGFloat = 0.85) -> Data? {
        guard let image = UIImage(data: raw) else { return nil }
        let origSize = image.size
        guard origSize.width > 0, origSize.height > 0 else { return nil }

        let longEdge = max(origSize.width, origSize.height)
        let scale = longEdge > maxLongEdge ? (maxLongEdge / longEdge) : 1.0
        let targetSize = CGSize(
            width: max(1, (origSize.width * scale).rounded()),
            height: max(1, (origSize.height * scale).rounded())
        )

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        let rendered = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
        return rendered.jpegData(compressionQuality: quality)
    }

    // MARK: - 私有配置与对焦逻辑

    private func requestVideoPermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .video)
        default:
            return false
        }
    }

    private func selectBackDevice() -> (AVCaptureDevice, String)? {
        if let tele = AVCaptureDevice.default(.builtInTelephotoCamera, for: .video, position: .back) {
            return (tele, "长焦")
        }
        if let dual = AVCaptureDevice.default(.builtInDualCamera, for: .video, position: .back) {
            return (dual, "双摄")
        }
        if let wide = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) {
            return (wide, "广角")
        }
        return nil
    }

    private func configureAndStartLocked() {
        if !isConfigured {
            // 关键：严禁接管全局 AVAudioSession，确保上课时录音和实时字幕不断
            session.automaticallyConfiguresApplicationAudioSession = false
            session.beginConfiguration()
            session.sessionPreset = .photo

            guard let (device, label) = selectBackDevice() else {
                session.commitConfiguration()
                DispatchQueue.main.async {
                    self.errorMessage = CameraCaptureError.noBackCamera.localizedDescription
                }
                return
            }

            do {
                let input = try AVCaptureDeviceInput(device: device)
                if session.canAddInput(input) {
                    session.addInput(input)
                }
                if session.canAddOutput(photoOutput) {
                    session.addOutput(photoOutput)
                }
                session.commitConfiguration()

                videoDevice = device
                isConfigured = true

                let maxZ = min(device.maxAvailableVideoZoomFactor, 8.0)
                let candidates: [CGFloat] = [1.0, 2.0, 4.0].filter {
                    $0 >= device.minAvailableVideoZoomFactor && $0 <= maxZ
                }
                let zooms = candidates.isEmpty ? [device.minAvailableVideoZoomFactor] : candidates

                DispatchQueue.main.async {
                    self.lensName = label
                    self.availableZooms = zooms
                    self.currentZoom = device.videoZoomFactor
                    self.isReady = true
                }
            } catch {
                session.commitConfiguration()
                DispatchQueue.main.async {
                    self.errorMessage = "初始化相机失败：\(error.localizedDescription)"
                }
                return
            }
        }

        if !session.isRunning {
            session.startRunning()
        }
    }

    private func triggerAutoFocusAndExposureLocked(device: AVCaptureDevice, at point: CGPoint) {
        do {
            try device.lockForConfiguration()
            if device.isFocusPointOfInterestSupported {
                device.focusPointOfInterest = point
            }
            if device.isFocusModeSupported(.autoFocus) {
                device.focusMode = .autoFocus
            }
            if device.isExposurePointOfInterestSupported {
                device.exposurePointOfInterest = point
            }
            if device.isExposureModeSupported(.autoExpose) {
                device.exposureMode = .autoExpose
            }
            device.unlockForConfiguration()
        } catch {
            // 配置锁失败时维持默认自动对焦
        }
    }

    private func prepareFocusAndLock(maxWait: TimeInterval) async throws -> Bool {
        let state: (hasDevice: Bool, stopped: Bool) = await withCheckedContinuation { cont in
            sessionQueue.async { [weak self] in
                guard let self else {
                    cont.resume(returning: (false, true))
                    return
                }
                if self.isStopped {
                    cont.resume(returning: (false, true))
                    return
                }
                guard let device = self.videoDevice else {
                    cont.resume(returning: (false, false))
                    return
                }
                self.triggerAutoFocusAndExposureLocked(device: device, at: self.focusPoint)
                cont.resume(returning: (true, false))
            }
        }
        if state.stopped || Task.isCancelled { throw CancellationError() }
        guard state.hasDevice else { return false }

        // 给硬件一小段启动调整时间，再轮询稳定标志，总上限 2 秒
        try await Task.sleep(nanoseconds: 120_000_000)
        let deadline = Date().addingTimeInterval(maxWait - 0.12)
        var settled = false

        while Date() < deadline {
            if Task.isCancelled { throw CancellationError() }
            let check: (stable: Bool, stopped: Bool) = await withCheckedContinuation { cont in
                sessionQueue.async { [weak self] in
                    guard let self else {
                        cont.resume(returning: (true, true))
                        return
                    }
                    if self.isStopped {
                        cont.resume(returning: (true, true))
                        return
                    }
                    guard let device = self.videoDevice else {
                        cont.resume(returning: (true, false))
                        return
                    }
                    cont.resume(returning: (!device.isAdjustingFocus && !device.isAdjustingExposure, false))
                }
            }
            if check.stopped { throw CancellationError() }
            if check.stable {
                settled = true
                break
            }
            try await Task.sleep(nanoseconds: 80_000_000)
        }

        // 拍照前锁对焦与曝光（先检查支持项）
        let stoppedBeforeLock: Bool = await withCheckedContinuation { cont in
            sessionQueue.async { [weak self] in
                guard let self else {
                    cont.resume(returning: true)
                    return
                }
                if self.isStopped {
                    cont.resume(returning: true)
                    return
                }
                if let device = self.videoDevice {
                    try? device.lockForConfiguration()
                    if device.isFocusModeSupported(.locked) {
                        device.focusMode = .locked
                    }
                    if device.isExposureModeSupported(.locked) {
                        device.exposureMode = .locked
                    }
                    device.unlockForConfiguration()
                }
                cont.resume(returning: false)
            }
        }
        if stoppedBeforeLock || Task.isCancelled { throw CancellationError() }
        return settled
    }

    private func capturePhotoData() async throws -> Data {
        try await withCheckedThrowingContinuation { cont in
            sessionQueue.async { [weak self] in
                guard let self else {
                    cont.resume(throwing: CancellationError())
                    return
                }
                if self.isStopped || !self.session.isRunning {
                    cont.resume(throwing: CancellationError())
                    return
                }
                self.photoContinuation = cont
                let settings = AVCapturePhotoSettings()
                self.photoOutput.capturePhoto(with: settings, delegate: self)
            }
        }
    }

    // MARK: - AVCapturePhotoCaptureDelegate

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        sessionQueue.async { [weak self] in
            guard let self, let cont = self.photoContinuation else { return }
            self.photoContinuation = nil
            if let error {
                cont.resume(throwing: error)
                return
            }
            guard let data = photo.fileDataRepresentation() else {
                cont.resume(throwing: CameraCaptureError.emptyPhotoData)
                return
            }
            cont.resume(returning: data)
        }
    }
}

// MARK: - 系统预览层封装与取景弹窗

private final class CameraPreviewUIView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

    var previewLayer: AVCaptureVideoPreviewLayer {
        layer as! AVCaptureVideoPreviewLayer
    }
}

private struct CameraPreviewView: UIViewRepresentable {
    let session: AVCaptureSession
    let onTapPoint: (CGPoint, CGPoint) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onTapPoint: onTapPoint)
    }

    func makeUIView(context: Context) -> CameraPreviewUIView {
        let view = CameraPreviewUIView()
        view.backgroundColor = .black
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        view.addGestureRecognizer(tap)
        return view
    }

    func updateUIView(_ uiView: CameraPreviewUIView, context: Context) {
        if uiView.previewLayer.session !== session {
            uiView.previewLayer.session = session
        }
    }

    final class Coordinator: NSObject {
        let onTapPoint: (CGPoint, CGPoint) -> Void

        init(onTapPoint: @escaping (CGPoint, CGPoint) -> Void) {
            self.onTapPoint = onTapPoint
        }

        @objc func handleTap(_ recognizer: UITapGestureRecognizer) {
            guard let view = recognizer.view as? CameraPreviewUIView else { return }
            let location = recognizer.location(in: view)
            let devicePoint = view.previewLayer.captureDevicePointConverted(fromLayerPoint: location)
            onTapPoint(location, devicePoint)
        }
    }
}

struct CameraSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var camera = TelephotoCamera()
    @ObservedObject var controller: ClassController
    @ObservedObject var ui: ClassUI
    @State private var focusIndicator: CGPoint?
    @State private var captureTask: Task<Void, Never>?
    @State private var cameraToast = ""

    let onCaptured: (_ jpeg: Data, _ lensName: String, _ focusTimedOut: Bool) -> Void

    /// 按下快门到照片存进本节：不能关相机
    private var photoBusy: Bool { camera.isCapturing || ui.photoBusySince != nil }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                // 下课倒计时：和上课页同一个截止时间，相机里也看得到、点得到延长
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    endBanner(now: context.date)
                }
                .padding(.horizontal)

                ZStack {
                    CameraPreviewView(session: camera.session) { viewPoint, devicePoint in
                        focusIndicator = viewPoint
                        camera.focus(at: devicePoint)
                    }
                    .clipShape(StudyUI.panel)
                    .accessibilityLabel("相机预览")
                    .accessibilityHint("点按取景位置对焦")

                    if let pt = focusIndicator {
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(StudyUI.accent, lineWidth: 1.5)
                            .frame(width: 64, height: 64)
                            .position(pt)
                            .allowsHitTesting(false)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal)

                if !camera.errorMessage.isEmpty {
                    Text(camera.errorMessage)
                        .font(.footnote)
                        .foregroundStyle(StudyUI.text)
                        .padding(.horizontal)
                } else if !camera.statusMessage.isEmpty {
                    Text(camera.statusMessage)
                        .font(.footnote)
                        .foregroundStyle(StudyUI.text2)
                }

                HStack(spacing: 12) {
                    Text(camera.lensName)
                        .font(.footnote)
                        .foregroundStyle(StudyUI.text2)
                    Spacer()
                    ForEach(camera.availableZooms, id: \.self) { factor in
                        Button {
                            camera.setZoom(factor)
                        } label: {
                            Text("\(Int(factor))×")
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.borderless)
                        .background(abs(camera.currentZoom - factor) < 0.2 ? StudyUI.accent : StudyUI.group, in: Capsule())
                        .foregroundStyle(abs(camera.currentZoom - factor) < 0.2 ? StudyUI.bg : StudyUI.text)
                        .accessibilityLabel("变焦 \(Int(factor)) 倍")
                        .accessibilityAddTraits(abs(camera.currentZoom - factor) < 0.2 ? .isSelected : [])
                        .disabled(camera.isCapturing)
                    }
                }
                .padding(.horizontal)

                Button {
                    captureTask?.cancel()
                    // 从按下快门起保护这张照片：存进本节前不停录、不关相机
                    ui.beginPhoto()
                    captureTask = Task {
                        do {
                            let result = try await camera.capture()
                            guard !Task.isCancelled else { ui.endPhoto(); return }
                            // 保护由 savePhoto 存好后解除
                            onCaptured(result.jpeg, camera.lensName, !result.settled)
                            dismiss()
                        } catch is CancellationError {
                            // 关窗或被点名打断：静默丢弃，不提示
                            ui.endPhoto()
                        } catch {
                            ui.endPhoto()
                            camera.errorMessage = error.localizedDescription
                            camera.statusMessage = ""
                        }
                    }
                } label: {
                    HStack {
                        if camera.isCapturing {
                            ProgressView().padding(.trailing, 4)
                        }
                        Label(camera.isCapturing ? "拍摄中" : "拍照", systemImage: "camera")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(StudyPrimaryButton())
                .disabled(!camera.isReady || camera.isCapturing)
                .padding(.horizontal)
                .padding(.bottom, 16)
            }
            .background(StudyUI.bg)
            .navigationTitle("拍照")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        captureTask?.cancel()
                        camera.stop()
                        dismiss()
                    }
                    .disabled(photoBusy)
                }
            }
            .overlay(alignment: .bottom) {
                if !cameraToast.isEmpty {
                    Text(cameraToast)
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .glassEffect(.regular, in: .capsule)
                        .padding(.bottom, 96)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
        }
        .interactiveDismissDisabled(photoBusy)
        .onAppear { camera.start() }
        .onDisappear {
            captureTask?.cancel()
            camera.stop()
        }
    }

    // MARK: 下课倒计时横幅

    @ViewBuilder
    private func endBanner(now: Date) -> some View {
        switch ui.endPhase(controller, now: now) {
        case .none:
            EmptyView()
        case .holding(let end, let latest):
            StatusBanner(
                icon: "clock",
                iconColor: .secondary,
                title: "\(hourMinute.string(from: end)) 已到下课时间",
                detail: "最晚 \(hourMinute.string(from: latest)) 开始倒计时",
                action: "延长 10 分钟",
                prominent: false,
                perform: extend
            )
        case .countdown(let end, let remain):
            StatusBanner(
                icon: "clock",
                iconColor: .secondary,
                title: "\(hourMinute.string(from: end)) 下课",
                detail: "\(remain) 秒后停止录音并保存",
                action: "延长 10 分钟",
                prominent: false,
                perform: extend
            )
        case .waitingPhoto(let end):
            StatusBanner(
                icon: "clock",
                iconColor: .secondary,
                title: "\(hourMinute.string(from: end)) 下课",
                detail: "正在保存照片，存好后停止录音",
                action: "延长 10 分钟",
                prominent: false,
                perform: extend
            )
        }
    }

    /// 相机里延长：主界面的提示会被相机挡住，提示显示在相机里
    private func extend() {
        let newEnd = ui.extendClass(controller)
        let text = "已延长到 \(hourMinute.string(from: newEnd))"
        controller.showToast(text)
        cameraToast = text
        Task {
            try? await Task.sleep(for: .seconds(2))
            if cameraToast == text { cameraToast = "" }
        }
    }
}
