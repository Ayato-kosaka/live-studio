import AVFoundation
import CallKit
import Foundation
import LiveApp
import LiveCore
import Network
import Synchronization
import UIKit

/// 端末の見張り。どれも OS からの知らせで動き、自分からは見に行かない（電池と熱のため）。
/// 電池の温度は、iPhone では取る口が無い。
final class DeviceWatch: NSObject, DeviceMonitor, CXCallObserverDelegate, @unchecked Sendable {
    // 変わるものは全部、自分で鍵を持つ。ほかは作るときに決まる。
    private let source = StateSource(DeviceState())
    private let latest = Mutex(DeviceState())
    private let listeners = Mutex<[UUID: AsyncStream<Void>.Continuation]>([:])
    private let last = Mutex<(cpuSec: Double, at: ContinuousClock.Instant)?>(nil)
    private let queue = DispatchQueue(label: "device")
    private let monitor = NWPathMonitor()
    private let calls = CXCallObserver()

    var state: StateValue<DeviceState> { source.state }

    @MainActor
    override init() {
        super.init()
        UIDevice.current.isBatteryMonitoringEnabled = true
        readBattery()
        readHeat()
        let center = NotificationCenter.default
        for name in [UIDevice.batteryLevelDidChangeNotification, UIDevice.batteryStateDidChangeNotification] {
            center.addObserver(self, selector: #selector(batteryChanged), name: name, object: nil)
        }
        center.addObserver(self, selector: #selector(heatChanged), name: ProcessInfo.thermalStateDidChangeNotification, object: nil)
        calls.setDelegate(self, queue: queue)
        let talking = Self.talking(calls)
        change { $0.inCall = talking }
        monitor.pathUpdateHandler = { [weak self] path in self?.onPath(path) }
        monitor.start(queue: queue)
    }

    /// 知らせは別々のスレッドに届く。読んで書き戻すあいだに、ほかの変化を消さない。
    private func change(_ change: (inout DeviceState) -> Void) {
        latest.withLock {
            change(&$0)
            source.send($0)
        }
    }

    @objc private func batteryChanged() { Task { @MainActor in readBattery() } }

    @objc private func heatChanged() { readHeat() }

    @MainActor
    private func readBattery() {
        let device = UIDevice.current
        // 測れないあいだは -1。
        let percent = device.batteryLevel < 0 ? nil : Int((device.batteryLevel * 100).rounded())
        let charging: Bool? = switch device.batteryState {
        case .charging, .full: true
        case .unplugged: false
        default: nil
        }
        change {
            $0.batteryPercent = percent
            $0.charging = charging
        }
    }

    private func readHeat() {
        let status: ThermalStatus = switch ProcessInfo.processInfo.thermalState {
        case .nominal: .none
        case .fair: .light
        case .serious: .severe
        case .critical: .critical
        @unknown default: .none
        }
        change { $0.thermal = status }
    }

    private func onPath(_ path: NWPath) {
        let online = path.status == .satisfied
        let kind: NetworkKind? = !online ? nil : path.usesInterfaceType(.wifi) ? .wifi : path.usesInterfaceType(.cellular) ? .cellular : .other
        change {
            $0.online = online
            $0.network = kind
        }
        // 回線は同じでも、つながり直したときに知らせる（待っている送信が、すぐ試し直せるように）。
        if online { for listener in listeners.withLock({ Array($0.values) }) { listener.yield() } }
    }

    func callObserver(_ observer: CXCallObserver, callChanged call: CXCall) {
        let talking = Self.talking(observer)
        change { $0.inCall = talking }
    }

    /// 出た通話だけ。鳴っているだけの着信では、マイクを切らない。
    private static func talking(_ observer: CXCallObserver) -> Bool { observer.calls.contains { $0.hasConnected && !$0.hasEnded } }

    func networkChanges() -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { listener in
            let id = UUID()
            listeners.withLock { $0[id] = listener }
            listener.onTermination = { [weak self] _ in self?.listeners.withLock { $0[id] = nil } }
        }
    }

    func hasCameraAndMicrophone() -> Bool { Permissions.cameraAndMicrophone }

    func processLoad() -> ProcessLoad {
        var usage = rusage()
        var cpu: Float?
        if getrusage(RUSAGE_SELF, &usage) == 0 {
            func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1e6 }
            let spent = seconds(usage.ru_utime) + seconds(usage.ru_stime)
            let now = ContinuousClock.now
            let before = last.withLock { last in
                defer { last = (spent, now) }
                return last
            }
            if let before {
                let passed = (now - before.at) / .seconds(1)
                // 端末の全部のコアを使い切ったら 100。
                if passed > 0 { cpu = Float((spent - before.cpuSec) / passed / Double(ProcessInfo.processInfo.activeProcessorCount) * 100) }
            }
        }
        return ProcessLoad(cpuPercent: cpu, memoryMb: Self.memoryMb())
    }

    /// OS がアプリを終わらせるかどうかを決めるのに使う数。
    private static func memoryMb() -> Int? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let done = withUnsafeMutablePointer(to: &info) { info in
            info.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return done == KERN_SUCCESS ? Int(info.phys_footprint / 1_000_000) : nil
    }
}
