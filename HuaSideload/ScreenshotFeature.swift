import SwiftUI
import Photos
import UIKit

// Screenshots taken on the watch. The watch captures the screen and pushes it to the phone's
// companion over P2P (module hw.unitedevice.screenshot, package com.huawei.watch.screenshot):
// the phone answers the format negotiation, receives the PNG, saves it to the app's Screenshots
// folder (visible in Files) and to Apple Photos, and confirms the transfer.
//
// Ported from Gadgetbridge HuaweiP2PScreenshotService. The Fit 4 is a rounded-rect screen
// (watchType 2 in Gadgetbridge's model), so no circular crop is applied to it; round watches
// (watchType 1) get the circular crop.

@MainActor
final class ScreenshotFeature: WatchFeature, ObservableObject {
    static let module = "hw.unitedevice.screenshot"
    static let package = "com.huawei.watch.screenshot"
    static let fingerprint = "SystemApp"
    static let localFingerprint = "UniteDeviceManagement"

    struct Shot: Identifiable {
        let id = UUID()
        let url: URL
        let date: Date
        let name: String
        var image: UIImage? { UIImage(contentsOfFile: url.path) }
    }

    struct DeviceInfo {
        var photoWidth = 0
        var photoHeight = 0
        var cutout = 0
        var watchType = 0
        var compressionAlgorithm = 0
        var startPointX = 0
        var startPointY = 0
    }

    @Published private(set) var shots: [Shot] = []
    @Published private(set) var lastSaved: Date?
    @Published private(set) var lastError: String?
    @Published private(set) var deviceSummary: String?

    private weak var host: WatchFeatureHost?
    private var deviceInfo: DeviceInfo?

    var watchPackages: [String] { [Self.package] }

    private var folder: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("Screenshots", isDirectory: true)
    }

    func attach(to host: WatchFeatureHost) {
        self.host = host
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        loadShots()
    }

    func watchPaired() {
        negotiate()
    }

    func connectionLost() {}

    // MARK: - Negotiation

    private func negotiate() {
        guard let host else { return }
        host.log(.info, L("Screenshots: asking the watch for its capture format",
                          "Ekran görüntüsü: saatin yakalama biçimi soruluyor"))
        send(["operateType": 1, "statusCode": 1, "hasPermission": 1])
    }

    private func send(_ json: [String: Any]) {
        guard let host, let data = try? JSONSerialization.data(withJSONObject: json) else { return }
        Task {
            _ = await host.sendP2PData(Array(data), from: Self.module, to: Self.package,
                                       sourceFingerprint: Self.localFingerprint,
                                       destinationFingerprint: Self.fingerprint)
        }
    }

    // Incoming JSON from the screenshot service: device config (operateType 1) or a status report.
    func handleP2PData(_ data: [UInt8], from source: String) async -> Bool {
        guard source == Self.package || source == Self.module else { return false }
        guard let object = try? JSONSerialization.jsonObject(with: Data(data)) as? [String: Any] else { return true }
        let operateType = (object["operateType"] as? NSNumber)?.intValue ?? -1
        if operateType == 1 {
            var info = DeviceInfo()
            info.photoWidth = (object["photoWidth"] as? NSNumber)?.intValue ?? 0
            info.photoHeight = (object["photoHeight"] as? NSNumber)?.intValue ?? 0
            info.cutout = (object["cutout"] as? NSNumber)?.intValue ?? 0
            info.watchType = (object["watchType"] as? NSNumber)?.intValue ?? 0
            info.compressionAlgorithm = (object["compressionAlgorithm"] as? NSNumber)?.intValue ?? 0
            info.startPointX = (object["startPointX"] as? NSNumber)?.intValue ?? 0
            info.startPointY = (object["startPointY"] as? NSNumber)?.intValue ?? 0
            deviceInfo = info
            deviceSummary = "\(info.photoWidth)×\(info.photoHeight) · type \(info.watchType)\(info.cutout == 1 ? " · cutout" : "")"
            // Status 1 accepts the format; anything but PNG/JPEG compression is refused like Gadgetbridge.
            let accepted = info.compressionAlgorithm == 1
            send(["operateType": 3, "statusCode": accepted ? 1 : 2])
            host?.log(accepted ? .success : .error,
                      L("Screenshot format: \(deviceSummary ?? "unknown")",
                        "Ekran görüntüsü biçimi: \(deviceSummary ?? "bilinmiyor")"))
            loadShots()
        }
        return true
    }

    // MARK: - The captured image

    func handleP2PFile(name: String, data: [UInt8], from source: String) async -> Bool {
        guard source == Self.package else { return false }
        let result = await receiveImage(name: name, data: data)
        send(["operateType": 2, "fileName": name, "statusCode": result ? 1 : 2])
        return true
    }

    private func receiveImage(name: String, data: [UInt8]) async -> Bool {
        guard let image = UIImage(data: Data(data)) else {
            lastError = L("The watch sent an image that could not be decoded", "Saat çözülemeyen bir görüntü gönderdi")
            host?.log(.error, lastError ?? "")
            return false
        }
        let prepared = cropIfNeeded(image)
        guard let png = prepared.pngData() else {
            lastError = L("Could not encode the screenshot", "Ekran görüntüsü kodlanamadı")
            return false
        }
        let safeName = name.isEmpty ? "watch-\(Int(Date().timeIntervalSince1970)).png" : name
        let fileURL = folder.appendingPathComponent(safeName)
        do {
            try png.write(to: fileURL, options: .atomic)
        } catch {
            lastError = "\(error)"
            host?.log(.error, L("Could not save the screenshot: \(error)", "Ekran görüntüsü kaydedilemedi: \(error)"))
            return false
        }
        // Apple Photos (add-only; needs NSPhotoLibraryAddUsageDescription).
        var savedToPhotos = false
        do {
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            if status == .authorized || status == .limited {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetCreationRequest.forAsset().addResource(with: .photo, data: png, options: nil)
                }
                savedToPhotos = true
            }
        } catch {
            host?.log(.info, L("Screenshot kept in the app (Photos refused it): \(error.localizedDescription)",
                               "Ekran görüntüsü uygulamada kaldı (Fotoğraflar reddetti): \(error.localizedDescription)"))
        }
        lastError = nil
        lastSaved = Date()
        loadShots()
        host?.log(.success, L("Screenshot saved: \(safeName)\(savedToPhotos ? " (also in Photos)" : " (app folder only)")",
                             "Ekran görüntüsü kaydedildi: \(safeName)\(savedToPhotos ? " (Fotoğraflar'a da)" : " (yalnızca uygulama klasörüne)")"))
        return true
    }

    // Round watches (watchType 1 with a cutout) get Gadgetbridge's circular crop with a thin black
    // ring on white; rectangular/rounded displays keep the image as the watch rendered it.
    private func cropIfNeeded(_ image: UIImage) -> UIImage {
        guard let info = deviceInfo, info.cutout == 1, info.watchType == 1,
              info.photoWidth > 4, info.photoHeight > 4 else { return image }
        let cropWidth = info.photoWidth - 2
        let cropHeight = info.photoHeight - 2
        let width = cropWidth + 4
        let height = cropHeight + 4
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height))
        return renderer.image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            let circleRect = CGRect(x: 2, y: 2, width: cropWidth, height: cropHeight)
            context.cgContext.saveGState()
            UIBezierPath(ovalIn: circleRect).addClip()
            image.draw(in: circleRect)
            context.cgContext.restoreGState()
            UIColor.black.setStroke()
            let ring = UIBezierPath(ovalIn: circleRect.insetBy(dx: 1, dy: 1))
            ring.lineWidth = 2
            ring.stroke()
        }
    }

    private func loadShots() {
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        shots = urls
            .filter { $0.pathExtension.lowercased() == "png" }
            .compactMap { url in
                let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return Shot(url: url, date: date, name: url.lastPathComponent)
            }
            .sorted { $0.date > $1.date }
    }

    func sections() -> AnyView {
        AnyView(ScreenshotsSection(feature: self))
    }
}

private struct ScreenshotsSection: View {
    @ObservedObject var feature: ScreenshotFeature

    var body: some View {
        Section {
            if let summary = feature.deviceSummary {
                Text(summary).font(.caption).foregroundStyle(.secondary)
            }
            if feature.shots.isEmpty {
                Text(L("No screenshots yet. Take one on the watch — it arrives here within a second.",
                       "Henüz ekran görüntüsü yok. Saatten bir tane al — bir saniye içinde burada olur."))
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(feature.shots.prefix(8)) { shot in
                            VStack(spacing: 4) {
                                if let image = shot.image {
                                    Image(uiImage: image)
                                        .resizable()
                                        .scaledToFit()
                                        .frame(height: 96)
                                        .clipShape(RoundedRectangle(cornerRadius: 10))
                                }
                                Text(shot.date.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Text(L("\(feature.shots.count) screenshot(s) · saved to Photos and this app's Screenshots folder (Files app).",
                       "\(feature.shots.count) ekran görüntüsü · Fotoğraflar'a ve bu uygulamanın Screenshots klasörüne kaydedildi (Dosyalar)."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let error = feature.lastError {
                Text(error).font(.caption).foregroundStyle(.red).lineLimit(2)
            }
        } header: {
            Text(L("Screenshots", "Ekran Görüntüleri"))
        }
    }
}