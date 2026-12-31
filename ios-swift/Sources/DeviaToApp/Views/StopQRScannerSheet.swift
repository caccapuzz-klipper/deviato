#if os(iOS)
@preconcurrency import AVFoundation
import DeviaToCore
import SwiftUI
import UIKit

/// Native iOS QR code scanner tailored to GTT stop signs (`gtt.to.it/...?palina=597`).
/// Uses `AVCaptureSession` (works on all iOS 17+ devices) with torch toggle,
/// haptic feedback, and a manual palina-code fallback when camera access is unavailable.
struct StopQRScannerSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var authStatus: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var isTorchOn = false
    @State private var feedbackMessage: String?
    @State private var feedbackIsError = false
    @State private var lastRejectedAt: Date = .distantPast
    @State private var didScanValidCode = false
    @State private var manualCode = ""
    @State private var scanHapticTrigger = 0
    @FocusState private var isManualCodeFocused: Bool

    private var hasCameraHardware: Bool {
        AVCaptureDevice.default(for: .video) != nil
    }

    var body: some View {
        NavigationStack {
            ZStack {
                if authStatus == .authorized && hasCameraHardware {
                    QRScannerCameraView(
                        isTorchOn: isTorchOn,
                        isScanningEnabled: !didScanValidCode,
                        onDetect: handleScannedPayload
                    )
                    .ignoresSafeArea()

                    scannerOverlay
                } else {
                    cameraUnavailableView
                }
            }
            .navigationTitle("Scansiona palina GTT")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Chiudi") { dismiss() }
                }
                if authStatus == .authorized && hasCameraHardware {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            isTorchOn.toggle()
                        } label: {
                            Image(systemName: isTorchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                        }
                        .accessibilityLabel(isTorchOn ? "Spegni torcia" : "Accendi torcia")
                    }
                }
            }
            .sensoryFeedback(.success, trigger: scanHapticTrigger)
            .task {
                await requestCameraIfNeeded()
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private var scannerOverlay: some View {
        VStack(spacing: isManualCodeFocused ? 12 : 20) {
            Spacer(minLength: 8)

            if !isManualCodeFocused {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .stroke(didScanValidCode ? DeviaToTheme.statusLiveGreen : DeviaToTheme.brandAccent, lineWidth: 3.5)
                    .frame(width: 220, height: 220)
                    .background(Color.black.opacity(0.06), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .shadow(color: .black.opacity(0.35), radius: 12)
            }

            VStack(spacing: 6) {
                Text("Inquadra il QR code sulla palina GTT")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                if !isManualCodeFocused {
                    Text("Apre subito arrivi in tempo reale, linee e deviazioni della fermata.")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.85))
                        .multilineTextAlignment(.center)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .environment(\.colorScheme, .dark)
            .padding(.horizontal, 24)

            if let feedbackMessage {
                Label(
                    feedbackMessage,
                    systemImage: feedbackIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
                )
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(
                    (feedbackIsError ? DeviaToTheme.statusAlertRed : DeviaToTheme.statusLiveGreen).opacity(0.92),
                    in: Capsule()
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            Spacer(minLength: 8)

            manualEntryBar
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
        }
    }

    private var cameraUnavailableView: some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: hasCameraHardware ? "camera.fill" : "qrcode.viewfinder")
                .font(.system(size: 46))
                .foregroundStyle(DeviaToTheme.interactiveTint)

            Text(hasCameraHardware ? "Accesso fotocamera richiesto" : "Fotocamera non disponibile")
                .font(.headline)

            Text(hasCameraHardware
                 ? "Consenti a DeviaTo di usare la fotocamera nelle Impostazioni per leggere i QR code sulle paline GTT, oppure inserisci il numero di palina qui sotto."
                 : "Inserisci il numero stampato sulla palina GTT (es. 40 o 597) per aprirne subito i passaggi.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)

            if hasCameraHardware && (authStatus == .denied || authStatus == .restricted) {
                Button("Apri Impostazioni") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        openURL(url)
                    }
                }
                .buttonStyle(DeviaToPrimaryButtonStyle())
            }

            manualEntryBar
                .padding(.horizontal, 20)
                .padding(.top, 8)

            if let feedbackMessage {
                Text(feedbackMessage)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(feedbackIsError ? DeviaToTheme.statusAlertRed : DeviaToTheme.statusLiveGreen)
            }

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
    }

    private var manualEntryBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "number")
                .foregroundStyle(.secondary)
            TextField("Oppure digita n° palina (es. 40)", text: $manualCode)
                .focused($isManualCodeFocused)
                .keyboardType(.numbersAndPunctuation)
                .submitLabel(.go)
                .onSubmit {
                    submitManualCode()
                }
            Button("Apri") {
                submitManualCode()
            }
            .font(.subheadline.weight(.bold))
            .foregroundStyle(DeviaToTheme.interactiveTint)
            .disabled(manualCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 46)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func requestCameraIfNeeded() async {
        let current = AVCaptureDevice.authorizationStatus(for: .video)
        authStatus = current
        if current == .notDetermined {
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            authStatus = granted ? .authorized : .denied
        }
    }

    private func submitManualCode() {
        handleScannedPayload(manualCode)
    }

    private func handleScannedPayload(_ raw: String) {
        guard !didScanValidCode else { return }
        if let code = GTTStopQRParser.extractStopCode(from: raw) {
            didScanValidCode = true
            scanHapticTrigger += 1
            feedbackIsError = false
            feedbackMessage = "Palina \(code) rilevata…"
            Task {
                let opened = await store.openStopByQRCode(code)
                if !opened {
                    didScanValidCode = false
                    feedbackIsError = true
                    feedbackMessage = "Palina \(code) non trovata nell'indice GTT."
                }
            }
        } else {
            let now = Date()
            guard now.timeIntervalSince(lastRejectedAt) > 2.0 else { return }
            lastRejectedAt = now
            withAnimation {
                feedbackIsError = true
                feedbackMessage = "Questo QR code non è una palina GTT."
            }
        }
    }
}

// MARK: - AVFoundation Camera Preview Bridge

private struct QRScannerCameraView: UIViewControllerRepresentable {
    let isTorchOn: Bool
    let isScanningEnabled: Bool
    let onDetect: (String) -> Void

    func makeUIViewController(context: Context) -> QRScannerViewController {
        let vc = QRScannerViewController()
        vc.onDetect = onDetect
        return vc
    }

    func updateUIViewController(_ uiViewController: QRScannerViewController, context: Context) {
        uiViewController.onDetect = onDetect
        uiViewController.setScanningEnabled(isScanningEnabled)
        uiViewController.setTorch(enabled: isTorchOn)
    }
}

@MainActor
private final class QRScannerViewController: UIViewController {
    var onDetect: ((String) -> Void)?

    private let controller = QRSessionController()
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var scanningEnabled = true

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        let layer = AVCaptureVideoPreviewLayer(session: controller.session)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        view.layer.addSublayer(layer)
        previewLayer = layer

        controller.onCode = { [weak self] value in
            Task { @MainActor [weak self] in
                guard let self, self.scanningEnabled else { return }
                self.onDetect?(value)
            }
        }
        controller.configureAndStart()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        controller.start()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        controller.setTorch(enabled: false)
        controller.stop()
    }

    func setScanningEnabled(_ enabled: Bool) {
        scanningEnabled = enabled
    }

    func setTorch(enabled: Bool) {
        controller.setTorch(enabled: enabled)
    }
}

private final class QRSessionController: NSObject, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "it.caccapuzz.deviato.qrscanner")
    private var isConfigured = false
    var onCode: (@Sendable (String) -> Void)?

    func configureAndStart() {
        queue.async { [self] in
            guard !isConfigured else {
                if !session.isRunning { session.startRunning() }
                return
            }
            isConfigured = true
            session.beginConfiguration()
            defer { session.commitConfiguration() }

            guard let device = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device),
                  session.canAddInput(input) else {
                return
            }
            session.addInput(input)

            let output = AVCaptureMetadataOutput()
            guard session.canAddOutput(output) else { return }
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: queue)
            if output.availableMetadataObjectTypes.contains(.qr) {
                output.metadataObjectTypes = [.qr]
            }
            session.startRunning()
        }
    }

    func start() {
        queue.async { [self] in
            if isConfigured && !session.isRunning {
                session.startRunning()
            }
        }
    }

    func stop() {
        queue.async { [self] in
            if session.isRunning {
                session.stopRunning()
            }
        }
    }

    func setTorch(enabled: Bool) {
        queue.async {
            guard let device = AVCaptureDevice.default(for: .video), device.hasTorch else { return }
            try? device.lockForConfiguration()
            device.torchMode = enabled ? .on : .off
            device.unlockForConfiguration()
        }
    }

    func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard let readable = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              readable.type == .qr,
              let value = readable.stringValue,
              !value.isEmpty else {
            return
        }
        onCode?(value)
    }
}
#endif
