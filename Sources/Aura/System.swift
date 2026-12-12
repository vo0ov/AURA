import SwiftUI
import AppKit
import Darwin
import CoreAudio
import IOKit
import Carbon.HIToolbox

private func fraction(_ n: Double) -> Double { min(1, max(n, 0)) }

private enum OutputAudio {
    static func address(_ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                        _ element: UInt32 = 0) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }
    static func read<T>(_ id: AudioObjectID, _ a: AudioObjectPropertyAddress, _ initial: T) -> T? {
        var x = initial, prop = a, size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &x) {
            AudioObjectGetPropertyData(id, &prop, 0, nil, &size, $0)
        }
        return status == noErr ? x : nil
    }
    static func current(delta: Double? = nil) -> (volume: Double, name: String, wireless: Bool) {
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard let id = read(system, address(kAudioHardwarePropertyDefaultOutputDevice), UInt32(0)), id != 0 else {
            return (-1, "", false)
        }
        let transport = read(id, address(kAudioDevicePropertyTransportType), UInt32(0))
        let bt = transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: name))
        var nameProp = address(kAudioObjectPropertyName)
        let status = AudioObjectGetPropertyData(id, &nameProp, 0, nil, &size, &name)
        let label = status == noErr ? (name.map { $0.takeRetainedValue() as String } ?? "") : ""
        let scope = kAudioDevicePropertyScopeOutput
        let muted = read(id, address(kAudioDevicePropertyMute, scope), UInt32(0)) == 1
        var levels: [Double] = []
        for element: UInt32 in [0, 1, 2] {
            var prop = address(kAudioDevicePropertyVolumeScalar, scope, element)
            guard let v = read(id, prop, Float(0)) else { continue }
            var target = Float(fraction(Double(v) + (delta ?? 0)))
            if delta != nil {
                if AudioObjectSetPropertyData(id, &prop, 0, nil, UInt32(MemoryLayout<Float>.size), &target) != noErr {
                    target = v
                }
            }
            levels.append(Double(target))
            if element == 0 { break }
        }
        let v = levels.isEmpty ? -1 : levels.reduce(0, +) / Double(levels.count)
        return (muted ? 0 : v, label, bt)
    }
}

private struct SystemReadings {
    var cpu = -1.0, gpu = -1.0, ram = -1.0, disk = -1.0, brightness = -1.0, volume = -1.0
    var battery = -1, charging = false, batteryTime = "", temperature = "—"
    var usb = [UInt64: String](), output = "", wireless = false, headset = -1
}

private actor SystemSampler {
    private var result = SystemReadings()
    private var previousCPU: [UInt32]?
    private var lastHeavy = -100.0, lastSlow = -100.0
    private let sensors = ChipTemperature()
    private typealias ReadBrightness = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private let readBrightness: ReadBrightness? = {
        guard let lib = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY),
              let f = dlsym(lib, "DisplayServicesGetBrightness") else { return nil }
        return unsafeBitCast(f, to: ReadBrightness.self)
    }()

    private func registry(_ kind: String, _ visit: (io_object_t) -> Void) {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(kind), &iterator) == KERN_SUCCESS else { return }
        defer { IOObjectRelease(iterator) }
        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            visit(service)
            IOObjectRelease(service)
        }
    }
    private func property(_ service: io_object_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }
    private func hardware() {
        registry("AppleSmartBattery") { io in
            func number(_ key: String) -> Int { (property(io, key) as? NSNumber)?.intValue ?? -1 }
            let maximum = number("MaxCapacity"), current = number("CurrentCapacity")
            if maximum > 0 && current >= 0 { result.battery = min(100, current * 100 / maximum) }
            result.charging = number("ExternalConnected") == 1
            let remaining = number(result.charging ? "AvgTimeToFull" : "AvgTimeToEmpty")
            let minutes = (1...1440).contains(remaining) ? remaining : number("TimeRemaining")
            result.batteryTime = (1...1440).contains(minutes) ? String(format: "%d:%02d", minutes / 60, minutes % 60) : ""
        }
        var devices = [UInt64: String]()
        registry("IOUSBHostDevice") { io in
            var id: UInt64 = 0
            if IORegistryEntryGetRegistryEntryID(io, &id) == KERN_SUCCESS {
                devices[id] = property(io, "USB Product Name") as? String ?? "USB"
            }
        }
        result.usb = devices
        var load = -1.0
        registry("IOAccelerator") { io in
            if let info = property(io, "PerformanceStatistics") as? [String: Any],
               let value = info["Device Utilization %"] as? NSNumber {
                load = max(load, fraction(value.doubleValue / 100))
            }
        }
        result.gpu = load
        if result.wireless && !result.output.isEmpty {
            registry("AppleDeviceManagementHIDEventService") { io in
                if let name = property(io, "Product") as? String, name == result.output,
                   let charge = property(io, "BatteryPercent") as? NSNumber {
                    result.headset = charge.intValue
                }
            }
        }
    }
    private func utilization() {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var cpu = host_cpu_load_info()
        var n = mach_msg_type_number_t(MemoryLayout.size(ofValue: cpu) / 4)
        let count = Int(n)
        let status = withUnsafeMutablePointer(to: &cpu) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: count) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &n)
            }
        }
        if status == KERN_SUCCESS {
            let ticks = cpu.cpu_ticks
            let values: [UInt32] = [ticks.0, ticks.1, ticks.2, ticks.3]
            if let old = previousCPU {
                let changes = values.indices.map { Double(values[$0] &- old[$0]) }
                let total = changes.reduce(0, +)
                if total > 0 { result.cpu = fraction(1 - changes[2] / total) }
            }
            previousCPU = values
        }
        var vm = vm_statistics64()
        var len = mach_msg_type_number_t(MemoryLayout.size(ofValue: vm) / 4)
        let capacity = Int(len)
        let success = withUnsafeMutablePointer(to: &vm) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                host_statistics64(host, HOST_VM_INFO64, $0, &len)
            }
        }
        if success == KERN_SUCCESS {
            let pages = Double(vm.active_count) + Double(vm.wire_count) + Double(vm.compressor_page_count) - Double(vm.purgeable_count)
            result.ram = fraction(pages * Double(vm_page_size) / Double(ProcessInfo.processInfo.physicalMemory))
        }
    }
    func sample(display: UInt32, low: Bool) -> SystemReadings {
        let now = ProcessInfo.processInfo.systemUptime
        let audio = OutputAudio.current()
        if result.output != audio.name { result.headset = -1; lastHeavy = -100 }
        result.output = audio.name
        result.wireless = audio.wireless
        result.volume = audio.volume
        var light: Float = 0
        result.brightness = readBrightness?(display, &light) == 0 ? fraction(Double(light)) : -1
        if now - lastHeavy > (low ? 5 : 1.4) {
            lastHeavy = now
            utilization()
            hardware()
        }
        if now - lastSlow > (low ? 20 : 5) {
            lastSlow = now
            if let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeTotalCapacityKey]),
               let free = values.volumeAvailableCapacity, let total = values.volumeTotalCapacity, total > 0 {
                result.disk = fraction(1 - Double(free) / Double(total))
            }
            result.temperature = sensors.temperature()
        }
        return result
    }
}

@MainActor
final class SystemModel: ObservableObject {
    static let metrics = ["CPU","GPU","RAM","SSD","TCHP","BAT"]
    @Published private(set) var pins = Array((UserDefaults.standard.stringArray(forKey:"statPins") ?? []).filter { SystemModel.metrics.contains($0) }.prefix(2))
    func toggleMetric(_ key: String) {
        var next = pins.filter { $0 != key }
        if !pins.contains(key) {
            if next.count == 2 { next.removeFirst() }
            next.append(key)
        }
        pins = next
        UserDefaults.standard.set(next,forKey:"statPins")
    }
    func value(_ key:String) -> String {
        if key == "TCHP" { return temperature }
        if key == "BAT" { return battery < 0 ? "—" : "\(battery)%" }
        let stats: [String: Double] = ["CPU":cpu,"GPU":gpu,"RAM":ram,"SSD":disk]
        let v = stats[key] ?? -1.0
        return v < 0 ? "—" : String(format:"%.0f%%",v*100)
    }
    @Published var cpu = -1.0
    @Published var gpu = -1.0
    @Published var ram = -1.0
    @Published var disk = -1.0
    @Published var volume = -1.0
    @Published var brightness = -1.0
    @Published var battery = -1
    @Published var charging = false
    @Published var batteryTime = ""
    @Published var temperature = "—"
    @Published var layout = ""
    @Published var headphones = ""
    var onEvent: ((String, String, Double) -> Void)?
    private var sampling: Task<Void, Never>?
    private let sampler = SystemSampler()
    private var last: SystemReadings?
    func start() {
        guard sampling == nil else { return }
        let sampler = self.sampler
        sampling = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                let low = UserDefaults.standard.bool(forKey: "lowPower")
                let sample = await sampler.sample(display: CGMainDisplayID(), low: low)
                self?.apply(sample)
                try? await Task.sleep(nanoseconds: low ? 1_500_000_000 : 420_000_000)
            }
        }
    }
    func changeVolume(_ delta: Double) {
        guard delta.isFinite else { return }
        let new = OutputAudio.current(delta: delta)
        if new.volume >= 0 { volume = new.volume }
    }
    private func apply(_ r: SystemReadings) {
        let en = UserDefaults.standard.bool(forKey: "english")
        var input = layout
        if let src = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
           let raw = TISGetInputSourceProperty(src, kTISPropertyLocalizedName) {
            input = Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
        }
        let headset = r.wireless ? r.output + (r.headset >= 0 ? " · \(r.headset)%" : "") : ""
        if let prev = last {
            if r.volume >= 0 && prev.volume >= 0 && abs(r.volume - prev.volume) > 0.003 {
                onEvent?(r.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill", "\(Int((r.volume * 100).rounded()))%", r.volume)
            }
            if r.brightness >= 0 && prev.brightness >= 0 && abs(r.brightness - prev.brightness) > 0.01 {
                onEvent?("sun.max.fill", "\(Int((r.brightness * 100).rounded()))%", r.brightness)
            }
            if input != layout && !input.isEmpty { onEvent?("keyboard", input, -1) }
            if r.output != prev.output && !r.output.isEmpty {
                onEvent?(r.wireless ? "headphones" : "speaker.wave.2.fill", r.wireless ? headset : r.output, -1)
            }
            for (id, name) in r.usb where prev.usb[id] == nil { onEvent?("cable.connector", "+ " + name, -1) }
            for (id, name) in prev.usb where r.usb[id] == nil { onEvent?("cable.connector", "− " + name, -1) }
            if r.battery >= 0 && r.charging != prev.charging {
                let text = r.charging ? (en ? "Plugged in" : "Питание") : (en ? "On battery" : "Аккумулятор")
                onEvent?(r.charging ? "bolt.fill" : "battery.75", "\(text) · \(r.battery)%", Double(r.battery) / 100)
            } else if !r.charging && r.battery >= 0 && [20, 10, 5].contains(where: { prev.battery > $0 && r.battery <= $0 }) {
                onEvent?("battery.25", (en ? "Low battery" : "Низкий заряд") + " · \(r.battery)%", Double(r.battery) / 100)
            }
        }
        last = r
        if cpu != r.cpu { cpu = r.cpu }
        if gpu != r.gpu { gpu = r.gpu }
        if ram != r.ram { ram = r.ram }
        if disk != r.disk { disk = r.disk }
        if volume != r.volume { volume = r.volume }
        if brightness != r.brightness { brightness = r.brightness }
        if battery != r.battery { battery = r.battery }
        if charging != r.charging { charging = r.charging }
        if batteryTime != r.batteryTime { batteryTime = r.batteryTime }
        if temperature != r.temperature { temperature = r.temperature }
        if layout != input { layout = input }
        if headphones != headset { headphones = headset }
    }
}

struct SystemPane: View {
    @ObservedObject var model: SystemModel
    @AppStorage("english") private var english = false
    private func metric(_ key:String,_ title:String) -> some View {
        let pinned = model.pins.contains(key)
        return Button { model.toggleMetric(key) } label: {
            VStack(spacing:3) {
                HStack(spacing:4) {
                    Text(title)
                    if pinned { Image(systemName:"pin.fill").font(.system(size:9)) }
                }.font(.system(size:12,weight:.medium)).opacity(pinned ? 0.85 : 0.62)
                Text(model.value(key)).font(.system(size:23,weight:.semibold,design:.rounded)).monospacedDigit()
            }.frame(width:126,height:58)
            .foregroundStyle(pinned ? Color.black : Color.white)
            .background(pinned ? Color.white : Color.clear,in:RoundedRectangle(cornerRadius:17))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
        .help(pinned ? (english ? "Unpin" : "Открепить") : (english ? "Pin in notch" : "Закрепить в чёлке"))
    }
    var body: some View {
        VStack(spacing:5) {
            HStack(spacing:7) {
                metric("CPU",english ? "Processor" : "Процессор")
                metric("RAM",english ? "Memory" : "Память")
                metric("TCHP",english ? "Chip" : "Температура")
            }
            Divider().frame(width:375)
            HStack(spacing:7) {
                metric("GPU",english ? "Graphics" : "Графика")
                metric("SSD",english ? "Disk used" : "Занято на SSD")
                metric("BAT",english ? "Battery" : "Заряд")
            }
        }.frame(width:426,height:151)
    }
}
