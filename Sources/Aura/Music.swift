import AppKit
import AVFoundation
import Combine
import UniformTypeIdentifiers

@MainActor final class MusicModel: ObservableObject {
    @Published var title = ""
    @Published var artist = ""
    @Published var source = ""
    @Published var artwork: NSImage? {
        didSet {
            guard let artwork, let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:1,pixelsHigh:1,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:4,bitsPerPixel:32),
                  let context = NSGraphicsContext(bitmapImageRep:bitmap) else { return }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            context.imageInterpolation = .high
            artwork.draw(in:NSRect(x:0,y:0,width:1,height:1))
            NSGraphicsContext.restoreGraphicsState()
            halo = Color(nsColor:bitmap.colorAt(x:0,y:0) ?? .white)
        }
    }
    private(set) var halo = Color.white
    @Published var duration = 0.0
    @Published var position = 0.0
    @Published var playing = false
    @Published var lyrics = ""
    @Published var local = false
    var available: Bool { !title.isEmpty }
    var liveLyric: String { lines.last(where: { $0.0 <= position })?.1 ?? "" }
    private var lines: [(Double,String)] = []
    private var stream: Process?
    private var timer: Timer?
    private var state: [String: Any] = [:]
    private var pollCount = 0
    private var polling = false
    private var appID = ""
    private var player: AVAudioPlayer?
    private var list = [URL]()
    private var subtitles = [URL]()
    private var index = 0
    private var seekTime = Date.distantPast
    private var resync: Task<Void,Never>?
    private var stamp = Date()
    private var rate = 1.0
    private var trackID = UUID()
    private var scripts: Bool { UserDefaults.standard.bool(forKey: "allowPlayerScripts") }
    private let executable: String? = [
        Bundle.main.resourceURL?.appendingPathComponent("Media/bin/media-control").path,
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/AURA/Media-0.9.1/bin/media-control").path,
        "/opt/homebrew/bin/media-control", "/usr/local/bin/media-control"
    ].compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0) }

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        timer?.tolerance = 0.1
        connect()
    }
    func stop() {
        timer?.invalidate()
        timer = nil
        disconnect()
        player?.stop()
        player = nil
        local = false
        reset()
    }
    private func tick() {
        let now = Date()
        defer { stamp = now }
        if let p = player {
            if playing, !p.isPlaying {
                if index + 1 < list.count { play(index + 1) }
                else { playing = false; position = duration; p.currentTime = 0 }
            } else if playing { position = p.currentTime }
            return
        }
        if playing { position = clamp(position + rate * now.timeIntervalSince(stamp)) }
        if stream == nil {
            pollCount += 1
            if !scripts && !appID.isEmpty { reset() }
            if pollCount % 5 == 1 && scripts { poll() }
            if pollCount % 120 == 0 { connect() }
        }
    }
    private func clamp(_ s: Double) -> Double {
        s.isFinite ? max(0, duration > 0 ? min(s, duration) : s) : 0
    }
    private func reset() {
        resync?.cancel()
        seekTime = .distantPast
        trackID = UUID()
        title = ""; artist = ""; source = ""; artwork = nil
        duration = 0; position = 0; playing = false; appID = ""
        lyrics = ""; lines = []; rate = 1
    }
    private func disconnect() {
        if let p = stream, p.isRunning { p.terminate() }
        stream = nil
        state = [:]
    }
    // media-control emits one JSON object per event. Keep the reader off the UI thread.
    private func connect() {
        guard let path = executable, !local, stream == nil else { return }
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = ["stream", "--micros"]
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return }
        stream = p
        let reader = pipe.fileHandleForReading
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var pending = Data()
            while true {
                let bytes = reader.availableData
                if bytes.isEmpty { break }
                pending.append(bytes)
                while let end = pending.firstIndex(of: 10) {
                    let line = pending[..<end]
                    pending.removeSubrange(...end)
                    guard let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                          let fields = event["payload"] as? [String: Any] else { continue }
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.stream === p else { return }
                        self.receive(fields, diff: event["diff"] as? Bool == true)
                    }
                }
                if pending.count > 24_000_000 { p.terminate(); break }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.stream === p else { return }
                self.disconnect()
                self.reset()
            }
        }
    }
    private func receive(_ fields: [String:Any], diff: Bool) {
        if !diff { state.removeAll() }
        for (k,v) in fields {
            if v is NSNull { state.removeValue(forKey: k) } else { state[k] = v }
        }
        guard let name = state["title"] as? String, !name.isEmpty else { reset(); return }
        let id = (state["parentApplicationBundleIdentifier"] ?? state["bundleIdentifier"]) as? String ?? ""
        let performer = state["artist"] as? String ?? ""
        let changed = name != title || id != appID || performer != artist
        if changed {
            reset()
            title = name; artist = performer; appID = id
            source = NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.localizedName
                ?? id.components(separatedBy: ".").last ?? ""
        }
        if changed || !diff || fields["artworkData"] != nil {
            artwork = (state["artworkData"] as? String).flatMap { Data(base64Encoded: $0) }.flatMap { NSImage(data: $0) }
        }
        playing = state["playing"] as? Bool ?? false
        rate = (state["playbackRate"] as? NSNumber)?.doubleValue ?? 1
        if rate <= 0 { rate = 1 }
        func time(_ key: String) -> Double { ((state[key] as? NSNumber)?.doubleValue ?? 0) / 1_000_000 }
        duration = max(0, time("durationMicros"))
        if changed || !diff || fields["elapsedTimeMicros"] != nil {
            if !changed && Date().timeIntervalSince(seekTime) < 1.1 { return }
            stamp = Date()
            let t = time("timestampEpochMicros")
            let delta = playing && t > 0 && fields["timestampEpochMicros"] != nil ? max(0, stamp.timeIntervalSince1970 - t) * rate : 0
            position = clamp(time("elapsedTimeMicros") + delta)
        }
    }
    private func command(_ args: [String], _ action: String, key: Int?) {
        let path: String
        let arguments: [String]
        let usesMediaControl: Bool
        if stream != nil, let executable {
            path = executable
            arguments = args
            usesMediaControl = true
        } else if scripts && ["com.apple.Music","com.spotify.client"].contains(appID) {
            path = "/usr/bin/osascript"
            arguments = ["-e", "tell application id \"\(appID)\" to \(action)"]
            usesMediaControl = false
        } else {
            guard let key else { return }
            for flag in [0xA00,0xB00] {
                NSEvent.otherEvent(with: .systemDefined, location: .zero,
                    modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(flag)),
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0,
                    context: nil, subtype: 8, data1: (key << 16) | flag, data2: -1)?
                    .cgEvent?.post(tap: .cghidEventTap)
            }
            return
        }
        let track = trackID
        let wasPlaying = playing
        commandRevision += 1
        let revision = commandRevision
        Task { [weak self] in
            for attempt in 0..<3 {
                guard let self, self.commandRevision == revision,
                      self.trackID == track, !self.local,
                      args.first != "toggle-play-pause" || self.playing == wasPlaying else { return }
                let shouldRetry = await Task.detached(priority: .userInitiated) {
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: path)
                    process.arguments = arguments
                    process.standardOutput = FileHandle.nullDevice
                    process.standardError = FileHandle.nullDevice
                    do { try process.run() } catch { return true }
                    process.waitUntilExit()
                    // AppleScript errors can occur after the player receives the event.
                    return (usesMediaControl || args.first == "seek")
                        && process.terminationReason == .exit && process.terminationStatus != 0
                }.value
                guard shouldRetry, attempt < 2 else { return }
                try? await Task.sleep(for: .milliseconds(250 * (attempt + 1)))
            }
        }
    }
    private var commandRevision = 0

    func toggle() {
        if let p = player {
            if p.isPlaying {
                p.pause()
            } else {
                for _ in 0..<3 {
                    if p.play() { break }
                }
            }
            playing = p.isPlaying
        } else { command(["toggle-play-pause"], "playpause", key: 16) }
    }
    func previous() {
        if local { play((index + list.count - 1) % list.count) }
        else { command(["previous-track"], "previous track", key: 18) }
    }
    func next() {
        if local { play((index + 1) % list.count) }
        else { command(["next-track"], "next track", key: 17) }
    }
    func seek(_ seconds: Double) {
        guard duration > 0 && seconds.isFinite else { return }
        let time = clamp(seconds)
        if let p = player { p.currentTime = time }
        else {
            let value = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), time)
            command(["seek",value], "set player position to \(value)", key: nil)
        }
        stamp = Date(); position = time
        seekTime = stamp
        resync?.cancel()
        guard !local, stream != nil, let path = executable else { return }
        let request = seekTime
        resync = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 1_200_000_000) } catch { return }
            let data = await Task.detached(priority:.utility) { () -> Data in
                let p = Process(), pipe = Pipe()
                p.executableURL = URL(fileURLWithPath:path)
                p.arguments = ["get","--micros"]
                p.standardOutput = pipe
                p.standardError = FileHandle.nullDevice
                do { try p.run() } catch { return Data() }
                return pipe.fileHandleForReading.readDataToEndOfFile()
            }.value
            guard let self, !Task.isCancelled, request == self.seekTime, !self.local,
                  let fields = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
                  fields["title"] as? String == self.title, fields["elapsedTimeMicros"] != nil else { return }
            self.receive(fields,diff:false)
        }
    }
    // Public per-player API fallback, only after the user opts in.
    private func poll() {
        guard !polling else { return }
        let ids = ["com.apple.Music", "com.spotify.client"].filter {
            !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty
        }
        guard !ids.isEmpty else { if available { reset() }; return }
        polling = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var selection: [String:String] = [:]
            for id in ids {
                let source = """
                with timeout of 2 seconds
                    tell application id "\(id)"
                        if player state is stopped then return ""
                        set d to ASCII character 31
                        set t to current track
                        return (name of t) & d & (artist of t) & d & (duration of t as text) & d & (player position as text) & d & (player state as text)
                    end tell
                end timeout
                """
                let p = Process(), pipe = Pipe()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                p.arguments = ["-e",source]; p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
                do { try p.run() } catch { continue }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                let values = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines).components(separatedBy: "\u{1f}")
                if values.count != 5 { continue }
                selection = ["id":id,"title":values[0],"artist":values[1],"duration":values[2],"pos":values[3],"status":values[4]]
                if values[4] == "playing" { break }
            }
            let result = selection
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.polling = false
                guard self.scripts, !self.local, self.stream == nil, self.timer != nil else { return }
                guard let id = result["id"], let name = result["title"] else { self.reset(); return }
                if name != self.title || id != self.appID { self.reset() }
                self.title = name; self.artist = result["artist"] ?? ""; self.appID = id
                self.source = id == "com.apple.Music" ? "Music" : "Spotify"
                self.playing = result["status"] == "playing"
                self.duration = (Double((result["duration"] ?? "").replacingOccurrences(of: ",", with: ".")) ?? 0) / (id == "com.apple.Music" ? 1 : 1000)
                guard Date().timeIntervalSince(self.seekTime) >= 1.1 else { return }
                self.position = self.clamp(Double((result["pos"] ?? "").replacingOccurrences(of: ",", with: ".")) ?? 0)
                self.stamp = Date()
            }
        }
    }
    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.audio, UTType(filenameExtension: "lrc") ?? .plainText]
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [weak self] response in
            if response == .OK { self?.load(panel.urls) }
        }
    }
    func load(_ urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        let subs = files.filter { $0.pathExtension.lowercased() == "lrc" }
        let audio = files.filter { UTType(filenameExtension: $0.pathExtension)?.conforms(to: .audio) == true }
        if audio.isEmpty {
            if let u = subs.first, available { readLyrics(u) }
            return
        }
        list = audio; subtitles = subs
        play(0)
    }
    func releaseLocal() {
        guard local else { return }
        player?.stop(); player = nil; local = false
        list = []; subtitles = []
        reset()
        connect()
    }
    private func play(_ i: Int) {
        guard list.indices.contains(i) else { return }
        let url = list[i]
        guard let p = try? AVAudioPlayer(contentsOf: url) else {
            NSSound.beep()
            if local { releaseLocal() }
            return
        }
        disconnect()
        player?.stop(); reset()
        local = true; player = p; index = i
        title = url.deletingPathExtension().lastPathComponent
        source = "AURA"; duration = p.duration; playing = p.play()
        let name = title
        if let sub = subtitles.first(where: { $0.deletingPathExtension().lastPathComponent == name }) ??
            (list.count == 1 ? subtitles.first : nil) { readLyrics(sub) }
        let id = trackID
        Task { [weak self] in
            let asset = AVURLAsset(url: url)
            guard let metadata = try? await asset.load(.commonMetadata) else { return }
            for item in metadata {
                if item.commonKey == .commonKeyArtwork, let data = try? await item.load(.dataValue),
                   let self, self.trackID == id { self.artwork = NSImage(data: data) }
                if item.commonKey == .commonKeyTitle, let value = try? await item.load(.stringValue),
                   let self, self.trackID == id { self.title = value }
                if item.commonKey == .commonKeyArtist, let value = try? await item.load(.stringValue),
                   let self, self.trackID == id { self.artist = value }
            }
            if let text = try? await asset.load(.lyrics), let self, self.trackID == id, self.lyrics.isEmpty {
                self.parseLyrics(text)
            }
        }
    }
    private func readLyrics(_ url: URL) {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 1_000_000,
              let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        parseLyrics(text)
    }
    private func parseLyrics(_ raw: String) {
        var timed: [(Double,String)] = []
        for row in raw.split(whereSeparator: \.isNewline) {
            var fragment = row
            var times = [Double]()
            while fragment.first == "[", let end = fragment.firstIndex(of: "]") {
                let pair = fragment[fragment.index(after: fragment.startIndex)..<end].split(separator: ":")
                fragment = fragment[fragment.index(after: end)...]
                if pair.count == 2, let m = Double(pair[0]), let s = Double(pair[1]), m.isFinite, s.isFinite {
                    times.append(m * 60 + s)
                }
            }
            let text = fragment.trimmingCharacters(in: .whitespaces)
            for time in times { timed.append((time,text)) }
        }
        lines = timed.sorted { $0.0 < $1.0 }
        lyrics = lines.isEmpty ? raw : lines.map { $0.1 }.joined(separator: "\n")
    }
}

import SwiftUI

@MainActor struct MusicPane: View {
    @ObservedObject var model: MusicModel
    @AppStorage("english") private var english = false
    @State private var showText = false
    @State private var drag: Double?
    private var color: Color { Color.white }
    private func time(_ seconds: Double) -> String {
        let t = Int(max(0,min(999999,seconds)))
        return String(format:"%d:%02d",t/60,t%60)
    }
    @AppStorage("glow") private var glow = true
    private var cover: some View {
        ZStack {
            if let image = model.artwork {
                if glow {
                    RoundedRectangle(cornerRadius:15,style:.continuous)
                        .fill(model.halo).frame(width:80,height:80)
                        .blur(radius:11).opacity(0.68).allowsHitTesting(false)
                }
                Image(nsImage:image).resizable().scaledToFill().frame(width:80,height:80)
                    .clipShape(RoundedRectangle(cornerRadius:15,style:.continuous))
            } else {
                RoundedRectangle(cornerRadius:15,style:.continuous)
                    .fill(LinearGradient(colors:[color.opacity(0.25),.white.opacity(0.06)],startPoint:.topLeading,endPoint:.bottomTrailing))
                Image(systemName:"music.note").font(.system(size:32,weight:.medium)).foregroundStyle(color)
            }
        }.frame(width:80,height:80)
    }
    private func control(_ symbol: String,_ label: String,_ action: @escaping () -> Void) -> some View {
        Button(action:action) {
            Image(systemName:symbol).frame(width:28,height:28).contentShape(Rectangle())
        }.help(label).accessibilityLabel(label)
    }
    private var playback: some View {
        HStack(spacing: 13) {
            control("backward.fill",english ? "Previous" : "Назад",model.previous)
            Button(action:model.toggle) {
                Image(systemName:model.playing ? "pause.fill" : "play.fill")
                    .frame(width:37,height:37).foregroundStyle(.black).background(.white,in:Circle())
            }.help(english ? "Play / pause" : "Пуск / пауза")
            control("forward.fill",english ? "Next" : "Дальше",model.next)
            Spacer()
            if model.local {
                control("arrow.uturn.backward.circle",english ? "Return to system player" : "Вернуться к системному плееру",model.releaseLocal)
            }
            if !model.lyrics.isEmpty {
                control("quote.bubble",english ? "Lyrics" : "Текст песни") { showText.toggle() }
                    .foregroundStyle(showText ? color : .white)
            }
        }.buttonStyle(.plain).font(.system(size:17,weight:.medium))
    }
    private var timeline: some View {
        HStack(spacing:8) {
            Text(time(drag ?? model.position)).frame(width:52,alignment:.trailing)
            Slider(value:Binding(get:{ drag ?? model.position },set:{ drag = $0 }),
                   in:0...max(1,model.duration),onEditingChanged:{ editing in
                if !editing, let value = drag { model.seek(value); drag = nil }
            }).controlSize(.small).disabled(model.duration <= 0)
            Text(time(model.duration)).frame(width:52,alignment:.leading)
        }.transaction { $0.animation = nil }.monospacedDigit().font(.system(size:11)).foregroundStyle(.secondary).tint(color)
    }
    var body: some View {
        VStack(spacing:10) {
            HStack(spacing:20) {
                cover.padding(.leading,14)
                VStack(alignment:.leading,spacing:6) {
                    if showText && !model.lyrics.isEmpty {
                        ScrollView {
                            Text(model.lyrics).font(.system(size:14,weight:.medium))
                                .frame(maxWidth:.infinity,alignment:.leading).textSelection(.enabled)
                        }.frame(height:40)
                    } else {
                        Text(model.available ? model.title : (english ? "Nothing playing" : "Музыка на паузе"))
                            .font(.system(size:19,weight:.semibold)).lineLimit(1)
                        Text(model.available ? [model.artist,model.source].filter { !$0.isEmpty }.joined(separator:"  ·  ")
                             : (english ? "Start playback" : "Запусти воспроизведение"))
                            .font(.system(size:13)).lineLimit(1).foregroundStyle(.secondary)
                    }
                    playback
                }
            }
            timeline
            if !model.liveLyric.isEmpty {
                Text(model.liveLyric).lineLimit(1).font(.system(size:12,weight:.medium)).foregroundStyle(color)
            }
        }.frame(width:426,height:151)
         .onChange(of:model.title) { _,_ in showText = false; drag = nil }
    }
}
