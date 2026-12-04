import SwiftUI
import PhotosUI
import AVFoundation
import Photos

@main
struct TikTokQualityApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView().environment(\.layoutDirection, .rightToLeft)
        }
    }
}

struct VideoFile: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { v in
            SentTransferredFile(v.url)
        } importing: { received in
            let dest = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString + "." + received.file.pathExtension)
            try FileManager.default.copyItem(at: received.file, to: dest)
            return VideoFile(url: dest)
        }
    }
}

enum Exporter {
    static func export(url: URL, fps: Int, fill: Bool,
                       onProgress: @escaping @Sendable (Float) -> Void) async throws -> URL {
        let W: CGFloat = 1080, H: CGFloat = 1920
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw NSError(domain: "tq", code: 1, userInfo: [NSLocalizedDescriptionKey: "الملف ما فيه فيديو"])
        }
        let (natural, pref) = try await track.load(.naturalSize, .preferredTransform)
        let duration = try await asset.load(.duration)

        let rect = CGRect(origin: .zero, size: natural).applying(pref)
        let w = abs(rect.width), h = abs(rect.height)
        let s = fill ? max(W / w, H / h) : min(W / w, H / h)
        let tx = (W - w * s) / 2, ty = (H - h * s) / 2
        let t = pref
            .concatenating(CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
            .concatenating(CGAffineTransform(scaleX: s, y: s))
            .concatenating(CGAffineTransform(translationX: tx, y: ty))

        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
        layer.setTransform(t, at: .zero)
        let instr = AVMutableVideoCompositionInstruction()
        instr.timeRange = CMTimeRange(start: .zero, duration: duration)
        instr.layerInstructions = [layer]

        let comp = AVMutableVideoComposition()
        comp.renderSize = CGSize(width: W, height: H)
        comp.frameDuration = CMTime(value: 1, timescale: CMTimeScale(fps))
        comp.instructions = [instr]

        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
            throw NSError(domain: "tq", code: 2, userInfo: [NSLocalizedDescriptionKey: "تعذر إنشاء التصدير"])
        }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        session.outputURL = out
        session.outputFileType = .mp4
        session.videoComposition = comp
        session.shouldOptimizeForNetworkUse = true

        let poll = Task {
            while !Task.isCancelled {
                onProgress(session.progress)
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            session.exportAsynchronously { c.resume() }
        }
        poll.cancel()
        guard session.status == .completed else {
            throw session.error ?? NSError(domain: "tq", code: 3, userInfo: [NSLocalizedDescriptionKey: "فشل التصدير"])
        }
        return out
    }
}

struct ContentView: View {
    @State private var items: [PhotosPickerItem] = []
    @State private var fps = 30
    @State private var fill = false
    @State private var working = false
    @State private var progress: Float = 0
    @State private var status = "اختر فيديوهاتك"

    var body: some View {
        VStack(spacing: 18) {
            Text("🎬 TikTok Quality").font(.title.bold())

            PhotosPicker(selection: $items, matching: .videos, preferredItemEncoding: .current) {
                Label(items.isEmpty ? "اختيار فيديوهات" : "تم اختيار \(items.count)", systemImage: "video.badge.plus")
                    .frame(maxWidth: .infinity).padding()
                    .background(Color.gray.opacity(0.2)).clipShape(RoundedRectangle(cornerRadius: 14))
            }

            Picker("الفريمات", selection: $fps) {
                Text("30").tag(30)
                Text("60").tag(60)
            }.pickerStyle(.segmented)

            Picker("الشكل", selection: $fill) {
                Text("كامل مع أطراف سوداء").tag(false)
                Text("ملء الشاشة (قص)").tag(true)
            }.pickerStyle(.segmented)

            Button {
                Task { await run() }
            } label: {
                Text(working ? "جاري التجهيز..." : "ابدأ")
                    .frame(maxWidth: .infinity).padding()
                    .background(items.isEmpty || working ? Color.gray : Color(red: 0.99, green: 0.17, blue: 0.33))
                    .foregroundColor(.white).clipShape(RoundedRectangle(cornerRadius: 14))
            }.disabled(items.isEmpty || working)

            ProgressView(value: progress)
            Text(status).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Spacer()
        }.padding()
    }

    func run() async {
        working = true
        defer { working = false }
        var done = 0
        for (i, item) in items.enumerated() {
            status = "(\(i + 1)/\(items.count)) جاري المعالجة..."
            progress = 0
            do {
                guard let v = try await item.loadTransferable(type: VideoFile.self) else { continue }
                let out = try await Exporter.export(url: v.url, fps: fps, fill: fill) { p in
                    Task { @MainActor in progress = p }
                }
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: out)
                }
                try? FileManager.default.removeItem(at: v.url)
                try? FileManager.default.removeItem(at: out)
                done += 1
            } catch {
                status = "خطأ: \(error.localizedDescription)"
                return
            }
        }
        progress = 1
        status = "تم ✅ انحفظ \(done) فيديو في الصور"
        items = []
    }
}
