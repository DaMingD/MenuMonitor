import AppKit
import SwiftUI
import Charts

// ===== 外观配置：面板宽度、曲线时间窗口 =====
let panelWidth: CGFloat = 420
let historySeconds: TimeInterval = 120

/// 顶栏显示密度模式（默认「紧凑双行」，宽度仅 78pt，比旧版 158pt 节省一半顶栏空间）
enum MenuBarDensity: String, CaseIterable, Identifiable {
    case compact = "compact"   // 紧凑双行（78pt，4项数据全保留）
    case minimal = "minimal"   // 极简微缩（46pt，仅 CPU + 温度）
    case iconOnly = "iconOnly" // 纯图标（24pt，极致省空间）
    case full = "full"         // 经典四列（158pt）

    var id: String { rawValue }

    var label: String {
        switch self {
        case .compact:  return "紧凑"
        case .minimal:  return "极简"
        case .iconOnly: return "图标"
        case .full:     return "四列"
        }
    }

    var detailLabel: String {
        switch self {
        case .compact:  return "紧凑双行（推荐 · 省 50% 空间）"
        case .minimal:  return "极简双行（CPU + 温度 · 省 70%）"
        case .iconOnly: return "纯图标模式（极致省空间）"
        case .full:     return "经典四列（完整标签）"
        }
    }

    var expectedWidth: CGFloat {
        switch self {
        case .compact:  return 78
        case .minimal:  return 46
        case .iconOnly: return 24
        case .full:     return 158
        }
    }
}

struct HistoryPoint: Identifiable {
    let date: Date
    let cpu: Double?
    let gpu: Double?
    var id: Date { date }
}

final class MonitorModel: ObservableObject {
    static let densityDefaultsKey = "com.daming.menumonitor.menuBarDensity"

    // 采样继续保留，只有面板展开时才通知 SwiftUI 重绘，避免后台绘制曲线。
    var cpu: CPUUsage?
    var gpu: GPUUsage?
    var temperature: Double?
    var memory: Memory?
    var history: [HistoryPoint] = []
    var processes: [ProcessMemory] = []
    var processMessage = "正在读取程序内存…"

    @Published var autoStart = FileManager.default.fileExists(atPath: agentURL.path)
    @Published var settingsError: String?
    @Published var menuBarDensity: MenuBarDensity = {
        if let raw = UserDefaults.standard.string(forKey: densityDefaultsKey),
           let saved = MenuBarDensity(rawValue: raw) {
            return saved
        }
        return .compact
    }() {
        didSet {
            UserDefaults.standard.set(menuBarDensity.rawValue, forKey: Self.densityDefaultsKey)
            onDensityChange?(menuBarDensity)
        }
    }

    var onDensityChange: ((MenuBarDensity) -> Void)?

    func addHistory(at date: Date, cpu: Double?, gpu: Double?) {
        history.removeAll { $0.date < date.addingTimeInterval(-historySeconds) }
        history.append(HistoryPoint(date: date, cpu: cpu, gpu: gpu))
    }

    func toggleAutoStart() {
        do { try setAutoStart(!autoStart); autoStart.toggle() }
        catch { settingsError = error.localizedDescription }
    }
}

// ===== Liquid Glass 视觉组件（原生 macOS 26 .glassEffect + 高光折射边） =====

private let accentBlue = Color(red: 0.14, green: 0.52, blue: 1.0)
private let accentTeal = Color(red: 0.08, green: 0.68, blue: 0.66)
private let accentAmber = Color(red: 0.96, green: 0.58, blue: 0.16)

private struct LiquidGlassCard<Content: View>: View {
    var cornerRadius: CGFloat = 22
    var padding: CGFloat = 15
    @ViewBuilder var content: Content

    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        Group {
            if #available(macOS 26.0, *) {
                content
                    .padding(padding)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .glassEffect(.regular, in: shape)
            } else {
                content
                    .padding(padding)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.ultraThinMaterial, in: shape)
            }
        }
        .overlay {
            // 液态玻璃顶部微高光折射边（Specular Rim）
            shape.strokeBorder(
                LinearGradient(
                    colors: [
                        Color.white.opacity(colorScheme == .dark ? (isHovered ? 0.36 : 0.24) : (isHovered ? 0.90 : 0.72)),
                        Color.white.opacity(colorScheme == .dark ? 0.06 : 0.22),
                        Color.white.opacity(colorScheme == .dark ? 0.14 : 0.40)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: 0.9
            )
        }
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.22 : 0.06),
            radius: isHovered ? 12 : 8,
            x: 0,
            y: isHovered ? 5 : 3
        )
        .scaleEffect(isHovered ? 1.006 : 1.0)
        .animation(.spring(response: 0.28, dampingFraction: 0.72), value: isHovered)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

private struct LiquidPillBadge<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = Capsule()
        Group {
            if #available(macOS 26.0, *) {
                content
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .glassEffect(.regular, in: shape)
            } else {
                content
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .background(.thinMaterial, in: shape)
            }
        }
        .overlay {
            shape.strokeBorder(
                Color.white.opacity(colorScheme == .dark ? 0.20 : 0.65),
                lineWidth: 0.75
            )
        }
    }
}

/// 液态玻璃透镜分段切换器（参考 liquidglass.onemorethink.dev 的 Lens Tabs）
private struct LiquidDensityTabs: View {
    @Binding var selection: MenuBarDensity
    @Namespace private var lensNamespace
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let tabs = HStack(spacing: 2) {
            ForEach(MenuBarDensity.allCases) { mode in
                let isSelected = (selection == mode)
                Button {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.76)) {
                        selection = mode
                    }
                } label: {
                    Text(mode.label)
                        .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.09))
                                    .overlay(
                                        Capsule().strokeBorder(
                                            Color.white.opacity(colorScheme == .dark ? 0.24 : 0.75),
                                            lineWidth: 0.7
                                        )
                                    )
                                    .matchedGeometryEffect(id: "densityLens", in: lensNamespace)
                            }
                        }
                }
                .buttonStyle(.plain)
                .help(mode.detailLabel)
            }
        }
        .padding(3)

        let shape = Capsule()
        Group {
            if #available(macOS 26.0, *) {
                tabs.glassEffect(.regular, in: shape)
            } else {
                tabs.background(.thinMaterial, in: shape)
            }
        }
        .overlay {
            shape.strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.16 : 0.55), lineWidth: 0.75)
        }
    }
}

private struct HistoryChart: View {
    let history: [HistoryPoint]
    let key: KeyPath<HistoryPoint, Double?>
    let color: Color

    var body: some View {
        let end = history.last?.date ?? Date()
        Chart(history) { point in
            if let value = point[keyPath: key] {
                AreaMark(x: .value("时间", point.date), y: .value("占用", value))
                    .interpolationMethod(.catmullRom)
                    .foregroundStyle(
                        LinearGradient(
                            colors: [color.opacity(0.32), color.opacity(0.01)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                LineMark(x: .value("时间", point.date), y: .value("占用", value))
                    .interpolationMethod(.catmullRom)
                    .foregroundStyle(color)
                    .lineStyle(StrokeStyle(lineWidth: 2.0, lineCap: .round, lineJoin: .round))
            }
        }
        .chartXScale(domain: end.addingTimeInterval(-historySeconds)...end)
        .chartYScale(domain: 0...100)
        .chartXAxis(.hidden).chartYAxis(.hidden)
        .frame(height: 52)
        .background(alignment: .center) {
            VStack {
                Color.primary.opacity(0.05).frame(height: 0.5)
                Spacer()
                Color.primary.opacity(0.05).frame(height: 0.5)
            }
        }
        .overlay {
            if history.filter({ $0[keyPath: key] != nil }).count < 2 {
                Text("正在积累曲线…")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityLabel("最近两分钟占用率曲线，纵轴 0 到 100%")
    }
}

private struct MetricRow: View {
    let color: Color
    let title: String
    let value: String

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(value)
                .monospacedDigit()
                .contentTransition(.numericText())
                .foregroundStyle(.primary)
        }
        .font(.system(size: 11, weight: .medium))
    }
}

struct Dashboard: View {
    @ObservedObject var model: MonitorModel
    @Environment(\.colorScheme) private var colorScheme
    @State private var hoveredProcessPath: String? = nil

    private var temperatureText: String {
        model.temperature.map { String(format: "%.1f°", $0) } ?? "—°"
    }

    private var temperatureColor: Color {
        guard let t = model.temperature else { return accentBlue }
        if t >= 78 { return .red }
        if t >= 62 { return accentAmber }
        return accentBlue
    }

    private var uptime: String {
        let minutes = Int(ProcessInfo.processInfo.systemUptime / 60)
        return "\(minutes / 60) 小时 \(minutes % 60) 分钟"
    }

    var body: some View {
        Group {
            if #available(macOS 26.0, *) {
                GlassEffectContainer(spacing: 12) {
                    panelStack
                }
            } else {
                panelStack
            }
        }
        .padding(16)
        .frame(width: panelWidth)
        .background { ambientLiquidBackdrop }
        .alert("无法修改自动启动设置", isPresented: Binding(get: { model.settingsError != nil }, set: { if !$0 { model.settingsError = nil } })) {
            Button("好", role: .cancel) { model.settingsError = nil }
        } message: { Text(model.settingsError ?? "") }
    }

    private var panelStack: some View {
        VStack(spacing: 11) {
            header
            HStack(alignment: .top, spacing: 11) {
                cpuCard
                gpuCard
            }
            memoryCard
            processesCard
            footer
        }
    }

    /// 柔和液态背景（自适应系统浅色 / 深色模式，衬托 Liquid Glass 折射层次）
    private var ambientLiquidBackdrop: some View {
        ZStack {
            if colorScheme == .dark {
                LinearGradient(
                    colors: [
                        Color(red: 0.08, green: 0.11, blue: 0.18),
                        Color(red: 0.10, green: 0.13, blue: 0.20),
                        Color(red: 0.07, green: 0.10, blue: 0.15)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                Ellipse()
                    .fill(accentBlue.opacity(0.22))
                    .frame(width: 280, height: 220)
                    .blur(radius: 70)
                    .offset(x: -110, y: -180)
                Ellipse()
                    .fill(accentTeal.opacity(0.18))
                    .frame(width: 260, height: 200)
                    .blur(radius: 65)
                    .offset(x: 120, y: 170)
            } else {
                LinearGradient(
                    colors: [
                        Color(red: 0.89, green: 0.92, blue: 0.99),
                        Color(red: 0.95, green: 0.91, blue: 0.96),
                        Color(red: 0.84, green: 0.92, blue: 0.98)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                Ellipse()
                    .fill(Color.white.opacity(0.75))
                    .frame(width: 300, height: 220)
                    .blur(radius: 60)
                    .offset(x: 110, y: -170)
                Ellipse()
                    .fill(accentBlue.opacity(0.14))
                    .frame(width: 280, height: 200)
                    .blur(radius: 60)
                    .offset(x: -120, y: 200)
            }
        }
        .clipped()
    }

    private var header: some View {
        HStack(spacing: 10) {
            let iconShape = RoundedRectangle(cornerRadius: 12, style: .continuous)
            Group {
                if #available(macOS 26.0, *) {
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(accentBlue)
                        .frame(width: 34, height: 34)
                        .glassEffect(.regular, in: iconShape)
                } else {
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(accentBlue)
                        .frame(width: 34, height: 34)
                        .background(.thinMaterial, in: iconShape)
                }
            }
            .overlay {
                iconShape.strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.22 : 0.72), lineWidth: 0.8)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("实时监控")
                    .font(.system(size: 15.5, weight: .semibold))
                Text("Apple M4 Pro · 本机运行")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            LiquidPillBadge {
                HStack(spacing: 5) {
                    Circle()
                        .fill(accentTeal)
                        .frame(width: 5.5, height: 5.5)
                    Text("\(Int(refreshSeconds))秒刷新")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 2)
    }

    private var cpuCard: some View {
        LiquidGlassCard {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Label("CPU", systemImage: "cpu")
                        .font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    Text(temperatureText)
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(temperatureColor)
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(temperatureColor.opacity(0.13), in: Capsule())
                        .help("CPU 可读核心传感器均温；— 表示不可用")
                }

                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(percent(model.cpu?.total))
                        .font(.system(size: 30, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    Text("占用")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                .animation(.spring(response: 0.4, dampingFraction: 0.8), value: model.cpu?.total ?? -1)

                HistoryChart(history: model.history, key: \.cpu, color: accentBlue)

                VStack(spacing: 4.5) {
                    MetricRow(color: accentBlue, title: "用户", value: percent(model.cpu?.user))
                    MetricRow(color: .pink.opacity(0.85), title: "系统", value: percent(model.cpu?.system))
                    MetricRow(color: .gray.opacity(0.45), title: "闲置", value: percent(model.cpu?.idle))
                }
            }
        }
    }

    private var gpuCard: some View {
        LiquidGlassCard {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Label("GPU", systemImage: "square.3.layers.3d")
                        .font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    Text("M4 Pro")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }

                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(percent(model.gpu?.total))
                        .font(.system(size: 30, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    Text("占用")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                .animation(.spring(response: 0.4, dampingFraction: 0.8), value: model.gpu?.total ?? -1)

                HistoryChart(history: model.history, key: \.gpu, color: accentTeal)

                VStack(spacing: 4.5) {
                    MetricRow(color: accentTeal, title: "渲染", value: percent(model.gpu?.renderer))
                    MetricRow(color: accentAmber, title: "Tiler", value: percent(model.gpu?.tiler))
                    MetricRow(color: .gray.opacity(0.45), title: "曲线范围", value: "0–100%")
                }
            }
        }
    }

    private var memoryCard: some View {
        LiquidGlassCard(cornerRadius: 20, padding: 14) {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Label("RAM", systemImage: "memorychip")
                        .font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    Text(model.memory.map { "共 \(gib($0.total)) GiB" } ?? "读取失败")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }

                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(model.memory.map { gib($0.available) } ?? "—")
                        .font(.system(size: 26, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    Text("GiB 可用估算")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(model.memory.map { "完全空闲 \(gib($0.free)) GiB" } ?? "—")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                .animation(.spring(response: 0.4, dampingFraction: 0.8), value: model.memory?.available ?? 0)

                GeometryReader { geometry in
                    let ratio = model.memory.map { Double($0.available) / Double(max(1, $0.total)) } ?? 0
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.08))
                        Capsule()
                            .fill(LinearGradient(colors: [accentBlue, accentTeal], startPoint: .leading, endPoint: .trailing))
                            .frame(width: max(6, geometry.size.width * ratio))
                            .overlay(
                                Capsule().strokeBorder(Color.white.opacity(0.4), lineWidth: 0.5)
                            )
                            .animation(.spring(response: 0.45, dampingFraction: 0.8), value: ratio)
                    }
                }
                .frame(height: 7)
                .accessibilityLabel("内存可用比例")
                .accessibilityValue(model.memory.map { percent(100 * Double($0.available) / Double(max(1, $0.total))) } ?? "不可用")

                Text("包含可回收页，不等同于完全空闲空间")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary.opacity(0.85))
                    .help("估算 = free + inactive + speculative；不是保证可立即分配的容量")
            }
        }
    }

    private var processesCard: some View {
        LiquidGlassCard(cornerRadius: 20, padding: 14) {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Label("程序内存", systemImage: "square.stack.3d.up")
                        .font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    Text("TOP \(processLimit)")
                        .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 4) {
                        ForEach(model.processes.prefix(processLimit), id: \.path) { process in
                            let isRowHovered = (hoveredProcessPath == process.path)
                            HStack(spacing: 9) {
                                if process.path.hasSuffix(".app") {
                                    Image(nsImage: NSWorkspace.shared.icon(forFile: process.path))
                                        .resizable()
                                        .frame(width: 22, height: 22)
                                } else {
                                    Image(systemName: "gearshape.2")
                                        .font(.system(size: 14))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 22, height: 22)
                                }
                                VStack(alignment: .leading, spacing: 3.5) {
                                    HStack {
                                        Text(process.name)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer(minLength: 6)
                                        Text(String(format: "%.0f MiB", Double(process.bytes) / 1_048_576))
                                            .monospacedDigit()
                                            .foregroundStyle(.secondary)
                                    }
                                    .font(.system(size: 11.5, weight: .medium))

                                    GeometryReader { geometry in
                                        let ratio = Double(process.bytes) / Double(max(1, model.processes.first?.bytes ?? 1))
                                        ZStack(alignment: .leading) {
                                            Capsule().fill(Color.primary.opacity(0.06))
                                            Capsule()
                                                .fill(LinearGradient(colors: [accentBlue.opacity(0.75), accentTeal.opacity(0.55)], startPoint: .leading, endPoint: .trailing))
                                                .frame(width: max(4, geometry.size.width * ratio))
                                        }
                                    }
                                    .frame(height: 3.5)
                                }
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(isRowHovered ? Color.primary.opacity(0.06) : Color.clear)
                            )
                            .onHover { hovering in
                                hoveredProcessPath = hovering ? process.path : nil
                            }
                            .help(processTooltip(for: process))
                        }
                    }
                }
                .frame(height: 146)

                HStack {
                    Text(model.processMessage)
                    Spacer(minLength: 4)
                    Text("RSS · 含共享页")
                }
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary.opacity(0.8))
                .help("每 \(Int(processRefreshSeconds)) 秒刷新，按应用合并；共享页可能重复计数，与活动监视器口径不同")
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                Image(systemName: "clock")
                    .font(.system(size: 10))
                Text(uptime)
                    .font(.system(size: 10.5, weight: .medium))
            }
            .foregroundStyle(.secondary)

            Spacer()

            // 一键切换顶栏紧凑密度（液态玻璃透镜胶囊）
            LiquidDensityTabs(selection: $model.menuBarDensity)

            Menu {
                Section("顶栏显示模式") {
                    ForEach(MenuBarDensity.allCases) { mode in
                        Button {
                            model.menuBarDensity = mode
                        } label: {
                            if model.menuBarDensity == mode {
                                Label(mode.detailLabel, systemImage: "checkmark")
                            } else {
                                Text(mode.detailLabel)
                            }
                        }
                    }
                }
                Divider()
                Button {
                    NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
                } label: {
                    Label("打开活动监视器", systemImage: "waveform.path.ecg")
                }
                Toggle("登录后自动启动", isOn: Binding(get: { model.autoStart }, set: { _ in model.toggleAutoStart() }))
                Divider()
                Button("退出实时监控") { NSApp.terminate(nil) }
            } label: {
                let shape = Circle()
                Group {
                    if #available(macOS 26.0, *) {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                            .glassEffect(.regular, in: shape)
                    } else {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                            .background(.thinMaterial, in: shape)
                    }
                }
                .overlay {
                    shape.strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.2 : 0.6), lineWidth: 0.7)
                }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("设置与退出")
            .accessibilityLabel("设置与退出")
        }
        .padding(.horizontal, 2)
    }
}

// ===== 常见 macOS 系统进程悬停中文说明（保持原英文进程名不变） =====

private func processExplanation(for name: String) -> String? {
    let exact: [String: String] = [
        "com.apple.WebKit.WebContent": "Safari 及内嵌网页视图的网页渲染进程，标签页开得多时内存占用较高。",
        "com.apple.WebKit.GPU": "Safari 网页的图形与视频硬解渲染进程。",
        "com.apple.WebKit.Networking": "Safari 网页的网络连接、缓存与下载管理进程。",
        "WindowServer": "macOS 桌面窗口与图形合成核心，负责所有窗口、动画与毛玻璃渲染。",
        "mds_stores": "聚焦搜索（Spotlight）的本地文件索引存储服务，支持快速检索文件。",
        "mds": "聚焦搜索（Spotlight）主索引调度服务。",
        "mdworker_shared": "聚焦搜索的后台文件内容提取工作进程。",
        "com.apple.audio.SandboxHelper": "系统音频沙盒辅助进程，用于安全隔离运行音频插件与音效处理。",
        "coreaudiod": "macOS 核心音频守护进程，管理麦克风、扬声器与蓝牙音频流。",
        "kernel_task": "macOS 系统内核主进程，负责内存调度、硬件驱动与温控管理。",
        "Finder": "访达（macOS 文件管理器与桌面图标管理）。",
        "Dock": "程序坞、调度中心（Mission Control）与桌面壁纸管理。",
        "Spotlight": "聚焦搜索（⌘+Space）界面与搜索建议服务。",
        "ControlCenter": "菜单栏控制中心（Wi-Fi、蓝牙、音量、亮度等快捷面板）。",
        "NotificationCenter": "系统通知中心与桌面小组件管理服务。",
        "loginwindow": "用户登录会话管理与系统电源/休眠控制。",
        "bird": "iCloud 云盘（iCloud Drive）后台文件同步服务。",
        "cloudd": "iCloud 云端数据同步守护进程。",
        "photoanalysisd": "系统照片的后台人脸识别、场景分类与回忆分析服务。",
        "photolibraryd": "系统照片图库数据管理服务。",
        "mediaanalysisd": "系统图片与视频的实况文本（OCR）及视觉分析服务。",
        "backupd": "时间机器（Time Machine）后台自动备份服务。",
        "softwareupdated": "macOS 系统与安全更新检查下载服务。",
        "nsurlsessiond": "系统级后台网络下载与上传任务管理（如 App Store、iCloud）。",
        "bluetoothd": "系统蓝牙连接与外设通信服务。",
        "airportd": "系统 Wi-Fi 无线网络管理服务。",
        "corebrightnessd": "屏幕原彩显示、夜览与自动亮度调节服务。",
        "Siri": "Siri 语音助手服务。",
        "assistantd": "Siri 与听写功能的后台语音处理服务。",
        "SourceKitService": "Xcode / Swift 代码补全与语法分析服务。",
        "clangd": "C/C++ 语言服务器（代码补全与跳转分析）。",
        "node": "Node.js 运行时进程（前端构建工具、开发服务或语言服务）。"
    ]
    if let hit = exact[name] { return hit }
    if name.hasPrefix("com.apple.WebKit.") { return "Apple WebKit 网页引擎子进程（通常由 Safari 或内嵌网页应用拉起）。" }
    if name.hasPrefix("com.apple.audio.") { return "macOS 系统音频处理与插件沙盒进程。" }
    if name.hasPrefix("com.apple.iCloud") { return "Apple iCloud 云同步后台服务。" }
    if name.hasPrefix("com.apple.") { return "macOS 系统内置后台服务进程。" }
    return nil
}

private func processTooltip(for process: ProcessMemory) -> String {
    let header = "\(process.name) · \(process.count) 个进程 · RSS 合计"
    if let explanation = processExplanation(for: process.name) {
        return "\(header)\n说明：\(explanation)"
    }
    return header
}

// ===== 顶栏多密度自适应渲染器（原生模板图适配深浅色，固定宽度防抖动） =====

func menuBarImage(
    cpu: Double?,
    gpu: Double?,
    available: UInt64?,
    temperature: Double?,
    density: MenuBarDensity = .compact
) -> NSImage {
    let width = density.expectedWidth
    let image = NSImage(size: NSSize(width: width, height: 22), flipped: false) { _ in
        let leftPara = NSMutableParagraphStyle()
        leftPara.alignment = .left
        let centerPara = NSMutableParagraphStyle()
        centerPara.alignment = .center
        let rightPara = NSMutableParagraphStyle()
        rightPara.alignment = .right

        let boldFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)
        let subFont = NSFont.monospacedDigitSystemFont(ofSize: 9.0, weight: .medium)
        let primaryAttr: [NSAttributedString.Key: Any] = [
            .font: boldFont,
            .foregroundColor: NSColor.black,
            .paragraphStyle: leftPara
        ]
        let secondaryAttr: [NSAttributedString.Key: Any] = [
            .font: subFont,
            .foregroundColor: NSColor.black.withAlphaComponent(0.75),
            .paragraphStyle: leftPara
        ]
        let rightPrimaryAttr: [NSAttributedString.Key: Any] = [
            .font: boldFont,
            .foregroundColor: NSColor.black,
            .paragraphStyle: rightPara
        ]
        let rightSecondaryAttr: [NSAttributedString.Key: Any] = [
            .font: subFont,
            .foregroundColor: NSColor.black.withAlphaComponent(0.75),
            .paragraphStyle: rightPara
        ]

        let cpuStr = percent(cpu)
        let gpuStr = percent(gpu)
        let memStr = available.map { gib($0) + "G" } ?? "—"
        let tempStr = temperature.map { String(format: "%.0f°", $0) } ?? "—"

        switch density {
        case .compact:
            // 78pt 极简 2×2：左列 C 10% / G 13%，右列 9.1G / 41°（信息 100% 保留，宽度立减一半！）
            ("C \(cpuStr)" as NSString).draw(in: NSRect(x: 1, y: 10.5, width: 41, height: 11), withAttributes: primaryAttr)
            ("G \(gpuStr)" as NSString).draw(in: NSRect(x: 1, y: 0.5, width: 41, height: 11), withAttributes: secondaryAttr)
            (memStr as NSString).draw(in: NSRect(x: 42, y: 10.5, width: 35, height: 11), withAttributes: rightPrimaryAttr)
            (tempStr as NSString).draw(in: NSRect(x: 42, y: 0.5, width: 35, height: 11), withAttributes: rightSecondaryAttr)

        case .minimal:
            // 46pt 极简微缩：上行 C 10%，下行 41°（省 70% 空间）
            let minPrimary: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold),
                .foregroundColor: NSColor.black,
                .paragraphStyle: centerPara
            ]
            let minSecondary: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .medium),
                .foregroundColor: NSColor.black.withAlphaComponent(0.75),
                .paragraphStyle: centerPara
            ]
            ("C \(cpuStr)" as NSString).draw(in: NSRect(x: 0, y: 10.5, width: width, height: 11), withAttributes: minPrimary)
            (tempStr as NSString).draw(in: NSRect(x: 0, y: 0.5, width: width, height: 11), withAttributes: minSecondary)

        case .iconOnly:
            // 24pt 纯图标模式：精致心电波形图标，极致释放顶栏
            if let symbol = NSImage(systemSymbolName: "waveform.path.ecg", accessibilityDescription: "实时监控") {
                let config = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)
                let configured = symbol.withSymbolConfiguration(config) ?? symbol
                let iconSize = configured.size
                let drawRect = NSRect(
                    x: (width - iconSize.width) / 2,
                    y: (22 - iconSize.height) / 2,
                    width: iconSize.width,
                    height: iconSize.height
                )
                configured.draw(in: drawRect)
            }

        case .full:
            // 158pt 经典四列（保留备选）
            let columns: [(String, String, CGFloat)] = [
                (cpuStr, "CPU", 38), (gpuStr, "GPU", 38),
                (memStr, "可用", 46), (tempStr, "温度", 36)
            ]
            var x: CGFloat = 0
            for (value, label, colWidth) in columns {
                (value as NSString).draw(in: NSRect(x: x, y: 9, width: colWidth, height: 13), withAttributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
                    .foregroundColor: NSColor.black,
                    .paragraphStyle: centerPara
                ])
                (label as NSString).draw(in: NSRect(x: x, y: 0, width: colWidth, height: 10), withAttributes: [
                    .font: NSFont.systemFont(ofSize: 8, weight: .medium),
                    .foregroundColor: NSColor.black.withAlphaComponent(0.7),
                    .paragraphStyle: centerPara
                ])
                x += colWidth
            }
        }
        return true
    }
    image.isTemplate = true
    return image
}
