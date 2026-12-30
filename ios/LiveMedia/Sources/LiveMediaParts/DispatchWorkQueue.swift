import Dispatch
import LiveMediaCore

/// 仕事の列。時刻はカメラと音の時刻と同じ、端末が起きているあいだだけ進む時計。
package final class DispatchWorkQueue: WorkQueue {
    private let queue: DispatchQueue

    package init(_ label: String, qos: DispatchQoS) { queue = DispatchQueue(label: "live.\(label)", qos: qos, autoreleaseFrequency: .workItem) }

    package var nowNs: Int64 { Int64(DispatchTime.now().uptimeNanoseconds) }

    package func post(_ work: @escaping @Sendable () -> Void) { queue.async(execute: work) }

    @discardableResult
    package func post(afterNs: Int64, _ work: @escaping @Sendable () -> Void) -> WorkTicket {
        let ticket = WorkTicket()
        queue.asyncAfter(deadline: .now() + .nanoseconds(Int(max(afterNs, 0)))) { ticket.run(work) }
        return ticket
    }
}
