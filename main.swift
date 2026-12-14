import AppKit
import IOKit
import SwiftUI

// ===== 配置区：采样间隔、排行榜数量、安装与启动项位置 =====
let refreshSeconds: TimeInterval = 2
let processRefreshSeconds: TimeInterval = 6
let processLimit = 10
let appURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/MenuMonitor.app")
let agentURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/com.daming.menumonitor.plist")
let agentID = "com.daming.menumonitor"
// 本机 M4 Pro：每个核心选一个测点，避免把 Tp0* 的占位值或 fabric 温度混入。
// 键名参考 https://github.com/dkorunic/iSMC/blob/master/smc/sensors.go
let cpuTemperatureKeys = ["Te05", "Te0S", "Te09", "Te0H", "Tp1j", "Tp1n", "Tp1t", "Tp1w", "Tp1z", "Tp22", "Tp25", "Tp28", "Tp2B", "Tp2E"]
let hostPort = mach_host_self()

func gib(_ bytes: UInt64) -> String { String(format: "%.1f", Double(bytes) / 1_073_741_824) }
func percent(_ value: Double?) -> String { value.map { String(format: "%.0f%%", $0) } ?? "—" }
struct CPUUsage {
    let user: Double
    let system: Double
    let idle: Double
    var total: Double { user + system }
}
func cpuBreakdown(previous: [UInt32], current: [UInt32]) -> CPUUsage? {
    guard previous.count == 4, current.count == 4 else { return nil }
    let delta = zip(current, previous).map { UInt64($0 &- $1) }
    let total = delta.reduce(0, +)
    guard total > 0 else { return nil }
    let scale = 100 / Double(total)
    return CPUUsage(user: Double(delta[Int(CPU_STATE_USER)] + delta[Int(CPU_STATE_NICE)]) * scale,
                    system: Double(delta[Int(CPU_STATE_SYSTEM)]) * scale,
                    idle: Double(delta[Int(CPU_STATE_IDLE)]) * scale)
}
func cpuUsage(previous: [UInt32], current: [UInt32]) -> Double? {
    cpuBreakdown(previous: previous, current: current)?.total
}
func cpuTicks() -> [UInt32]? {
    var info = host_cpu_load_info()
    var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            host_statistics(hostPort, HOST_CPU_LOAD_INFO, $0, &count)
        }
    }
    guard result == KERN_SUCCESS else { return nil }
    return [info.cpu_ticks.0, info.cpu_ticks.1, info.cpu_ticks.2, info.cpu_ticks.3]
}
struct Memory {
    let total: UInt64
    let free: UInt64
    let available: UInt64
}
func memory() -> Memory? {
    var info = vm_statistics64()
    var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            host_statistics64(hostPort, HOST_VM_INFO64, $0, &count)
        }
    }
    guard result == KERN_SUCCESS else { return nil }
    let page = UInt64(vm_kernel_page_size)
    let total = ProcessInfo.processInfo.physicalMemory
    // ponytail: 可用量是 free+inactive+speculative 估算，不能替代内存压力判断。
    let available = min(total, (UInt64(info.free_count) + UInt64(info.inactive_count) + UInt64(info.speculative_count)) * page)
    return Memory(total: total, free: UInt64(info.free_count) * page, available: available)
}
struct GPUUsage {
    let total: Double
    let renderer: Double?
    let tiler: Double?
}
func gpuUsage() -> GPUUsage? {
    var iterator: io_iterator_t = 0
    guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else { return nil }
    defer { IOObjectRelease(iterator) }
    var values: [GPUUsage] = []
    while case let service = IOIteratorNext(iterator), service != 0 {
        if let stats = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any],
           let usage = stats["Device Utilization %"] as? NSNumber {
            values.append(GPUUsage(total: usage.doubleValue,
                                   renderer: (stats["Renderer Utilization %"] as? NSNumber)?.doubleValue,
                                   tiler: (stats["Tiler Utilization %"] as? NSNumber)?.doubleValue))
        }
        IOObjectRelease(service)
    }
    return values.max { $0.total < $1.total }
}

// AppleSMC 是未公开接口。只读传感器；不可用时返回 nil，不请求 root、不写 SMC。
final class TemperatureSensor {
    private var connection: io_connect_t = 0
    private var sensors: [(String, String, UInt32)] = []
    init() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return }
        defer { IOObjectRelease(service) }
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS else { return }
        for key in cpuTemperatureKeys {
            guard let metadata = call(key: key, command: 9), metadata[40] == 0 else { continue }
            let size = metadata.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 28, as: UInt32.self) }
            let typeCode = metadata.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 32, as: UInt32.self) }
            let type = String(bytes: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: typeCode >> $0) }, encoding: .ascii) ?? ""
            if (type == "flt " && size == 4) || (type == "sp78" && size == 2) {
                sensors.append((key, type, size))
            }
        }
    }
    deinit { if connection != 0 { IOServiceClose(connection) } }
    private func call(key: String, command: UInt8, size: UInt32 = 0) -> [UInt8]? {
        guard connection != 0, key.utf8.count == 4 else { return nil }
        var input = [UInt8](repeating: 0, count: 80)
        var output = input
        let keyCode = key.utf8.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        input.withUnsafeMutableBytes {
            $0.storeBytes(of: keyCode, toByteOffset: 0, as: UInt32.self)
            $0.storeBytes(of: size, toByteOffset: 28, as: UInt32.self)
        }
        input[42] = command
        var outputSize = 80
        let result = input.withUnsafeBytes { source in
            output.withUnsafeMutableBytes { destination in
                IOConnectCallStructMethod(connection, 2, source.baseAddress, 80, destination.baseAddress, &outputSize)
            }
        }
        return result == KERN_SUCCESS && outputSize == 80 && output[40] == 0 ? output : nil
    }
    private func read(_ key: String, _ type: String, _ size: UInt32) -> Double? {
        guard let bytes = call(key: key, command: 5, size: size) else { return nil }
        let value: Double
        if type == "flt " {
            value = bytes.withUnsafeBytes { Double($0.loadUnaligned(fromByteOffset: 48, as: Float.self)) }
        } else {
            value = Double(Int16(bitPattern: UInt16(bytes[48]) << 8 | UInt16(bytes[49]))) / 256
        }
        // M4 未激活的测点可能返回 2.2/3.4/5.2°C 等占位值。
        return value.isFinite && value >= 10 && value <= 125 ? value : nil
    }
    func sample() -> Double? {
        let readings = sensors.compactMap { read($0.0, $0.1, $0.2) }
        return readings.isEmpty ? nil : readings.reduce(0, +) / Double(readings.count)
    }
    var sensorNames: String { sensors.map { $0.0 }.joined(separator: ", ") }
}

struct ProcessMemory {
    let path: String
    let name: String
    let bytes: UInt64
    let count: Int
}
func processRanking(_ text: String) -> [ProcessMemory] {
    var grouped: [String: (String, UInt64, Int)] = [:]
    for line in text.split(separator: "\n") {
        let parts = line.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: { $0.isWhitespace })
        guard parts.count == 2, let kib = UInt64(parts[0]), kib <= UInt64.max / 1024 else { continue }
        let command = String(parts[1]).trimmingCharacters(in: .whitespaces)
        let key: String
        let name: String
        if let range = command.range(of: ".app/") {
            key = String(command[..<range.lowerBound]) + ".app"
            name = URL(fileURLWithPath: key).deletingPathExtension().lastPathComponent
        } else {
            key = command
            name = URL(fileURLWithPath: command).lastPathComponent
        }
        let old = grouped[key] ?? (name, 0, 0)
        grouped[key] = (name, old.1 + kib * 1024, old.2 + 1)
    }
    return grouped.map { ProcessMemory(path: $0.key, name: $0.value.0, bytes: $0.value.1, count: $0.value.2) }
        .sorted { $0.bytes == $1.bytes ? $0.name < $1.name : $0.bytes > $1.bytes }
}
func readProcesses() -> [ProcessMemory]? {
    let task = Process()
    let pipe = Pipe()
    task.executableURL = URL(fileURLWithPath: "/bin/ps")
    task.arguments = ["-axo", "rss=,comm="]
    task.standardOutput = pipe
    task.standardError = FileHandle.nullDevice
    do { try task.run() } catch { return nil }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    guard task.terminationStatus == 0, let text = String(data: data, encoding: .utf8) else { return nil }
    return processRanking(text)
}
func setAutoStart(_ enabled: Bool) throws {
    if enabled {
        let plist: [String: Any] = ["Label": agentID,
            "ProgramArguments": [appURL.appendingPathComponent("Contents/MacOS/MenuMonitor").path],
            "RunAtLoad": true, "LimitLoadToSessionType": "Aqua", "ProcessType": "Interactive"]
        try FileManager.default.createDirectory(at: agentURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: agentURL, options: .atomic)
    } else if FileManager.default.fileExists(atPath: agentURL.path) {
        try FileManager.default.removeItem(at: agentURL)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private let model = MonitorModel()
    private let worker = DispatchQueue(label: "com.daming.menumonitor.sampling", qos: .utility)
    private var timer: Timer?
    private var previousTicks: [UInt32]?
    private var sensor: TemperatureSensor?
    private var sampling = false
    private var lastProcesses = Date.distantPast

    func applicationDidFinishLaunching(_ notification: Notification) {
        popover.behavior = .transient
        popover.animates = true
        let controller = NSHostingController(rootView: Dashboard(model: model))
        popover.contentViewController = controller
        popover.contentSize = controller.view.fittingSize
        status.button?.target = self
        status.button?.action = #selector(togglePanel)
        status.button?.image = menuBarImage(cpu: nil, gpu: nil, available: nil, temperature: nil, density: model.menuBarDensity)
        status.button?.setAccessibilityLabel("系统实时监控，点击展开面板")
        model.onDensityChange = { [weak self] newDensity in
            guard let self else { return }
            self.status.button?.image = menuBarImage(
                cpu: self.model.cpu?.total,
                gpu: self.model.gpu?.total,
                available: self.model.memory?.available,
                temperature: self.model.temperature,
                density: newDensity
            )
        }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(showPanel), name: Notification.Name(agentID + ".showPanel"), object: nil)
        let timer = Timer(timeInterval: refreshSeconds, repeats: true) { [weak self] _ in self?.sample() }
        timer.tolerance = 0.25
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        sample()
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        togglePanel()
        return true
    }
    @objc private func togglePanel() {
        if popover.isShown { popover.performClose(nil); return }
        showPanel()
    }
    @objc private func showPanel() {
        guard !popover.isShown, let button = status.button else { return }
        model.autoStart = FileManager.default.fileExists(atPath: agentURL.path)
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        // 等下一次定时采样，避免点击恰好撞上计时器，零间隔采样让 CPU 瞬间显示“—”。
    }
    private func sample() {
        guard !sampling else { return }
        sampling = true
        let includeProcesses = popover.isShown && Date().timeIntervalSince(lastProcesses) >= processRefreshSeconds
        worker.async { [self] in
            if sensor == nil { sensor = TemperatureSensor() }
            let ticks = cpuTicks()
            let cpu = ticks.flatMap { cpuBreakdown(previous: previousTicks ?? [], current: $0) }
            previousTicks = ticks
            let gpu = gpuUsage()
            let temp = sensor?.sample()
            let mem = memory()
            let processes = includeProcesses ? readProcesses() : nil
            DispatchQueue.main.async { [self] in
                if popover.isShown { model.objectWillChange.send() }
                model.cpu = cpu
                model.gpu = gpu
                model.temperature = temp
                model.memory = mem
                model.addHistory(at: Date(), cpu: cpu?.total, gpu: gpu?.total)
                status.button?.image = menuBarImage(
                    cpu: cpu?.total,
                    gpu: gpu?.total,
                    available: mem?.available,
                    temperature: temp,
                    density: model.menuBarDensity
                )
                let summary = "CPU \(percent(cpu?.total)) · GPU \(percent(gpu?.total)) · 可用估算 \(mem.map { gib($0.available) + " GiB" } ?? "—") · \(temp.map { String(format: "%.1f°C", $0) } ?? "温度不可用")"
                status.button?.toolTip = summary + "\n点击展开实时监控"
                status.button?.setAccessibilityLabel(summary)
                if includeProcesses {
                    lastProcesses = Date()
                    model.processes = processes ?? []
                    model.processMessage = processes == nil ? "读取失败，稍后重试" : "每 \(Int(processRefreshSeconds)) 秒更新 · 按应用合并"
                }
                sampling = false
            }
        }
    }
}

if CommandLine.arguments.contains("--self-test") {
    assert(cpuUsage(previous: [10, 20, 30, 40], current: [20, 30, 100, 50]) == 30)
    assert(cpuUsage(previous: [0, 0, 0, 0], current: [0, 0, 0, 0]) == nil)
    assert(cpuUsage(previous: [UInt32.max, 0, 0, 0], current: [0, 0, 0, 0]) == 100)
    let processes = processRanking("1024 /Applications/My App.app/Contents/MacOS/Main\n2048 /Applications/My App.app/Contents/Helper.app/Contents/MacOS/Helper\n512 /usr/bin/test\ninvalid\n")
    assert(processes.count == 2 && processes[0].name == "My App" && processes[0].bytes == 3_145_728 && processes[0].count == 2)
    guard let mem = memory(), let ticks = cpuTicks() else { fatalError("读取 CPU/RAM 失败") }
    assert(ticks.count == 4 && mem.available <= mem.total && mem.free <= mem.available)
    let sensor = TemperatureSensor()
    let breakdown = cpuBreakdown(previous: [0, 0, 0, 0], current: [10, 20, 60, 10])!
    assert(breakdown.user == 20 && breakdown.system == 20 && breakdown.idle == 60)
    let model = MonitorModel()
    let start = Date(timeIntervalSince1970: 1000)
    for i in 0..<200 { model.addHistory(at: start.addingTimeInterval(Double(i) * 2), cpu: 25, gpu: nil) }
    assert(model.history.count == 61 && model.history.allSatisfy { $0.gpu == nil })
    model.addHistory(at: start.addingTimeInterval(1000), cpu: nil, gpu: 0)
    assert(model.history.count == 1 && model.history[0].cpu == nil && model.history[0].gpu == 0)
    assert(menuBarImage(cpu: 100, gpu: 0, available: mem.total, temperature: 100, density: .compact).size.width == 78)
    assert(menuBarImage(cpu: 100, gpu: 0, available: mem.total, temperature: 100, density: .minimal).size.width == 46)
    assert(menuBarImage(cpu: 100, gpu: 0, available: mem.total, temperature: 100, density: .iconOnly).size.width == 24)
    assert(menuBarImage(cpu: 100, gpu: 0, available: mem.total, temperature: 100, density: .full).size.width == 158)
    let dashboardSize = NSHostingView(rootView: Dashboard(model: model)).fittingSize
    assert(dashboardSize.width == panelWidth && dashboardSize.height < 850 && dashboardSize.height > 500)
    print("Dashboard size: \(dashboardSize)")
    print("PASS: CPU delta/wrap/breakdown, process grouping, RAM bounds, history cap/sleep/missing values, menu image")
    print("RAM available estimate: \(gib(mem.available)) / \(gib(mem.total)) GiB; GPU: \(percent(gpuUsage()?.total))")
    print("CPU temperature: \(sensor.sample().map { String(format: "%.1f°C", $0) } ?? "unavailable"); sensors: \(sensor.sensorNames)")
    guard let liveProcesses = readProcesses(), !liveProcesses.isEmpty else { fatalError("读取进程失败") }
    print("Live processes: \(liveProcesses.count) groups; top: \(liveProcesses[0].name)")
} else if CommandLine.arguments.contains("--enable-autostart") {
    do { try setAutoStart(true); print("已启用登录自动启动：\(agentURL.path)") }
    catch { fputs("自动启动设置失败：\(error.localizedDescription)\n", stderr); exit(1) }
} else {
    if NSRunningApplication.runningApplications(withBundleIdentifier: agentID).contains(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) {
        DistributedNotificationCenter.default().postNotificationName(Notification.Name(agentID + ".showPanel"), object: nil, userInfo: nil, deliverImmediately: true)
        exit(0)
    }
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
