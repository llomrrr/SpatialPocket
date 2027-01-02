import AVFoundation
import MediaToolbox
import os
import simd

/// The app's own audio session. Web pages run theirs in WebKit's process, see `webSpatialJS`.
enum AppAudio {
    static func configure(recording: Bool) {
        let session = AVAudioSession.sharedInstance()
        do {
            if recording {
                try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker, .allowBluetooth])
            } else {
                try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            }
        } catch {
            NSLog("DeepIn: audio session not changed: \(error.localizedDescription)")
        }
    }
}

// MARK: - 8D sound for videos we play ourselves (AVPlayer)

/// One video's sound on its way from AVPlayer to the 3D mixer. While active, the player's own output is silenced and
/// the samples go through a small buffer instead; while inactive they pass through untouched.
final class SpatialVoice {
    private static let capacity = 32768
    private static let maxBacklog = 8192 // ~0.17 s: more than this would be audibly late

    // shortcut: a lock on two audio threads, held only for a short copy; switch to atomics if it ever crackles.
    private let lock = OSAllocatedUnfairLock()
    private var ring = [Float](repeating: 0, count: SpatialVoice.capacity)
    private var readAt = 0
    private var filled = 0
    private var primed = false
    private var active = false
    private var rate: Double = 0

    fileprivate var node: AVAudioSourceNode?

    /// 0 until the player has prepared its audio, or when the format isn't one we can read.
    fileprivate var sampleRate: Double {
        lock.lock()
        defer { lock.unlock() }
        return rate
    }

    fileprivate func setActive(_ on: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard on != active else { return }
        active = on
        filled = 0
        primed = false
    }

    /// nil when the tap can't be created; the video then simply plays in normal stereo.
    static func install(on item: AVPlayerItem, track: AVAssetTrack) -> SpatialVoice? {
        let voice = SpatialVoice()
        let info = Unmanaged.passRetained(voice) // released by `finalize`
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: info.toOpaque(),
            init: { _, clientInfo, storage in storage.pointee = clientInfo },
            finalize: { tap in Unmanaged<SpatialVoice>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release() },
            prepare: { tap, _, format in SpatialVoice.from(tap).prepare(format.pointee) },
            unprepare: nil,
            process: { tap, frames, _, list, framesOut, flagsOut in
                guard MTAudioProcessingTapGetSourceAudio(tap, frames, list, flagsOut, nil, framesOut) == noErr else { return }
                SpatialVoice.from(tap).take(list, frames: Int(framesOut.pointee))
            }
        )
        let params = AVMutableAudioMixInputParameters(track: track)
        // Xcode 26 imports the out-parameter as a managed object, older ones as Unmanaged.
        #if compiler(>=6.2)
        var tap: MTAudioProcessingTap?
        #else
        var tap: Unmanaged<MTAudioProcessingTap>?
        #endif
        let status = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap)
        guard status == noErr, let made = tap else {
            info.release()
            return nil
        }
        #if compiler(>=6.2)
        params.audioTapProcessor = made
        #else
        params.audioTapProcessor = made.takeRetainedValue()
        #endif
        let mix = AVMutableAudioMix()
        mix.inputParameters = [params]
        item.audioMix = mix
        return voice
    }

    private static func from(_ tap: MTAudioProcessingTap) -> SpatialVoice {
        Unmanaged<SpatialVoice>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    }

    private func prepare(_ f: AudioStreamBasicDescription) {
        let readable = f.mFormatFlags & kAudioFormatFlagIsFloat != 0 && f.mBitsPerChannel == 32
        lock.lock()
        rate = readable ? f.mSampleRate : 0
        lock.unlock()
    }

    /// Player's audio thread: mixes to mono (only mono sources are placed in 3D) and silences the original.
    private func take(_ list: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        lock.lock()
        defer { lock.unlock() }
        guard active, rate > 0, frames > 0, frames <= Self.capacity else { return }
        var channels = 0
        for b in buffers { channels += Int(b.mNumberChannels) }
        guard channels > 0 else { return }
        let gain = 1 / Float(channels)

        if filled + frames > Self.maxBacklog { // keep only the newest sound
            let drop = min(filled, filled + frames - Self.maxBacklog)
            readAt = (readAt + drop) % Self.capacity
            filled -= drop
        }
        var at = (readAt + filled) % Self.capacity
        for f in 0..<frames {
            var sum: Float = 0
            for b in buffers {
                guard let data = b.mData else { continue }
                let samples = data.assumingMemoryBound(to: Float.self)
                let n = Int(b.mNumberChannels)
                for c in 0..<n { sum += samples[f * n + c] }
            }
            ring[at] = sum * gain
            at = at + 1 == Self.capacity ? 0 : at + 1
        }
        filled += frames
        for b in buffers {
            if let data = b.mData { memset(data, 0, Int(b.mDataByteSize)) }
        }
    }

    /// 3D mixer's audio thread.
    fileprivate func render(_ list: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
        guard let out = UnsafeMutableAudioBufferListPointer(list).first?.mData?.assumingMemoryBound(to: Float.self) else { return }
        lock.lock()
        defer { lock.unlock() }
        if !primed && filled >= max(1024, frames) { primed = true }
        guard primed, filled >= frames else { // paused, or not enough yet
            primed = false
            for f in 0..<frames { out[f] = 0 }
            return
        }
        for f in 0..<frames {
            out[f] = ring[readAt]
            readAt = readAt + 1 == Self.capacity ? 0 : readAt + 1
        }
        filled -= frames
    }
}

/// Places each video's sound at its window with Apple's HRTF mixer. The listener stays at the origin and sources move
/// around it in head coordinates: same result as moving both, and web pages need exactly those numbers too.
final class SpatialAudioEngine {
    private let engine = AVAudioEngine()
    private let room = AVAudioEnvironmentNode()
    private var isWired = false
    private var voices = 0
    private var lastStart: TimeInterval = 0

    /// Once per frame, main thread. The player is silenced only while the 3D mixer really runs, so sound never disappears.
    func update(_ voice: SpatialVoice, at p: SIMD3<Float>, on: Bool, now: TimeInterval) {
        guard on else {
            voice.setActive(false)
            if engine.isRunning { engine.stop() }
            return
        }
        if voice.node == nil { connect(voice) }
        guard let node = voice.node else { return }
        // Calls, headphones and microphone changes stop the engine: bring it back, at most once a second.
        if !engine.isRunning, now - lastStart > 1 {
            lastStart = now
            try? engine.start()
        }
        node.position = AVAudio3DPoint(x: p.x, y: p.y, z: p.z)
        voice.setActive(engine.isRunning)
    }

    func remove(_ voice: SpatialVoice) {
        voice.setActive(false)
        guard let node = voice.node else { return }
        engine.detach(node)
        voice.node = nil // the node's render block holds the voice
        voices -= 1
        if voices == 0 { engine.stop() }
    }

    private func connect(_ voice: SpatialVoice) {
        guard let mono = AVAudioFormat(standardFormatWithSampleRate: voice.sampleRate, channels: 1), voice.sampleRate > 0 else { return }
        if !isWired {
            isWired = true
            engine.attach(room)
            engine.connect(room, to: engine.mainMixerNode, format: AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
            room.listenerPosition = AVAudio3DPoint(x: 0, y: 0, z: 0)
            room.listenerVectorOrientation = AVAudio3DVectorOrientation(forward: AVAudio3DVector(x: 0, y: 0, z: -1),
                                                                        up: AVAudio3DVector(x: 0, y: 1, z: 0))
            room.distanceAttenuationParameters.distanceAttenuationModel = .inverse
            room.distanceAttenuationParameters.referenceDistance = 1.65 // full volume at the default window distance
            room.distanceAttenuationParameters.maximumDistance = 20
            room.distanceAttenuationParameters.rolloffFactor = 1
        }
        let node = AVAudioSourceNode(format: mono) { _, _, frames, list in
            voice.render(list, frames: Int(frames))
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: room, format: mono)
        node.renderingAlgorithm = .HRTFHQ
        voice.node = node
        voices += 1
    }
}

// MARK: - 8D sound for web pages

/// Document-start script, main frame only. Swift calls `__spPlace(x, y, z, on, mix)` with the window's place in head coordinates.
///
/// Attaching a media element to Web Audio can't be undone, and an element the page may not read goes silent, so this
/// decides before attaching and leaves everything else playing normally. In particular iOS never hands streamed media
/// (MSE and HLS: YouTube, YouTube Music, most big sites) to Web Audio: webkit.org/b/266922, webkit.org/b/180696.
let webSpatialJS = """
(function(){
  if (window.__spPlace) return;
  var ctx = null, panner = null, nodes = [], on = false, mix = false, blocked = false;
  try { blocked = sessionStorage.getItem('spNoSpatial') === '1'; } catch(_){}

  function src(v){ return v.currentSrc || v.src || ''; }
  function isFile(v){ return !v.srcObject && !v.mediaKeys && /^https?:/i.test(src(v)) && !/\\.m3u8([?#]|$)/i.test(src(v)); }
  function readable(v){
    if (!isFile(v)) return Promise.resolve(false);
    if (v.crossOrigin !== null) return Promise.resolve(true); // it loaded, so the server allowed this page
    if (new URL(src(v)).origin !== location.origin) return Promise.resolve(false);
    // Same site, but it may redirect elsewhere or be a stream without the usual extension.
    return fetch(src(v), {method:'HEAD', mode:'same-origin'}).then(function(r){
      return r.ok && !/mpegurl/i.test(r.headers.get('content-type') || '');
    }, function(){ return false; });
  }
  function wire(n){ n.disconnect(); n.connect(on ? panner : ctx.destination); }
  function wake(){ if (ctx && ctx.state !== 'running') ctx.resume().catch(function(){}); }
  function context(){
    if (ctx) return;
    ctx = new AudioContext();
    panner = ctx.createPanner();
    panner.panningModel = 'HRTF';
    panner.distanceModel = 'inverse';
    panner.refDistance = 1.65;
    panner.maxDistance = 20;
    panner.connect(ctx.destination);
    ctx.onstatechange = scan;
  }
  function route(v){
    if (!on || blocked || v.__spNode || v.__spBusy || v.paused) return;
    v.__spBusy = true;
    var s = src(v);
    readable(v).then(function(ok){
      if (!ok || !on || v.__spNode || src(v) !== s) return;
      context();
      if (ctx.state !== 'running') { wake(); return; } // a sleeping context would mute the page; scan() tries again
      v.__spNode = ctx.createMediaElementSource(v);
      nodes.push(v.__spNode);
      wire(v.__spNode);
      window.webkit.messageHandlers.spatialAudio.postMessage('routed');
    }).catch(function(){}).then(function(){ v.__spBusy = false; });
  }
  function scan(){ document.querySelectorAll('video, audio').forEach(route); }

  document.addEventListener('playing', function(e){ if (nodes.length) wake(); route(e.target); }, true);
  // An attached element that moves on to a file this page may not read would stay silent for good: start the page over without 8D.
  document.addEventListener('loadedmetadata', function(e){
    var v = e.target;
    if (!v.__spNode || !isFile(v)) return;
    readable(v).then(function(ok){
      if (ok) return;
      sessionStorage.setItem('spNoSpatial', '1');
      location.reload();
    }).catch(function(){});
  }, true);

  window.__spPlace = function(x, y, z, wantOn, wantMix){
    if (wantMix !== mix) {
      mix = wantMix;
      if (navigator.audioSession) navigator.audioSession.type = mix ? 'ambient' : 'auto';
    }
    if (wantOn !== on) {
      on = wantOn;
      nodes.forEach(wire);
      if (on) scan();
    }
    if (!nodes.length) return;
    wake();
    var t = ctx.currentTime;
    panner.positionX.setTargetAtTime(x, t, 0.04);
    panner.positionY.setTargetAtTime(y, t, 0.04);
    panner.positionZ.setTargetAtTime(z, t, 0.04);
  };
})();
"""
