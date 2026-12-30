import Synchronization

/// いまの値と、その移り変わり。読む側の口（Kotlin の `StateFlow` にあたる）。
///
/// 遅い読み手には途中の値を飛ばして、いちばん新しい値だけを渡す。前と等しい値は知らせない。
public final class StateValue<Value: Equatable & Sendable>: Sendable {
    private struct Storage {
        var value: Value
        var nextID = 0
        var readers: [Int: AsyncStream<Value>.Continuation] = [:]
    }

    private let storage: Mutex<Storage>

    fileprivate init(_ value: Value) {
        storage = Mutex(Storage(value: value))
    }

    deinit {
        storage.withLock { state in
            for reader in state.readers.values { reader.finish() }
        }
    }

    public var value: Value { storage.withLock { $0.value } }

    /// 最初にいまの値を渡し、以後は変わるたびに渡す。読むのをやめれば外れる。
    public func values() -> AsyncStream<Value> {
        let (stream, continuation) = AsyncStream.makeStream(of: Value.self, bufferingPolicy: .bufferingNewest(1))
        let id = storage.withLock { state in
            state.nextID += 1
            state.readers[state.nextID] = continuation
            continuation.yield(state.value)
            return state.nextID
        }
        continuation.onTermination = { [weak self] _ in
            _ = self?.storage.withLock { $0.readers.removeValue(forKey: id) }
        }
        return stream
    }

    fileprivate func set(_ value: Value) {
        storage.withLock { state in
            guard state.value != value else { return }
            state.value = value
            for reader in state.readers.values { reader.yield(value) }
        }
    }
}

/// 値を変える側の口。持ち主だけが持ち、外には `state` を見せる。
public struct StateSource<Value: Equatable & Sendable>: Sendable {
    public let state: StateValue<Value>

    public init(_ value: Value) {
        state = StateValue(value)
    }

    public var value: Value { state.value }

    public func send(_ value: Value) {
        state.set(value)
    }
}
