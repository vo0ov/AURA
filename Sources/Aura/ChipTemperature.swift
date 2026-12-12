import IOKit
import Foundation
final class ChipTemperature {
    private var port: io_connect_t = 0
    private func call(_ op: UInt8, _ key: UInt32, _ idx: UInt32 = 0, info: [UInt8]? = nil) -> [UInt8]? {
        var input = [UInt8](repeating:0,count:80), output = input
        var size = 80
        withUnsafeBytes(of:key) { input.replaceSubrange(0..<4,with:$0) }
        withUnsafeBytes(of:idx) { input.replaceSubrange(44..<48,with:$0) }
        if let info { input.replaceSubrange(28..<37,with:info[28..<37]) }
        input[42] = op
        let code = IOConnectCallStructMethod(port,2,&input,80,&output,&size)
        return code == 0 && output[40] == 0 ? output : nil
    }
    private func read(_ key: UInt32) -> [UInt8]? {
        guard let info = call(9,key) else { return nil }
        return call(5,key,info:info)
    }
    init() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault,IOServiceMatching("AppleSMC"))
        guard service != 0 else { return }
        defer { IOObjectRelease(service) }
        IOServiceOpen(service,mach_task_self_,0,&port)
    }
    deinit { if port != 0 { IOServiceClose(port) } }
    func temperature() -> String {
        // AppleSMC TCHP, floating-point chip sensor on M5 Pro.
        guard port != 0, let bytes = read(0x54434850) else { return "—" }
        let degrees = bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset:48,as:Float.self) }
        guard (1...125).contains(degrees) else { return "—" }
        return String(format:"%.0f°C", Double(degrees))
    }
}
