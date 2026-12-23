import AppKit
import AVFoundation
import ImageIO
import PDFKit
import Testing
@testable import Trunook

@Suite("Конвертация на полке", .serialized)
@MainActor
struct ShelfConversionTests {
    private func folder() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("trunook-convert-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return root
    }

    private func png(in root: URL) throws -> URL {
        let image = NSImage(size: NSSize(width: 8, height: 8), flipped: false) { rect in
            NSColor.systemTeal.setFill()
            rect.fill()
            return true
        }
        let tiff = try #require(image.tiffRepresentation)
        let data = try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
        let url = root.appendingPathComponent("кадр.png")
        try data.write(to: url)
        return url
    }

    private func convert(_ job: ConvertOption.Job, _ urls: [URL], engine: ConvertEngine = .builtIn,
                         cancel: Bool = false) async -> ShelfConversionResult {
        await withCheckedContinuation { continuation in
            let task = Converters.run(ConvertOption(job: job, engine: engine), on: urls, progress: { _ in }) {
                continuation.resume(returning: $0)
            }
            if cancel { task.cancel() }
        }
    }

    private func contents(_ root: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
    }

    @Test("Варианты для поддерживаемого типа и установленных конвертеров")
    func options() {
        let png = URL(fileURLWithPath: "/tmp/image.PNG")
        let jpeg = URL(fileURLWithPath: "/tmp/image.jpeg")
        let txt = URL(fileURLWithPath: "/tmp/document.txt")
        let video = URL(fileURLWithPath: "/tmp/video.mkv")
        let builtIn: Set<ConvertEngine> = [.builtIn]
        #expect(Converters.options(for: [png], available: builtIn).contains(.init(job: .format("jpg"), engine: .builtIn)))
        #expect(!Converters.options(for: [jpeg], available: builtIn).contains(.init(job: .format("jpg"), engine: .builtIn)))
        #expect(Converters.options(for: [png, jpeg], available: builtIn).contains(.init(job: .imagesToPDF, engine: .builtIn)))
        #expect(Converters.options(for: [png, txt], available: builtIn).isEmpty)
        #expect(Converters.options(for: [video], available: builtIn).isEmpty)
        #expect(Converters.options(for: [video], available: [.builtIn, .ffmpeg]).contains(.init(job: .audioMP3, engine: .ffmpeg)))
        #expect(Converters.options(for: [png], available: [.builtIn, .cwebp]).contains(.init(job: .format("webp"), engine: .cwebp)))
    }

    @Test("PNG → JPEG сохраняет исходник и одноимённый файл")
    func imageCollision() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try png(in: root)
        let original = try Data(contentsOf: source)
        let existing = root.appendingPathComponent("кадр.jpg")
        try Data("existing".utf8).write(to: existing)
        let result = await convert(.format("jpg"), [source])
        #expect(result.error == nil)
        let output = try #require(result.urls.first)
        #expect(output.lastPathComponent == "кадр 2.jpg")
        #expect(NSImage(contentsOf: output) != nil)
        #expect(try Data(contentsOf: source) == original)
        #expect(try Data(contentsOf: existing) == Data("existing".utf8))
        #expect(try contents(root).count == 3)
    }

    @Test("Ошибка второго файла не оставляет частичный результат")
    func failedBatch() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let good = try png(in: root)
        let bad = root.appendingPathComponent("битый.png")
        try Data("invalid".utf8).write(to: bad)
        let result = await convert(.format("jpg"), [good, bad])
        #expect(result.error != nil)
        #expect(result.urls.isEmpty)
        #expect(try contents(root).count == 2)
    }

    @Test("Отмена перед стартом оставляет только исходник")
    func cancelled() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try png(in: root)
        let result = await convert(.format("jpg"), [source], cancel: true)
        #expect(result.error != nil)
        #expect(result.urls.isEmpty)
        #expect(try contents(root).count == 1)
    }

    @Test("Markdown → DOCX, PDF и обратный экспорт страницы PDF")
    func markdownAndPDF() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("план.md")
        try "# План\n\n- **сделать** окно\n- проверить".write(to: source, atomically: true, encoding: .utf8)
        let word = await convert(.format("docx"), [source])
        #expect(word.error == nil)
        let docx = try #require(word.urls.first)
        let text = try NSAttributedString(url: docx, options: [:], documentAttributes: nil)
        #expect(text.string.contains("сделать окно"))
        let pdf = await convert(.format("pdf"), [source])
        #expect(pdf.error == nil)
        let pdfURL = try #require(pdf.urls.first)
        let document = try #require(PDFDocument(url: pdfURL))
        #expect(document.pageCount == 1)
        let pages = await convert(.pdfPages, [pdfURL])
        #expect(pages.error == nil)
        let directory = try #require(pages.urls.first)
        #expect(NSImage(contentsOf: directory.appendingPathComponent("001.png")) != nil)
    }

    @Test("Несколько изображений объединяются в PDF")
    func imagesToPDF() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try png(in: root)
        let second = root.appendingPathComponent("второй.png")
        try FileManager.default.copyItem(at: first, to: second)
        let result = await convert(.imagesToPDF, [first, second])
        #expect(result.error == nil)
        let output = try #require(result.urls.first)
        #expect(PDFDocument(url: output)?.pageCount == 2)
        #expect(try contents(root).count == 3)
        let another = root.appendingPathComponent("второй.pdf")
        try FileManager.default.copyItem(at: output, to: another)
        let merged = await convert(.pdfMerge, [output, another])
        #expect(merged.error == nil)
        let mergedURL = try #require(merged.urls.first)
        #expect(PDFDocument(url: mergedURL)?.pageCount == 4)
        let compressed = await convert(.pdfCompress, [mergedURL])
        #expect(compressed.error == nil)
        let compressedURL = try #require(compressed.urls.first)
        #expect(PDFDocument(url: compressedURL)?.pageCount == 4)
    }

    @Test("WAV → M4A через системный afconvert")
    func audio() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("audio.wav")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4410))
        buffer.frameLength = 4410
        if let samples = buffer.floatChannelData?[0] {
            for index in 0..<Int(buffer.frameLength) { samples[index] = 0.1 * sin(Float(index) / 10) }
        }
        do {
            let file = try AVAudioFile(forWriting: source, settings: format.settings)
            try file.write(from: buffer)
        }
        let result = await convert(.format("m4a"), [source])
        #expect(result.error == nil)
        let output = try #require(result.urls.first)
        #expect(try AVAudioFile(forReading: output).length > 0)
    }

    @Test("MOV → MP4 и GIF через AVFoundation")
    func video() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("video.mov")
        let writer = try AVAssetWriter(outputURL: source, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 64,
            AVVideoHeightKey: 64
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 64,
            kCVPixelBufferHeightKey as String: 64
        ])
        try #require(writer.canAdd(input))
        writer.add(input)
        try #require(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        let pool = try #require(adaptor.pixelBufferPool)
        var sample: CVPixelBuffer?
        try #require(CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &sample) == kCVReturnSuccess)
        let pixel = try #require(sample)
        CVPixelBufferLockBaseAddress(pixel, [])
        if let base = CVPixelBufferGetBaseAddress(pixel) {
            memset(base, 100, CVPixelBufferGetDataSize(pixel))
        }
        CVPixelBufferUnlockBaseAddress(pixel, [])
        for frame in 0..<10 {
            for _ in 0..<100 where !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(5))
            }
            try #require(input.isReadyForMoreMediaData)
            try #require(adaptor.append(pixel, withPresentationTime: CMTime(value: Int64(frame), timescale: 10)))
        }
        input.markAsFinished()
        await withCheckedContinuation { continuation in
            writer.finishWriting { continuation.resume() }
        }
        try #require(writer.status == .completed)
        let movie = await convert(.videoH264, [source])
        #expect(movie.error == nil)
        let mp4 = try #require(movie.urls.first)
        let tracks = try await AVURLAsset(url: mp4).loadTracks(withMediaType: .video)
        #expect(!tracks.isEmpty)
        let animation = await convert(.gif, [source])
        #expect(animation.error == nil)
        let gif = try #require(animation.urls.first)
        let image = try #require(CGImageSourceCreateWithURL(gif as CFURL, nil))
        #expect(CGImageSourceGetCount(image) > 1)
    }

    @Test("WebP через установленный cwebp")
    func webp() async throws {
        guard ConvertTools.available.contains(.cwebp) else { return }
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try png(in: root)
        let result = await convert(.format("webp"), [source], engine: .cwebp)
        #expect(result.error == nil)
        let output = try #require(result.urls.first)
        #expect(NSImage(contentsOf: output) != nil)
        #expect(output.pathExtension == "webp")
    }
}
