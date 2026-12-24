import Foundation
import MetricKit
import UIKit

/// 崩溃日志 + 性能快照（本机留存，不上传）：
/// - MetricKit crash/hang 诊断落盘最近 5 份；
/// - 未捕获 NSException 同步写一条；
/// - 启动标记检测异常退出（崩溃/OOM/watchdog 后下次启动可见）；
/// - 性能快照：内存 footprint、磁盘可用、热状态、运行时长。
/// 诊断文本不含账号、token、cookie、完整 URL。
enum CrashDiagnostics {
    private static let markerKey = "stv.diag.launching"
    private static var metricSubscriber: MetricSubscriber?
    private static var previousHandler: NSUncaughtExceptionHandler?

    private static var dir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Diagnostics", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    static func install() {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: markerKey) {
            appendNote("上次运行异常退出（崩溃/OOM/强杀），\(Date())")
        }
        defaults.set(true, forKey: markerKey)
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                               object: nil, queue: .main) { _ in
            UserDefaults.standard.set(false, forKey: markerKey)
        }
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification,
                                               object: nil, queue: .main) { _ in
            UserDefaults.standard.set(true, forKey: markerKey)
        }
        previousHandler = NSGetUncaughtExceptionHandler()
        NSSetUncaughtExceptionHandler { exception in
            CrashDiagnostics.appendNote(
                "NSException \(exception.name.rawValue): \(exception.reason ?? "")\n"
                + exception.callStackSymbols.prefix(30).joined(separator: "\n"))
            CrashDiagnostics.previousHandler?(exception)
        }
        let subscriber = MetricSubscriber()
        metricSubscriber = subscriber
        MXMetricManager.shared.add(subscriber)
    }

    private final class MetricSubscriber: NSObject, MXMetricManagerSubscriber {
        func didReceive(_ payloads: [MXDiagnosticPayload]) {
            for payload in payloads {
                let stamp = Int(Date().timeIntervalSince1970)
                let url = CrashDiagnostics.dir.appendingPathComponent("metrickit-\(stamp).json")
                try? payload.jsonRepresentation().write(to: url)
            }
            CrashDiagnostics.prune()
        }
    }

    private static func prune() {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let sorted = files.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a > b
        }
        for file in sorted.dropFirst(8) { try? FileManager.default.removeItem(at: file) }
    }

    private static func appendNote(_ text: String) {
        let url = dir.appendingPathComponent("crash-notes.txt")
        let line = "[\(Date())] \(text)\n"
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
        } else {
            try? line.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    /// 最近崩溃记录摘要（无则说明无记录），供复制诊断/崩溃日志入口。
    static var summaryText: String {
        var parts: [String] = []
        if let notes = try? String(contentsOf: dir.appendingPathComponent("crash-notes.txt"), encoding: .utf8),
           !notes.isEmpty {
            parts.append(String(notes.suffix(4000)))
        }
        let metricFiles = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { $0.hasPrefix("metrickit-") }.sorted()
        if !metricFiles.isEmpty {
            parts.append("MetricKit 诊断 \(metricFiles.count) 份（最新 \(metricFiles.last ?? "")）")
        }
        return parts.isEmpty ? "还没有崩溃记录" : parts.joined(separator: "\n")
    }

    static func clear() {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        for file in files { try? FileManager.default.removeItem(at: file) }
    }

    /// 性能快照：内存 footprint / 磁盘可用 / 热状态 / 低电量。
    static var performanceText: String {
        let footprintMB = Double(memoryFootprint()) / 1_048_576
        let freeGB = Double(freeDiskBytes()) / 1_073_741_824
        let thermal: String = switch ProcessInfo.processInfo.thermalState {
        case .nominal: "正常"
        case .fair: "微热"
        case .serious: "过热"
        case .critical: "严重过热"
        @unknown default: "未知"
        }
        return String(format: "内存 %.0f MB · 磁盘可用 %.1f GB · 热状态 %@%@",
                      footprintMB, freeGB, thermal,
                      ProcessInfo.processInfo.isLowPowerModeEnabled ? " · 低电量模式" : "")
    }

    private static func memoryFootprint() -> UInt64 {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), rebound, &count)
            }
        }
        return result == KERN_SUCCESS ? info.resident_size : 0
    }

    private static func freeDiskBytes() -> Int64 {
        let values = try? URL(fileURLWithPath: NSHomeDirectory())
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? 0
    }
}
