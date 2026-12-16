import Darwin
import Foundation
import IOKit.ps

struct SystemInfoSnapshot {
    let generatedAt: Date
    let computerName: String
    let hostName: String
    let modelIdentifier: String
    let cpuBrand: String
    let architecture: String
    let processorCount: Int
    let activeProcessorCount: Int
    let operatingSystem: String
    let kernelVersion: String
    let uptimeSeconds: TimeInterval
    let physicalMemoryBytes: UInt64
    let loadAverage: [Double]
    let memory: SystemMemorySnapshot?
    let disk: SystemDiskSnapshot?
    let processorTicks: SystemProcessorTicks?
    var productName: String = ""
    var battery: Int?
    var thermalState: ProcessInfo.ThermalState = .nominal
    var interfaces: [String: InterfaceCounters] = [:]
}

struct SystemMemorySnapshot {
    let pageSize: UInt64
    let freeBytes: UInt64
    let activeBytes: UInt64
    let inactiveBytes: UInt64
    let wiredBytes: UInt64
    let compressedBytes: UInt64

    var usedBytes: UInt64 {
        activeBytes + wiredBytes + compressedBytes
    }
}

struct SystemDiskSnapshot {
    let mountPath: String
    let totalBytes: UInt64
    let freeBytes: UInt64

    var usedBytes: UInt64 {
        totalBytes > freeBytes ? totalBytes - freeBytes : 0
    }
}

struct SystemProcessorTicks {
    let user: UInt64
    let system: UInt64
    let idle: UInt64
    let nice: UInt64

    var total: UInt64 {
        user + system + idle + nice
    }
}

struct InterfaceCounters {
    let received: UInt64
    let sent: UInt64
}

/// Confined to the sampling queue. Expensive device queries run at most twice per minute.
final class SystemInfoProvider: @unchecked Sendable {
    private let sampleLock = NSLock()
    private var previous: SystemInfoSnapshot?
    private var lastRefresh: TimeInterval = -.infinity

    func sample() -> SystemInfoSnapshot {
        sampleLock.lock()
        defer { sampleLock.unlock() }
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastRefresh >= 30 {
            previous = nil
            lastRefresh = now
        }
        let result = Self.snapshot(reusing: previous)
        previous = result
        return result
    }

    static func snapshot(reusing cached: SystemInfoSnapshot? = nil) -> SystemInfoSnapshot {
        let processInfo = ProcessInfo.processInfo
        return SystemInfoSnapshot(
            generatedAt: Date(),
            computerName: cached?.computerName ?? Host.current().localizedName ?? "--",
            hostName: cached?.hostName ?? Host.current().name ?? "--",
            modelIdentifier: cached?.modelIdentifier ?? sysctlString("hw.model") ?? "--",
            cpuBrand: cached?.cpuBrand ?? sysctlString("machdep.cpu.brand_string") ?? appleSiliconDescription(),
            architecture: cached?.architecture ?? architectureName(),
            processorCount: processInfo.processorCount,
            activeProcessorCount: processInfo.activeProcessorCount,
            operatingSystem: cached?.operatingSystem ?? processInfo.operatingSystemVersionString,
            kernelVersion: cached?.kernelVersion ?? sysctlString("kern.version") ?? "--",
            uptimeSeconds: processInfo.systemUptime,
            physicalMemoryBytes: processInfo.physicalMemory,
            loadAverage: loadAverage(),
            memory: memorySnapshot(),
            disk: cached == nil ? diskSnapshot() : cached?.disk,
            processorTicks: processorTicks(),
            productName: cached?.productName ?? productName(),
            battery: cached == nil ? batteryLevel() : cached?.battery,
            thermalState: processInfo.thermalState,
            interfaces: networkCounters()
        )
    }

    static func cpuUsagePercent(previous: SystemProcessorTicks?, current: SystemProcessorTicks?) -> Double? {
        guard let previous, let current else {
            return nil
        }
        let totalDelta = current.total > previous.total ? current.total - previous.total : 0
        let idleDelta = current.idle > previous.idle ? current.idle - previous.idle : 0
        guard totalDelta > 0, idleDelta <= totalDelta else {
            return nil
        }
        return min(100, max(0, Double(totalDelta - idleDelta) / Double(totalDelta) * 100))
    }

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else {
            return nil
        }

        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else {
            return nil
        }

        let value = String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private static func appleSiliconDescription() -> String {
        if sysctlInt("hw.optional.arm64") == 1 {
            return "Apple Silicon"
        }
        return "--"
    }

    private static func sysctlInt(_ name: String) -> Int32? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else {
            return nil
        }
        return value
    }

    private static func architectureName() -> String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unknown"
        #endif
    }

    private static func loadAverage() -> [Double] {
        var values = [Double](repeating: 0, count: 3)
        let count = getloadavg(&values, Int32(values.count))
        guard count > 0 else {
            return []
        }
        return Array(values.prefix(Int(count)))
    }

    private static func memorySnapshot() -> SystemMemorySnapshot? {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                host_statistics64(host, HOST_VM_INFO64, rebound, &count)
            }
        }
        guard result == KERN_SUCCESS else {
            return nil
        }

        let pageSize = UInt64(getpagesize())
        return SystemMemorySnapshot(
            pageSize: pageSize,
            freeBytes: UInt64(stats.free_count) * pageSize,
            activeBytes: UInt64(stats.active_count) * pageSize,
            inactiveBytes: UInt64(stats.inactive_count) * pageSize,
            wiredBytes: UInt64(stats.wire_count) * pageSize,
            compressedBytes: UInt64(stats.compressor_page_count) * pageSize
        )
    }

    private static func processorTicks() -> SystemProcessorTicks? {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var cpuInfo: processor_info_array_t?
        var cpuCount: natural_t = 0
        var infoCount: mach_msg_type_number_t = 0

        let result = host_processor_info(
            host,
            PROCESSOR_CPU_LOAD_INFO,
            &cpuCount,
            &cpuInfo,
            &infoCount
        )
        guard result == KERN_SUCCESS, let cpuInfo else {
            return nil
        }
        defer {
            vm_deallocate(
                mach_task_self_,
                vm_address_t(UInt(bitPattern: cpuInfo)),
                vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride)
            )
        }

        var user: UInt64 = 0
        var system: UInt64 = 0
        var idle: UInt64 = 0
        var nice: UInt64 = 0

        for index in 0..<Int(cpuCount) {
            let offset = index * Int(CPU_STATE_MAX)
            user += UInt64(UInt32(bitPattern: cpuInfo[offset + Int(CPU_STATE_USER)]))
            system += UInt64(UInt32(bitPattern: cpuInfo[offset + Int(CPU_STATE_SYSTEM)]))
            idle += UInt64(UInt32(bitPattern: cpuInfo[offset + Int(CPU_STATE_IDLE)]))
            nice += UInt64(UInt32(bitPattern: cpuInfo[offset + Int(CPU_STATE_NICE)]))
        }

        return SystemProcessorTicks(user: user, system: system, idle: idle, nice: nice)
    }

    private static func diskSnapshot() -> SystemDiskSnapshot? {
        do {
            let url = URL(fileURLWithPath: "/", isDirectory: true)
            let attributes = try FileManager.default.attributesOfFileSystem(forPath: url.path)
            guard let total = attributes[.systemSize] as? NSNumber,
                  let free = attributes[.systemFreeSize] as? NSNumber else {
                return nil
            }
            return SystemDiskSnapshot(
                mountPath: url.path,
                totalBytes: total.uint64Value,
                freeBytes: free.uint64Value
            )
        } catch {
            return nil
        }
    }
}

private extension SystemInfoProvider {
    static func productName() -> String {
        let node = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/product")
        if node != IO_OBJECT_NULL {
            defer { IOObjectRelease(node) }
            if let data = IORegistryEntryCreateCFProperty(node, "product-name" as CFString, nil, 0)?.takeRetainedValue() as? Data,
               let name = String(data: data.prefix(while: { $0 != 0 && $0 != 40 }), encoding: .utf8) {
                return name.trimmingCharacters(in: .whitespaces)
            }
        }
        let model = sysctlString("hw.model") ?? "Mac"
        return ["MacBook Pro", "MacBook Air", "MacBook", "iMac", "Mac mini", "Mac Pro"].first {
            model.lowercased().hasPrefix($0.replacingOccurrences(of: " ", with: "").lowercased())
        } ?? model
    }

    static func batteryLevel() -> Int? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in sources {
            guard let values = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  values[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = values[kIOPSCurrentCapacityKey] as? Int,
                  let maximum = values[kIOPSMaxCapacityKey] as? Int, maximum > 0 else { continue }
            return max(0, min(100, current * 100 / maximum))
        }
        return nil
    }

    // Physical network interfaces only. Counting bridges, VPN tunnels and container
    // virtual adapters as well would count the same transfer multiple times.
    static func networkCounters() -> [String: InterfaceCounters] {
        var mib = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, 6, nil, &length, nil, 0) == 0, length > 0 else { return [:] }
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, 6, &buffer, &length, nil, 0) == 0 else { return [:] }
        return buffer.withUnsafeBytes { bytes in
            var counters: [String: InterfaceCounters] = [:]
            var offset = 0
            while offset + 4 <= length {
                let size = Int(bytes.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
                guard size >= 4, offset + size <= length else { break }
                defer { offset += size }
                guard bytes[offset + 3] == RTM_IFINFO2, size >= MemoryLayout<if_msghdr2>.size else { continue }
                let message = bytes.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                guard message.ifm_flags & IFF_UP != 0 else { continue }
                var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                guard if_indextoname(UInt32(message.ifm_index), &name) != nil else { continue }
                let key = String(decoding: name.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
                if key.hasPrefix("en") {
                    counters[key] = InterfaceCounters(received: message.ifm_data.ifi_ibytes, sent: message.ifm_data.ifi_obytes)
                }
            }
            return counters
        }
    }
}
