import UIKit
import AVFoundation
import Network

/// Native PC Share viewer: raw H.264 Annex-B from the DeepIn PC app over LAN TCP -> AVSampleBufferDisplayLayer
/// (hardware decode, no copies through CPU images). Broadcast only, no remote control.
final class PCStreamView: UIView {
    private let statusLabel: UILabel
    private let client: PCStreamClient

    init(frame: CGRect, host: String, port: UInt16, token: String) {
        let label = UILabel() // self isn't usable before super.init, so build the label locally
        statusLabel = label
        client = PCStreamClient(host: host, port: port, token: token, statusLabel: label)
        super.init(frame: frame)
        backgroundColor = .black
        layer.addSublayer(client.displayLayer)

        statusLabel.text = "Connecting to PC…"
        statusLabel.textColor = UIColor.white.withAlphaComponent(0.85)
        statusLabel.font = .systemFont(ofSize: 22, weight: .semibold)
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 2
        addSubview(statusLabel)

        client.start()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        client.displayLayer.frame = bounds
        CATransaction.commit()
        statusLabel.frame = bounds.insetBy(dx: 24, dy: 0)
    }

    /// For Settings: what the window says, or that the picture is live.
    var statusText: String { statusLabel.isHidden ? "Connected, showing your PC" : (statusLabel.text ?? "Connecting to PC…") }

    /// The picture on screen, for the ambilight. nil before iOS 17.4, where it can't be read back: the light stays white.
    func currentFrame() -> CVPixelBuffer? {
        guard #available(iOS 17.4, *) else { return nil }
        return client.displayLayer.sampleBufferRenderer.copyDisplayedPixelBuffer()
    }

    /// Must be called when the window closes, or the socket keeps running.
    func stop() { client.stop() }
}

/// Socket + Annex-B parser + decoder feed. Deliberately NOT a UIView: it runs on its own queue,
/// so it must stay outside UIKit's main-actor isolation (same pattern as the ReplayKit handler).
final class PCStreamClient {
    let displayLayer = AVSampleBufferDisplayLayer()
    private weak var statusLabel: UILabel?

    private let host: String
    private let port: UInt16
    private let token: String
    private let queue = DispatchQueue(label: "sp.pcstream")

    // Everything below is touched only on `queue`.
    private var conn: NWConnection?
    private var stopped = false
    private var buf: [UInt8] = []
    private var sps: [UInt8] = []
    private var pps: [UInt8] = []
    private var fmtSPS: [UInt8] = []
    private var fmtPPS: [UInt8] = []
    private var format: CMVideoFormatDescription?
    private var pending: [UInt8] = []
    private var pendingIsIDR = false
    private var waitingForIDR = true
    private var showingVideo = false

    init(host: String, port: UInt16, token: String, statusLabel: UILabel) {
        self.host = host
        self.port = port
        self.token = token
        self.statusLabel = statusLabel
        displayLayer.videoGravity = .resizeAspect
    }

    func start() { queue.async { self.connect() } }

    func stop() {
        queue.async {
            self.stopped = true
            let c = self.conn
            self.conn = nil
            c?.cancel()
        }
    }

    // MARK: - Network

    private func connect() {
        guard !stopped, let nwPort = NWEndpoint.Port(rawValue: port) else { return }
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let c = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: NWParameters(tls: nil, tcp: tcp))
        conn = c
        c.stateUpdateHandler = { [weak self, weak c] state in
            guard let self = self, let c = c, c === self.conn else { return }
            switch state {
            case .ready:
                c.send(content: Data((self.token + "\n").utf8), completion: .contentProcessed { _ in })
                self.receive(on: c)
            case .failed, .waiting:
                self.retry(c, "Can't reach PC.\nIs DeepIn running on it, on the same Wi-Fi?")
            default:
                break
            }
        }
        c.start(queue: queue)
    }

    private func receive(on c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 18) { [weak self] data, _, done, error in
            guard let self = self, c === self.conn else { return }
            if let data = data, !data.isEmpty { self.feed(data) }
            if done || error != nil {
                self.retry(c, "PC stream ended. Reconnecting…")
                return
            }
            self.receive(on: c)
        }
    }

    private func retry(_ c: NWConnection, _ message: String) {
        conn = nil
        c.cancel()
        buf.removeAll()
        pending.removeAll()
        pendingIsIDR = false
        waitingForIDR = true
        showingVideo = false
        setStatus(message)
        queue.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.connect() }
    }

    private func setStatus(_ text: String?) {
        let label = statusLabel
        DispatchQueue.main.async {
            label?.text = text
            label?.isHidden = (text == nil)
        }
    }

    // MARK: - Annex-B parsing

    private func feed(_ data: Data) {
        buf.append(contentsOf: data)
        let n = buf.count
        var nalStart = -1
        var i = 0
        while i + 2 < n {
            if buf[i] == 0, buf[i + 1] == 0, buf[i + 2] == 1 {
                if nalStart >= 0 {
                    // Trailing zeros belong to the next 4-byte start code (or are trailing_zero bytes).
                    var end = i
                    while end > nalStart, buf[end - 1] == 0 { end -= 1 }
                    if end > nalStart { handleNAL(buf[nalStart..<end]) }
                }
                nalStart = i + 3
                i += 3
            } else {
                i += 1
            }
        }
        // shortcut: a NAL is complete only when the next start code arrives, so each frame shows ~1 frame (16 ms) late; fine for desktop, revisit if we add length-prefixed framing on the PC side.
        if nalStart >= 0 {
            buf.removeFirst(nalStart - 3)
        } else if buf.count > (1 << 20) {
            buf.removeAll() // 1 MB with no start code: not H.264, drop it
        }
    }

    private func handleNAL(_ nal: ArraySlice<UInt8>) {
        let type = nal[nal.startIndex] & 0x1F
        switch type {
        case 7:
            flushPending()
            sps = Array(nal)
        case 8:
            flushPending()
            pps = Array(nal)
            makeFormatIfChanged()
        case 1, 5:
            // first_mb_in_slice == 0 (ue(v) "1" bit) starts a new picture; x264 zerolatency sends several slices per picture.
            if nal.count > 1, nal[nal.startIndex + 1] & 0x80 != 0 { flushPending() }
            let len = UInt32(nal.count)
            pending.append(contentsOf: [UInt8(len >> 24), UInt8((len >> 16) & 0xFF), UInt8((len >> 8) & 0xFF), UInt8(len & 0xFF)])
            pending.append(contentsOf: nal)
            if type == 5 { pendingIsIDR = true }
        default:
            break // AUD, SEI, filler: not needed for display
        }
    }

    private func makeFormatIfChanged() {
        guard !sps.isEmpty, !pps.isEmpty, sps != fmtSPS || pps != fmtPPS else { return }
        var out: CMFormatDescription?
        let status: OSStatus = sps.withUnsafeBufferPointer { s in
            pps.withUnsafeBufferPointer { p -> OSStatus in
                let ptrs: [UnsafePointer<UInt8>] = [s.baseAddress!, p.baseAddress!]
                let sizes: [Int] = [s.count, p.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault,
                    parameterSetCount: 2,
                    parameterSetPointers: ptrs,
                    parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4,
                    formatDescriptionOut: &out
                )
            }
        }
        if status == noErr, let out = out {
            format = out
            fmtSPS = sps
            fmtPPS = pps
        }
    }

    private func flushPending() {
        defer {
            pending.removeAll(keepingCapacity: true)
            pendingIsIDR = false
        }
        guard !pending.isEmpty, let fmt = format else { return }
        if waitingForIDR {
            guard pendingIsIDR else { return } // P-frames before the first keyframe can't decode
            waitingForIDR = false
        }
        guard let sample = makeSample(pending, fmt) else { return }
        if !displayLayer.enqueueLive(sample) { waitingForIDR = true; return }
        if !showingVideo {
            showingVideo = true
            setStatus(nil)
        }
    }

    private func makeSample(_ bytes: [UInt8], _ fmt: CMVideoFormatDescription) -> CMSampleBuffer? {
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: bytes.count,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: bytes.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
        ) == kCMBlockBufferNoErr, let block = block else { return nil }

        let copied = bytes.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes.count)
        }
        guard copied == kCMBlockBufferNoErr else { return nil }

        var sample: CMSampleBuffer?
        var size = bytes.count
        guard CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: fmt,
            sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample
        ) == noErr, let sample = sample else { return nil }
        return sample
    }
}

/// Live display shared by PC Share and the VR right eye (ReplayKit frames).
extension AVSampleBufferDisplayLayer {
    /// Shows the frame the moment it decodes (live streams have no useful timestamps).
    /// Returns false after flushing a failed decoder, so a caller can wait for the next keyframe.
    func enqueueLive(_ sample: CMSampleBuffer) -> Bool {
        if let atts = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true), CFArrayGetCount(atts) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(atts, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue!).toOpaque()
            )
        }
        if #available(iOS 17.0, *) {
            let r = sampleBufferRenderer
            if r.status == .failed { r.flush(); return false }
            r.enqueue(sample)
        } else {
            if status == .failed { flush(); return false }
            enqueue(sample)
        }
        return true
    }

    /// Drops queued frames and blanks the layer.
    func clearLive() {
        if #available(iOS 17.0, *) {
            sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
        } else {
            flushAndRemoveImage()
        }
    }
}
