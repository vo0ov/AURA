import SwiftUI
import AppKit
import ServiceManagement
import UniformTypeIdentifiers

private let accent = Color.white
private let widgets = ["showMusic","showShelf","showTimer","showSystem"]
private let symbols = ["music.note","tray.fill","timer","waveform.path.ecg","gearshape.fill"]
private let widgetNames = [["Музыка","Полка","Время","Система","Настройки"],["Music","Shelf","Time","System","Settings"]]
private let defaults = UserDefaults.standard
private func tr(_ ru: String, _ en: String) -> String { defaults.bool(forKey: "english") ? en : ru }
private func name(_ i: Int) -> String { widgetNames[defaults.bool(forKey:"english") ? 1 : 0][i] }
private func enabled(_ i: Int) -> Bool { widgets.indices.contains(i) && defaults.bool(forKey: widgets[i]) }
private func firstTab() -> Int { widgets.indices.first(where: enabled) ?? 0 }

@MainActor private final class FocusClock: ObservableObject {
    @Published var mode = 0
    @Published var running = false
    @Published var resting = false
    @Published var seconds = 1500
    @Published var minutes = 25
    private var anchor = Date()
    private var paused: Double = 0
    private var timer: Timer?
    var finish: ((String) -> Void)?
    var total: Int { mode == 2 ? (resting ? 300 : 1500) : minutes * 60 }
    var active: Bool { running || paused > 0 }
    var text: String {
        let s = max(0,seconds)
        return s >= 3600 ? String(format:"%d:%02d:%02d",s/3600,s/60%60,s%60) : String(format:"%02d:%02d",s/60,s%60)
    }
    func reset(_ newMode: Int? = nil) {
        timer?.invalidate(); timer = nil
        if let m = newMode { mode = m }
        paused = 0; resting = false; running = false
        seconds = mode == 1 ? 0 : total
    }
    func toggle() {
        if running {
            tick()
            guard running else { return }
            paused = max(0,Date().timeIntervalSince(anchor))
            running = false
            timer?.invalidate(); timer = nil
        } else {
            anchor = Date().addingTimeInterval(-paused); running = true
            timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
            if let t = timer { RunLoop.main.add(t, forMode:.common) }
        }
    }
    func tick() {
        guard running else { return }
        let elapsed = max(0,Int(Date().timeIntervalSince(anchor)))
        let now = mode == 1 ? elapsed : max(0,total-elapsed)
        if seconds != now { seconds = now }
        guard now == 0, mode != 1 else { return }
        NSSound.beep()
        if mode == 2 {
            resting.toggle(); paused = 0; anchor = Date(); seconds = total
            finish?(resting ? tr("Перерыв · 5 мин","Break · 5 min") : tr("Фокус · 25 мин","Focus · 25 min"))
        } else {
            reset(); finish?(tr("Время вышло","Time’s up"))
        }
    }
}

private struct FocusPane: View {
    @ObservedObject var clock: FocusClock
    private var modes:[String] { [tr("Таймер","Timer"),tr("Секундомер","Stopwatch"),"Pomodoro"] }
    private func adjust(_ delta:Int) -> some View {
        Button {
            clock.minutes = min(180,max(1,clock.minutes + delta))
            clock.reset()
        } label: {
            Image(systemName:delta < 0 ? "minus" : "plus").frame(width:28,height:28).contentShape(Circle())
        }.disabled(clock.minutes + delta < 1 || clock.minutes + delta > 180)
    }
    var body: some View {
        VStack(spacing:9) {
            Menu {
                ForEach(modes.indices,id:\.self) { i in
                    Button(modes[i]) { if i != clock.mode { clock.reset(i) } }
                }
            } label: {
                HStack(spacing:6) {
                    Text(modes[clock.mode]).fontWeight(.medium)
                    Image(systemName:"chevron.down").font(.system(size:10,weight:.bold))
                }.padding(.horizontal,12).frame(height:26).background(.white.opacity(0.10),in:Capsule())
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            HStack(spacing:18) {
                Button { clock.reset() } label: {
                    Image(systemName:"arrow.counterclockwise").font(.system(size:18,weight:.medium))
                        .frame(width:46,height:46).background(.white.opacity(0.12),in:Circle())
                }.help(tr("Сброс","Reset"))
                Text(clock.text).font(.system(size:52,weight:.medium,design:.rounded))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6).frame(width:210)
                Button { clock.toggle() } label: {
                    Image(systemName:clock.running ? "pause.fill" : "play.fill")
                        .font(.system(size:18)).foregroundStyle(.black)
                        .frame(width:46,height:46).background(.white,in:Circle())
                }.help(clock.running ? tr("Пауза","Pause") : tr("Старт","Start"))
            }
            Group {
                if clock.mode == 0 && !clock.active {
                    HStack(spacing:7) {
                        adjust(-1)
                        Menu {
                            ForEach([1,5,10,15,25,30,45,60],id:\.self) { n in
                                Button(String(n) + tr(" мин"," min")) { clock.minutes = n; clock.reset() }
                            }
                        } label: {
                            Text(String(clock.minutes) + tr(" мин"," min")).monospacedDigit()
                        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        adjust(1)
                    }
                } else if clock.mode == 2 {
                    Text(clock.resting ? tr("Перерыв","Break") : tr("Фокус","Focus"))
                } else if clock.active && !clock.running { Text(tr("Пауза","Paused")) }
                else { Color.clear.frame(width:1) }
            }.frame(height:28).foregroundStyle(.secondary)
        }.buttonStyle(.plain).frame(width:426,height:151)
    }
}

@MainActor private final class IslandState: ObservableObject {
    @Published var opened = false
    @Published var slide: CGFloat = 0
    @Published var tab = 0
    @Published var notch: CGFloat = 190
    @Published var height: CGFloat = 36
    @Published var fullScreenInset: CGFloat = 0
    var topOffset: CGFloat { opened ? fullScreenInset : 0 }
    var headerHeight: CGFloat { fullScreenInset > 0 ? 16 : height }
    @Published var toast = ""
    @Published var symbol = ""
    @Published var progress = -1.0
    @Published var revision = 0
    let music: MusicModel
    let shelf: ShelfModel
    let system: SystemModel
    let clock: FocusClock
    init(shared: IslandState? = nil) {
        music = shared?.music ?? MusicModel()
        shelf = shared?.shelf ?? ShelfModel()
        system = shared?.system ?? SystemModel()
        clock = shared?.clock ?? FocusClock()
    }
    var dismissedAt = Date.distantPast
    private var toastTask: Task<Void,Never>?
    var hasStats: Bool { enabled(3) && !system.pins.isEmpty }
    var compact: CGFloat {
        if !toast.isEmpty { return notch + 218 }
        if hasStats { return notch + 204 }
        if enabled(2) && clock.active { return notch + (enabled(0) && music.playing ? 166 : 144) }
        if enabled(0) && music.playing { return notch + 82 }
        if enabled(1) && shelf.count > 0 { return notch + 74 }
        return notch
    }
    var width: CGFloat { max(compact, 466 * defaults.double(forKey:"width")) }
    var expandedHeight: CGFloat { headerHeight + 161 }
    func show(_ i: Int? = nil) {
        if let t = i, enabled(t) { tab = t }
        if !enabled(tab) { tab = firstTab() }
        opened = true
    }
    func close() { opened = false; dismissedAt = Date() }
    func move(_ delta: Int) {
        for i in 1...widgets.count {
            let t = (tab + delta*i + widgets.count) % widgets.count
            if enabled(t) { show(t); break }
        }
    }
    func event(_ icon: String, _ text: String, _ amount: Double, force: Bool = false) {
        guard force || defaults.bool(forKey:"events") else { return }
        symbol = icon; progress = amount; toast = text
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            if !Task.isCancelled { self?.toast = "" }
        }
    }
}

private struct IslandShape: Shape {
    var radius: CGFloat
    var animatableData: CGFloat { get { radius } set { radius = newValue } }
    func path(in rect: CGRect) -> Path {
        let lip: CGFloat = 9, w = rect.width, h = rect.height
        let r = min(radius, h - lip)
        var p = Path()
        p.move(to:.zero)
        p.addQuadCurve(to: CGPoint(x:lip,y:lip), control: CGPoint(x:lip,y:0))
        p.addLine(to: CGPoint(x:lip,y:h-r))
        p.addQuadCurve(to: CGPoint(x:lip+r,y:h), control: CGPoint(x:lip,y:h))
        p.addLine(to: CGPoint(x:w-lip-r,y:h))
        p.addQuadCurve(to: CGPoint(x:w-lip,y:h-r),control: CGPoint(x:w-lip,y:h))
        p.addLine(to: CGPoint(x:w-lip,y:lip))
        p.addQuadCurve(to: CGPoint(x:w,y:0),control: CGPoint(x:w-lip,y:0))
        p.closeSubpath()
        return p
    }
}

private struct Equalizer: View {
    @AppStorage("lowPower") var low = false
    @Environment(\.accessibilityReduceMotion) var reduce
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0/25.0,paused: low || reduce)) { context in
            HStack(spacing:2) {
                ForEach(0..<5,id:\.self) { i in
                    let phase = context.date.timeIntervalSinceReferenceDate * 6 + Double(i)*1.5
                    Capsule().fill(accent).frame(width:2.4,height:6 + 12 * abs(sin(phase)))
                }
            }
        }.frame(width:23,height:22)
    }
}

private struct Compact: View {
    @ObservedObject var state: IslandState
    @ObservedObject var clock: FocusClock
    @ObservedObject var music: MusicModel
    @ObservedObject var shelf: ShelfModel
    @ObservedObject var system: SystemModel
    @ViewBuilder private func stat(_ index:Int) -> some View {
        if system.pins.indices.contains(index) {
            let key = system.pins[index]
            let icons = ["CPU":"cpu","GPU":"display","RAM":"memorychip","SSD":"internaldrive","TCHP":"thermometer.medium","BAT":"battery.75"]
            HStack(spacing:4) {
                Image(systemName:icons[key] ?? "gauge.medium").font(.system(size:12,weight:.medium))
                Text(system.value(key)).monospacedDigit()
            }.lineLimit(1).minimumScaleFactor(0.8).help(key).accessibilityLabel(key + " " + system.value(key))
        }
    }
    var body: some View {
        let edge = max(0,(state.compact-state.notch)/2)
        HStack(spacing:0) {
            Group {
                if !state.toast.isEmpty {
                    HStack(spacing:8) {
                        Image(systemName:state.symbol).foregroundStyle(accent)
                        if state.progress >= 0 {
                            ProgressView(value:min(1,state.progress)).tint(accent).frame(width:54)
                        }
                    }
                } else if state.hasStats {
                    HStack(spacing:5) {
                        if enabled(0) && music.playing, let art = music.artwork {
                            Image(nsImage:art).resizable().scaledToFill().frame(width:19,height:19).clipShape(RoundedRectangle(cornerRadius:4))
                        }
                        stat(0)
                    }.padding(.horizontal,6)
                } else if enabled(0) && music.playing {
                    if let art = music.artwork {
                        Image(nsImage:art).resizable().aspectRatio(contentMode:.fill).frame(width:22,height:22).clipShape(RoundedRectangle(cornerRadius:5))
                    } else { Image(systemName:"music.note").foregroundStyle(accent) }
                } else if enabled(2) && clock.active {
                    Image(systemName:clock.running ? "timer" : "pause.fill").foregroundStyle(accent)
                } else if enabled(1) && shelf.count > 0 {
                    Image(systemName:"tray.fill").foregroundStyle(accent)
                }
            }.frame(width:edge)
            Color.clear.frame(width:state.notch)
            Group {
                if !state.toast.isEmpty {
                    Text(state.toast).font(.system(size:11,weight:.medium)).lineLimit(2).minimumScaleFactor(0.75).padding(.horizontal,4)
                } else if state.hasStats {
                    if enabled(2) && clock.active { Text(clock.text) }
                    else if system.pins.count > 1 { stat(1) }
                    else if enabled(0) && music.playing { Equalizer() }
                    else { Image(systemName:"waveform.path.ecg") }
                } else if enabled(2) && clock.active {
                    Text(clock.text).font(.system(size:13,weight:.semibold,design:.rounded)).monospacedDigit().foregroundStyle(accent)
                } else if enabled(0) && music.playing { Equalizer() }
                else if enabled(1) && shelf.count > 0 { Text("\(shelf.count)").font(.headline) }
            }.frame(width:edge)
        }.font(.system(size:12,weight:.semibold,design:.rounded)).monospacedDigit().frame(width:state.compact,height:state.height).clipped()
    }
}

private struct IslandView: View {
    @ObservedObject var state: IslandState
    @ObservedObject var clock: FocusClock
    @ObservedObject var music: MusicModel
    @ObservedObject var shelf: ShelfModel
    @ObservedObject var system: SystemModel
    @AppStorage("english") var english = false
    @AppStorage("width") var width = 1.0
    @AppStorage("radius") var radius = 24.0
    @AppStorage("opacity") var opacity = 1.0
    @AppStorage("speed") var speed = 1.0
    @AppStorage("bounce") var bounce = 0.18
    @Environment(\.accessibilityReduceMotion) var reduce
    @State private var dragging = false
    var motion: Animation {
        reduce ? .linear(duration:0.05) : .spring(response:0.42/speed,dampingFraction:1-bounce)
    }
    var body: some View {
        let w = state.opened ? state.width : state.compact
        let h = state.opened ? state.expandedHeight : state.height
        let shape = IslandShape(radius:state.opened ? radius : 11)
        ZStack(alignment:.top) {
            shape.fill(.black.opacity(state.opened ? opacity : 1))
                .shadow(color: .black.opacity(state.opened ? 0.40 : 0),radius:13,y:7)
            if state.opened {
                VStack(spacing:0) {
                    Color.clear.frame(height:state.headerHeight)
                    ZStack {
                        switch state.tab {
                        case 0: MusicPane(model:music)
                        case 1: ShelfPane(model:shelf, isTargeted:dragging)
                        case 2: FocusPane(clock:clock)
                        case 3: SystemPane(model:state.system)
                        default: EmptyView()
                        }
                    }
                    .frame(width:426,height:151)
                    .scaleEffect(min(1,width))
                    .id(state.tab)
                    .transition(.opacity)
                }
                .frame(width:w-18)
                .transition(.opacity.combined(with:.scale(scale:0.91,anchor:.top)))
            } else {
                Compact(state:state,clock:clock,music:music,shelf:shelf,system:system)
                    .contentShape(Rectangle())
                    .onTapGesture(count:2) { if enabled(0) { music.toggle() } }
                    .onTapGesture { state.show() }
            }
        }
        .frame(width:w+18,height:h,alignment:.top)
        .clipShape(shape)
        .offset(y:state.slide)
        .shadow(color:.black.opacity(state.opened ? 0.28 : 0),radius:12,y:5)
        .contentShape(shape)
        .onDrop(of:[UTType.fileURL],isTargeted:$dragging) { items in
            guard enabled(1) else { return false }
            state.show(1)
            return shelf.accept(items)
        }
        .onChange(of:dragging) { _, active in
            if active && enabled(1) { state.show(1) }
        }
        .padding(.top,state.topOffset)
        .animation(motion,value:w)
        .animation(motion,value:state.opened)
        .animation(.easeInOut(duration:0.16),value:state.tab)
        .foregroundStyle(.white).tint(accent).preferredColorScheme(.dark)
        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
    }
}

private struct SettingsSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label
            Spacer()
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
    }
}

private struct PrefToggle: View {
    @AppStorage var value: Bool
    let label: String
    init(_ key: String,_ label: String) {
        self.label = label
        _value = AppStorage(wrappedValue:defaults.bool(forKey:key),key)
    }
    var body: some View { Toggle(label,isOn:$value) }
}
private struct PrefSlider: View {
    @AppStorage var value: Double
    let label: String
    let range: ClosedRange<Double>
    private var reading: String {
        switch range {
        case 0...1: return String(Int((value * 1000).rounded())) + tr(" мс"," ms")
        case 12...36: return String(Int(value.rounded())) + " pt"
        default: return String(Int((value * 100).rounded())) + "%"
        }
    }
    init(_ key: String,_ label: String,_ range: ClosedRange<Double>) {
        self.label = label; self.range = range
        _value = AppStorage(wrappedValue:defaults.double(forKey:key),key)
    }
    var body: some View {
        HStack {
            Text(label).frame(width:118,alignment:.leading)
            Slider(value:$value,in:range)
            Text(reading).monospacedDigit().foregroundStyle(.secondary).frame(width:65,alignment:.trailing)
        }
    }
}
@MainActor private final class SettingsNavigation: ObservableObject {
    @Published var page = 0
    private var distance: CGFloat = 0
    private var switched = false
    private var lastEvent: TimeInterval = 0

    func consume(_ event: NSEvent) -> Bool {
        guard event.type == .scrollWheel || event.type == .swipe else { return false }
        let swipe = event.type == .swipe
        let x = swipe ? event.deltaX * 60 : event.scrollingDeltaX
        let y = swipe ? event.deltaY * 60 : event.scrollingDeltaY
        guard abs(x) > abs(y) else { return false }
        guard swipe || event.momentumPhase.isEmpty else { return true }
        if swipe || event.phase.contains(.began) || event.timestamp - lastEvent > 0.22 {
            distance = 0
            switched = false
        }
        lastEvent = event.timestamp
        distance += x
        if !switched && abs(distance) >= 38 {
            page = min(2, max(0, page + (distance < 0 ? 1 : -1)))
            switched = true
        }
        return true
    }
}

private struct PreferencesView: View {
    @ObservedObject var navigation: SettingsNavigation
    @AppStorage("english") private var english = false
    @AppStorage("hover") private var hover = true
    @AppStorage("showMusic") private var music = true
    @State private var launch = SMAppService.mainApp.status == .enabled
    @State private var launchError = ""
    @Namespace private var selection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var titles: [String] {
        english ? ["General","Widgets","Appearance"] : ["Основные","Виджеты","Оформление"]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(titles[navigation.page])
                .font(.system(size: 25, weight: .bold, design: .rounded))
                .padding(.leading, 5)
            VStack(spacing: 12) {
                switch navigation.page {
                case 0:
                    group {
                        Toggle(tr("Открывать при наведении","Open on hover"), isOn: $hover)
                        if hover {
                            PrefSlider("delay", tr("Задержка","Delay"), 0...1)
                        }
                        PrefToggle("hideGames", tr("Скрывать в играх","Hide in games"))
                    }
                    group {
                        Toggle(tr("Запускать при входе","Launch at login"),
                               isOn: Binding(get: { launch }, set: setLaunchAtLogin))
                        PrefToggle("lowPower", tr("Энергосбережение","Low power"))
                        HStack {
                            Text(tr("Язык","Language"))
                            Spacer()
                            Picker("Language", selection: $english) {
                                Text("Русский").tag(false)
                                Text("English").tag(true)
                            }.labelsHidden().fixedSize()
                        }
                    }
                    if !launchError.isEmpty {
                        Text(launchError).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            .help(launchError)
                    }
                case 1:
                    group {
                        ForEach(widgets.indices, id: \.self) { index in
                            HStack {
                                Image(systemName: symbols[index]).frame(width: 23)
                                PrefToggle(widgets[index], widgetNames[english ? 1 : 0][index])
                            }
                        }
                    }
                    group {
                        PrefToggle("events",tr("Системные события","System events"))
                        if music {
                            PrefToggle("allowPlayerScripts",tr("Управление Music и Spotify","Control Music and Spotify"))
                        }
                    }
                default:
                    group {
                        PrefSlider("opacity",tr("Непрозрачность","Opacity"),0.25...1)
                    }
                    group {
                        PrefSlider("width",tr("Ширина","Width"),0.90...1.25)
                        PrefSlider("radius",tr("Скругление","Corner radius"),12...36)
                    }
                }
            }
            .id(navigation.page)
            .transition(.opacity)
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                ForEach(0..<3, id: \.self) { index in
                    let active = navigation.page == index
                    Button { navigation.page = index } label: {
                        VStack(spacing: 4) {
                            Image(systemName: ["gearshape.fill","square.grid.2x2.fill","circle.lefthalf.filled"][index])
                                .font(.system(size: 17))
                            Text(titles[index]).font(.system(size: 11, weight: .semibold))
                        }
                        .frame(maxWidth: .infinity).frame(height: 50)
                        .foregroundStyle(active ? Color.black : Color.white.opacity(0.72))
                        .background {
                            if active {
                                Capsule().fill(.white).matchedGeometryEffect(id: "tab", in: selection)
                            }
                        }
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
                }
            }
            .padding(5)
            .background(.white.opacity(0.105), in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.10)).allowsHitTesting(false))
            .simultaneousGesture(DragGesture(minimumDistance: 12).onEnded { drag in
                let x = drag.translation.width
                if abs(x) > 30 && abs(x) > abs(drag.translation.height) {
                    navigation.page = min(2, max(0, navigation.page + (x < 0 ? 1 : -1)))
                }
            })
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: navigation.page)
        .padding(.horizontal, 22).padding(.top, 12).padding(.bottom, 18)
        .frame(width: 434, height: 444, alignment: .topLeading)
        .background(Color.black)
        .foregroundStyle(.white)
        .toggleStyle(SettingsSwitch())
        .tint(.gray)
    }

    private func group<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 15) { content() }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Color(white: 0.09), in: RoundedRectangle(cornerRadius: 18))
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            launchError = SMAppService.mainApp.status == .requiresApproval
                ? tr("Разрешите запуск в системных настройках входа.", "Approve AURA in Login Items.") : ""
        } catch {
            launchError = error.localizedDescription
        }
        launch = SMAppService.mainApp.status == .enabled
    }
}

private final class NotchWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor private final class AuraDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let state = IslandState()
    var panel: NotchWindow!
    private let navigation = SettingsNavigation()
    var settings: NSWindow?
    var status: NSStatusItem!
    var hoverStart: Date?
    var lastInside = Date()
    var wheel = Date.distantPast
    var wheelDelta = 0.0
    var lastWheel = Date.distantPast
    var screen: NSScreen?
    private lazy var external = IslandState(shared:state)
    private var floating: NotchWindow!
    private var displays = [NSScreen]()
    private var target: NSScreen?
    private var candidate: NSScreen?
    private var entered = Date.distantPast
    private var lastExternal = Date.distantPast
    private var transition = 0

    private func makePanel(_ state:IslandState) -> NotchWindow {
        let panel = NotchWindow(contentRect:NSRect(x:0,y:0,width:648,height:304),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovable = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.level = .mainMenu + 3
        panel.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.stationary,.ignoresCycle]
        panel.ignoresMouseEvents = true
        let view = IslandView(state:state,clock:state.clock,music:state.music,shelf:state.shelf,system:state.system)
        let host = NSHostingView(rootView:view)
        host.sizingOptions = []
        panel.contentView = host
        return panel
    }

    private func reveal(on display:NSScreen, tab:Int? = nil) {
        transition += 1
        target = display
        lastExternal = Date().addingTimeInterval(tab == nil ? 0 : 2)
        external.show(tab)
        let end = NSPoint(x:round(display.frame.midX-floating.frame.width/2), y:display.frame.maxY-floating.frame.height)
        let motion = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        floating.ignoresMouseEvents = true
        floating.alphaValue = 0
        floating.setFrameOrigin(end)
        external.slide = motion ? -26 : 0
        floating.orderFrontRegardless()
        let token = transition
        DispatchQueue.main.async { [weak self] in
            guard let self, self.transition == token else { return }
            withAnimation(.easeOut(duration:0.2)) { self.external.slide = 0 }
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = motion ? 0.2 : 0
            floating.animator().alphaValue = 1
        }
    }

    private func dismissExternal(immediate:Bool = false) {
        target = nil
        candidate = nil
        transition += 1
        let token = transition
        floating.ignoresMouseEvents = true
        if immediate { floating.orderOut(nil); external.close(); return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.08
            floating.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.transition == token else { return }
                self.floating.orderOut(nil)
                self.external.close()
            }
        }
    }

    private func pollDisplays(_ now:Date, point:NSPoint = NSEvent.mouseLocation) {
        let pressed = NSEvent.pressedMouseButtons & 1 != 0
        if target != nil {
            let frame = floating.frame
            let depth = frame.maxY - point.y
            let inside = abs(point.x - frame.midX) <= external.width/2
                && depth >= 0 && depth <= external.expandedHeight
            if !pressed || floating.ignoresMouseEvents { floating.ignoresMouseEvents = !inside }
            if inside { lastExternal = now }
            // The menu bar can change visibleFrame while tracking the pointer.
            if !external.opened || (!inside && !pressed && NSApp.modalWindow == nil && now >= lastExternal) {
                dismissExternal()
            }
            return
        }
        guard defaults.bool(forKey:"hover"), let display = displays.first(where:{
            abs(point.x-$0.frame.midX) <= 90 && point.y <= $0.frame.maxY && point.y >= $0.frame.maxY-9
        }) else { candidate = nil; return }
        if candidate !== display { candidate = display; entered = now }
        if now.timeIntervalSince(entered) >= defaults.double(forKey:"delay") {
            reveal(on:display)
        }
    }

    var timer: Timer?
    var localMonitor: Any?
    var game = false
    var low = false
    var lastConfig = ""
    var nextCheck = Date.distantPast
    func applicationDidFinishLaunching(_ notification: Notification) {
        state.tab = firstTab()
        state.music.start()
        state.shelf.start()
        state.system.onEvent = { [weak self] icon, text, amount in self?.state.event(icon,text,amount) }
        state.clock.finish = { [weak self] text in self?.state.event("timer",text,-1,force:true) }
        state.system.start()
        status = NSStatusBar.system.statusItem(withLength:NSStatusItem.squareLength)
        status.button?.image = NSImage(systemSymbolName:"capsule.tophalf.filled",accessibilityDescription:"AURA") ?? NSImage(systemSymbolName:"capsule.fill",accessibilityDescription:"AURA")
        status.button?.toolTip = "AURA"
        let menu = NSMenu()
        menu.delegate = self
        menuNeedsUpdate(menu)
        status.menu = menu
        panel = makePanel(state)
        floating = makePanel(external)
        external.height = 16
        external.notch = 112
        external.tab = firstTab()
        position()
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(spaceChanged),name:NSWorkspace.activeSpaceDidChangeNotification,object:nil)
        NotificationCenter.default.addObserver(self,selector:#selector(position),name:NSApplication.didChangeScreenParametersNotification,object:nil)
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(changedApp),name:NSWorkspace.didActivateApplicationNotification,object:nil)
        changedApp()
        localMonitor = NSEvent.addLocalMonitorForEvents(matching:[.scrollWheel,.rightMouseDown,.keyDown,.swipe]) { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
        NotificationCenter.default.addObserver(self,selector:#selector(menuBegan),name:NSMenu.didBeginTrackingNotification,object:nil)
        NotificationCenter.default.addObserver(self,selector:#selector(menuEnded),name:NSMenu.didEndTrackingNotification,object:nil)
        beginPolling()
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(withTitle:name(4),action:#selector(preferences),keyEquivalent:",").target = self
        menu.addItem(withTitle:tr("Завершить AURA","Quit AURA"),action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
    }
    @objc func changedApp() {
        let url = NSWorkspace.shared.frontmostApplication?.bundleURL
        game = url.flatMap { Bundle(url:$0) }?.object(forInfoDictionaryKey:"LSApplicationCategoryType") as? String == "public.app-category.games"
    }
    @objc func position() {
        dismissExternal(immediate:true)
        let screens = NSScreen.screens
        screen = screens.first { $0.safeAreaInsets.top > 0 }
        displays = screens.filter { $0 !== screen }
        guard let s = screen else { panel.orderOut(nil); return }
        panel.orderFrontRegardless()
        var middle = s.frame.midX
        if s.safeAreaInsets.top > 0, let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea {
            state.notch = max(90,s.frame.width-l.width-r.width+4)
            middle = s.frame.minX + (s.frame.width+l.width-r.width)/2
            state.height = s.safeAreaInsets.top
        } else {
            state.notch = 112; state.height = max(24,NSStatusBar.system.thickness)
        }
        updateSpace()
        panel.setFrame(NSRect(x:round(middle-324),y:s.frame.maxY-304,width:648,height:304),display:true)
    }
    @objc private func spaceChanged() {
        updateSpace()
        // Spaces can finish switching after the notification.
        DispatchQueue.main.asyncAfter(deadline:.now()+0.45) { [weak self] in self?.updateSpace() }
    }

    private func updateSpace() {
        guard let screen else { return }
        let inset = Self.fullScreenInset(on:screen)
        if state.fullScreenInset != inset { state.fullScreenInset = inset }
    }

    // visibleFrame reserves the notch even on the desktop. Read the Space for
    // this display only, falling back to top alignment if CGS is unavailable.
    static func fullScreenInset(on screen:NSScreen) -> CGFloat {
        let top = screen.safeAreaInsets.top
        guard top > 0,
              let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32,
              let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(),
              let handle = dlopen(nil,RTLD_NOW) else { return 0 }
        defer { dlclose(handle) }
        guard let connection = dlsym(handle,"CGSMainConnectionID"),
              let copySpaces = dlsym(handle,"CGSCopyManagedDisplaySpaces") else { return 0 }
        let main = unsafeBitCast(connection,to:(@convention(c)()->Int32).self)
        let copy = unsafeBitCast(copySpaces,to:(@convention(c)(Int32)->Unmanaged<CFArray>?).self)
        guard let spaces = copy(main())?.takeRetainedValue() else { return 0 }
        let key = CFUUIDCreateString(nil,uuid) as String
        for case let entry as NSDictionary in spaces as NSArray {
            guard let display = entry["Display Identifier"] as? String,
                  display == key || (display == "Main" && CGDisplayIsMain(id) != 0),
                  let current = entry["Current Space"] as? NSDictionary else { continue }
            return current["type"] as? Int == 4 ? top : 0
        }
        return 0
    }

    func beginPolling() {
        low = defaults.bool(forKey:"lowPower")
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: low ? 0.11 : 0.035,repeats:true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
        if let timer { RunLoop.main.add(timer,forMode:.common) }
    }
    private var menuDepth = 0
    @objc private func menuBegan() { menuDepth += 1 }
    @objc private func menuEnded() {
        menuDepth = max(0,menuDepth-1)
        lastInside = Date()
        lastExternal = Date()
    }
    func poll() {
        if menuDepth > 0 { return }
        let now = Date()
        if now >= nextCheck {
            nextCheck = now.addingTimeInterval(0.45)
            let config = (widgets+["width","english","hideGames"]).map { defaults.string(forKey:$0) ?? "" }.joined()
            if config != lastConfig {
                if !widgets.indices.contains(where:enabled) { defaults.set(true,forKey:"showMusic") }
                lastConfig = config
                state.revision += 1
                external.revision += 1
                if !enabled(external.tab) { external.tab = firstTab() }
                if !enabled(state.tab) { state.tab = firstTab() }
            }
            if defaults.bool(forKey:"lowPower") != low { beginPolling() }
            let hidden = game && defaults.bool(forKey:"hideGames")
            if hidden && panel.isVisible { state.close(); panel.orderOut(nil) }
            if !hidden && screen != nil && !panel.isVisible { panel.orderFrontRegardless() }
        }
        if game && defaults.bool(forKey:"hideGames") {
            if target != nil { dismissExternal(immediate:true) }
            candidate = nil
            return
        }
        pollDisplays(now)
        guard panel.isVisible else { return }
        let mouse = NSEvent.mouseLocation
        let f = panel.frame
        let w = state.opened ? state.width : state.compact
        let h = state.opened ? state.topOffset + state.expandedHeight : state.height
        let overMenu = mouse.y >= f.maxY-state.height && mouse.y <= f.maxY
            && abs(mouse.x-f.midX) > state.notch/2 && mouse.x >= (screen?.frame.minX ?? f.minX) && mouse.x <= (screen?.frame.maxX ?? f.maxX)
        if overMenu && NSEvent.pressedMouseButtons & 1 == 0 {
            if state.opened { state.close() }
            if panel.alphaValue != 0 { panel.alphaValue = 0 }
            panel.ignoresMouseEvents = true
            hoverStart = nil
            return
        }
        if panel.alphaValue == 0 { panel.alphaValue = 1 }
        let inside = abs(mouse.x - f.midX) <= w/2 && mouse.y <= f.maxY && mouse.y >= f.maxY-h
        let pressed = NSEvent.pressedMouseButtons & 1 != 0
        if panel.ignoresMouseEvents == inside && (!pressed || inside || !state.opened) {
            panel.ignoresMouseEvents = !inside
        }
        if inside {
            lastInside = now
            if hoverStart == nil { hoverStart = now }
            if !state.opened, let start = hoverStart, start > state.dismissedAt, defaults.bool(forKey:"hover"),
               now.timeIntervalSince(start) >= defaults.double(forKey:"delay"), !pressed {
                state.show()
            }
        } else {
            hoverStart = nil
            if state.opened && !pressed && NSApp.modalWindow == nil && now.timeIntervalSince(lastInside) > 0.44 {
                state.close()
            }
        }
    }
    func handle(_ e: NSEvent) -> NSEvent? {
        if let settings, e.window === settings, navigation.consume(e) { return nil }
        let isExternal = e.window === floating
        let state = isExternal ? external : self.state
        let panel: NotchWindow = isExternal ? floating : self.panel
        if e.type == .keyDown && e.keyCode == 53 && state.opened && NSApp.modalWindow == nil && (e.window == panel || e.window == nil) {
            state.close(); return nil
        }
        guard e.window == panel else { return e }
        if e.type == .rightMouseDown {
            if state.opened && state.tab == 1 && state.shelf.count > 0 { return e }
            preferences(); return nil
        }
        guard e.type == .scrollWheel || e.type == .swipe else { return e }
        let dx = e.type == .scrollWheel ? e.scrollingDeltaX : e.deltaX * 45
        let dy = e.type == .scrollWheel ? e.scrollingDeltaY : e.deltaY * 45
        let now = Date()
        if abs(dx) > abs(dy) {
            guard e.momentumPhase.isEmpty else { return nil }
            if now.timeIntervalSince(lastWheel) > 0.18 { wheelDelta = 0 }
            lastWheel = now
            wheelDelta += dx
            if abs(wheelDelta) > 28 && now.timeIntervalSince(wheel) > 0.42 {
                state.move(wheelDelta < 0 ? 1 : -1); wheel = now; wheelDelta = 0
            }
            return nil
        } else if !state.opened {
            if dy != 0 && e.momentumPhase.isEmpty { state.system.changeVolume(max(-0.05,min(0.05,dy*(e.hasPreciseScrollingDeltas ? 0.003 : 0.03)))) }
            return nil
        } else if e.locationInWindow.y > panel.frame.height-state.topOffset-state.headerHeight && (e.isDirectionInvertedFromDevice ? -dy : dy) > 4 {
            state.close(); return nil
        }
        return e
    }
    @objc func preferences() {
        dismissExternal(immediate:true)
        state.close()
        if settings == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 434, height: 444),
                styleMask: [.titled, .closable, .miniaturizable],
                backing: .buffered,
                defer: false
            )
            window.title = "AURA"
            window.backgroundColor = .black
            window.titlebarAppearsTransparent = true
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentViewController = NSHostingController(rootView: PreferencesView(navigation: navigation).preferredColorScheme(.dark))
            window.isReleasedWhenClosed = false
            window.center()
            settings = window
        }
        NSApp.activate(ignoringOtherApps:true)
        settings?.makeKeyAndOrderFront(nil)
    }
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool) -> Bool {
        preferences(); return true
    }
    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        state.music.stop()
    }
}

@main struct AuraMain {
    @MainActor static func main() {
        let app = NSApplication.shared
        defaults.register(defaults:["english":false,"hover":true,"events":true,"lowPower":false,"glow":true,
                                    "hideGames":true,"showMusic":true,"showTimer":true,"showShelf":true,"showSystem":true,
                                    "speed":1.0,"bounce":0.18,"opacity":1.0,"width":1.0,
                                    "delay":0.18,"radius":24.0,"allowPlayerScripts":false])
        defaults.removeObject(forKey:"liquidGlass")
        app.setActivationPolicy(.accessory)
        let delegate = AuraDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
