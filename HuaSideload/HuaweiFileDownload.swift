import Foundation

// Watch → phone file download (service 0x2C): the watch announces a file (0x2C/0x07), the phone
// acks with status 0, then downloads it block by block — hash (0x02), file info (0x03: timeout,
// max block size, encryption), block requests (0x04) whose data streams back as 0x2C/0x05
// packets, then completion (0x06). The finished bytes go to the P2P service that owns the source
// package (e.g. the screenshot service).
//
// Ported from Gadgetbridge HuaweiFileDownloadManager (incoming/new-sync path), which is the only
// implementation that has been proven on Huawei hardware. Every hop logs, so a firmware difference
// surfaces by name in the field log instead of a silent stall.

@MainActor
final class HuaweiFileDownload {
    static let maxFilesInFlight = 1

    private unowned let session: HuaweiSession
    private let log: (LogKind, @autoclosure () -> String) -> Void
    /// (source package, filename, bytes)
    var onFile: ((String, String, [UInt8]) -> Void)?

    private var current: FileDownloadCodec.Incoming?
    private var info = FileDownloadCodec.Info()
    private var buffer: [UInt8] = []
    private var blockWaiter: CheckedContinuation<[UInt8], Error>?
    private var blockBytes: [UInt8] = []
    private var blockTarget = 0

    init(session: HuaweiSession, log: @escaping (LogKind, @autoclosure () -> String) -> Void) {
        self.session = session
        self.log = log
    }

    // 0x2C/0x07: the watch offers a file.
    func handleIncoming(_ tlv: HuaweiTLV) {
        guard current == nil, let incoming = FileDownloadCodec.parseIncoming(tlv) else { return }
        // Accept immediately: the watch only starts streaming after this ack.
        session.send(FileDownloadCodec.serviceId, FileDownloadCodec.incomingCommand,
                     FileDownloadCodec.incomingAck(incoming))
        log(.info, L("The watch is sending a file: \(incoming.filename) (\(incoming.fileSize) B) from \(incoming.sourcePackage)",
                     "Saat dosya gönderiyor: \(incoming.filename) (\(incoming.fileSize) B), kaynak \(incoming.sourcePackage)"))
        current = incoming
        buffer = []
        Task { await download(incoming) }
    }

    private func download(_ incoming: FileDownloadCodec.Incoming) async {
        defer {
            current = nil
            buffer = []
            blockWaiter = nil
            blockBytes = []
        }
        do {
            _ = try await session.request(FileDownloadCodec.serviceId, FileDownloadCodec.hashCommand,
                                          FileDownloadCodec.hashRequest(fileId: incoming.fileId),
                                          label: L("File hash", "Dosya özeti"), timeout: 8)
            let infoReply = try await session.request(FileDownloadCodec.serviceId, FileDownloadCodec.infoCommand,
                                                      FileDownloadCodec.infoRequest(fileId: incoming.fileId),
                                                      label: L("File info", "Dosya bilgisi"), timeout: 8)
            if let tlv = infoReply.tlv { info = FileDownloadCodec.parseInfo(tlv) }
            var offset = 0
            while offset < incoming.fileSize {
                let size = min(info.maxBlockSize, incoming.fileSize - offset)
                let data = try await requestBlock(fileId: incoming.fileId, offset: offset, size: size)
                buffer += data
                offset += size
            }
            session.send(FileDownloadCodec.serviceId, FileDownloadCodec.completeCommand,
                         FileDownloadCodec.complete(fileId: incoming.fileId, status: 0))
            log(.success, L("File downloaded: \(incoming.filename) (\(buffer.count) B)",
                            "Dosya indirildi: \(incoming.filename) (\(buffer.count) B)"))
            onFile?(incoming.sourcePackage, incoming.filename, buffer)
        } catch {
            log(.error, L("File download failed (\(incoming.filename)): \(error)",
                          "Dosya indirme başarısız (\(incoming.filename)): \(error)"))
            session.send(FileDownloadCodec.serviceId, FileDownloadCodec.completeCommand,
                         FileDownloadCodec.complete(fileId: incoming.fileId, status: 1))
        }
    }

    private func requestBlock(fileId: UInt8, offset: Int, size: Int) async throws -> [UInt8] {
        blockBytes = []
        blockTarget = size
        session.send(FileDownloadCodec.serviceId, FileDownloadCodec.blockRequestCommand,
                     FileDownloadCodec.blockRequest(fileId: fileId, offset: offset, size: size))
        return try await withCheckedThrowingContinuation { continuation in
            blockWaiter = continuation
            let timeout = info.timeout
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(timeout))
                guard let self, let waiter = self.blockWaiter else { return }
                self.blockWaiter = nil
                waiter.resume(throwing: HuaweiSessionError.timeout(L("File block", "Dosya bloğu")))
            }
        }
    }

    // 0x2C/0x05: block data (already decrypted by the session when it arrived encrypted).
    func handleBlock(_ body: [UInt8]) {
        guard let parsed = FileDownloadCodec.parseBlock(body),
              let file = current, file.fileId == parsed.fileId,
              blockWaiter != nil else { return }
        blockBytes += parsed.data
        if blockBytes.count >= blockTarget, let waiter = blockWaiter {
            blockWaiter = nil
            waiter.resume(returning: blockBytes)
        }
    }
}