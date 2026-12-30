import LiveCore

/// `testdata/control/` の1ファイル。
package struct ControlCase: Codable {
    package struct Step: Codable {
        /// `input` の時刻だけを進めて、合計 `times` 回渡す。
        package struct Repeat: Codable {
            package let times: Int
            package let everyMs: Int64
        }

        package let input: ControlInput
        package let `repeat`: Repeat?
        package let expect: JSONValue

        func inputs() throws -> [ControlInput] {
            guard let again = self.repeat else { return [input] }
            guard again.times >= 1, again.everyMs >= 1 else { throw ContractError("repeat は1以上") }
            return (0..<again.times).map { input.moved(by: Int64($0) * again.everyMs) }
        }
    }

    package let name: String
    package let config: QualityConfig?
    package let steps: [Step]

    package static func all() throws -> [ControlCase] { try TestData.cases("control") }

    /// 見本を全部流し、合わないところを返す。空なら合格。
    package func run(_ make: (QualityConfig) -> some QualityController) throws -> [String] {
        var controller = make(config ?? QualityConfig())
        return try steps.enumerated().flatMap { i, step in
            for input in try step.inputs() { controller.accept(input) }
            return Expect.mismatches(step.expect, try TestData.json(controller.state), "\(name) steps[\(i)]")
        }
    }
}

/// `testdata/control-trace/` の1ファイル。状態が変わった時点と中身が1つ残らず同じことを見る。
package struct ControlTrace: Codable {
    package struct Change: Codable, Equatable {
        package let index: Int
        package let state: QualityState
    }

    package let name: String
    package let config: QualityConfig?
    package let inputs: [ControlInput]
    package let changes: [Change]

    package static func all() throws -> [ControlTrace] { try TestData.cases("control-trace") }

    package func changes(of make: (QualityConfig) -> some QualityController) -> [Change] {
        var controller = make(config ?? QualityConfig())
        return inputs.enumerated().compactMap { i, input in
            let before = controller.state
            let after = controller.accept(input)
            return after == before ? nil : Change(index: i, state: after)
        }
    }
}

extension ControlInput {
    fileprivate func moved(by ms: Int64) -> ControlInput {
        switch self {
        case .thermal(let input):
            .thermal(ThermalInput(
                atMs: input.atMs + ms, status: input.status, headroom: input.headroom, batteryC: input.batteryC,
                cameraStatus: input.cameraStatus
            ))
        case .network(let input):
            .network(NetworkInput(
                atMs: input.atMs + ms, connected: input.connected, queuedMs: input.queuedMs, queuedBytes: input.queuedBytes,
                sentKbps: input.sentKbps, droppedVideoFrames: input.droppedVideoFrames
            ))
        case .tick(let input):
            .tick(TickInput(atMs: input.atMs + ms))
        }
    }
}

/// `testdata/profile/` の1ファイル。
package struct ProfileCase: Codable {
    package let name: String
    package let profile: StreamProfile
    package let context: StartContext
    package let expect: JSONValue

    package static func all() throws -> [ProfileCase] { try TestData.cases("profile") }

    package func run(_ personalizer: some Personalizer) throws -> [String] {
        Expect.mismatches(expect, try TestData.json(personalizer.suggest(profile: profile, context: context)), name)
    }
}

/// `testdata/metrics/` の1ファイル。
package struct MetricsCase: Codable {
    package let name: String
    package let header: SessionHeader
    package let records: [LogRecord]
    package let expect: JSONValue

    package static func all() throws -> [MetricsCase] { try TestData.cases("metrics") }

    package func run() throws -> [String] {
        var summary = SummaryAccumulator(header: header)
        for record in records { summary.add(record) }
        return Expect.mismatches(expect, try TestData.json(summary.summary()), name)
    }
}

/// `testdata/insights/` の1ファイル。
package struct InsightsCase: Codable {
    /// 開始から `atMs` に起きたこと。`times` があれば、`everyMs` ずつ進めてくり返す。
    package struct Step: Codable {
        package let atMs: Int64
        package let events: [ChatEvent]?
        /// この時刻に投稿された、普通のコメントの件数。
        package let texts: Int?
        package let viewers: Int64?
        package let likes: Int64?
        package let times: Int?
        package let everyMs: Int64?
    }

    package let name: String
    package let startedAtEpochMs: Int64
    package let steps: [Step]
    package let expect: JSONValue

    package static func all() throws -> [InsightsCase] { try TestData.cases("insights") }

    package func run() throws -> [String] {
        var recorder = InsightsRecorder(startedAtEpochMs: startedAtEpochMs)
        for step in steps {
            for i in 0..<(step.times ?? 1) {
                let now = startedAtEpochMs + step.atMs + Int64(i) * (step.everyMs ?? 0)
                let text = ChatEvent.text(.init(id: "t", publishedAtMs: now, author: ChatAuthor(channelId: "UC-a", displayName: "見本"), text: "見本"))
                recorder.accept((step.events ?? []) + Array(repeating: text, count: step.texts ?? 0), nowEpochMs: now)
                recorder.statistics(atEpochMs: now, viewers: step.viewers, likes: step.likes)
            }
        }
        return Expect.mismatches(expect, try TestData.json(recorder.snapshot()), name)
    }
}

/// `testdata/remote/` の1ファイル。`remote` が届いた設定そのもの。書いていなければ、届かなかったとする。
package struct RemoteCase: Codable {
    package let name: String
    package let remote: JSONValue?
    package let context: RemoteContext
    package let expect: JSONValue

    package static func all() throws -> [RemoteCase] { try TestData.cases("remote") }

    package func run() throws -> [String] {
        let text = try remote.map { String(decoding: try $0.data(), as: UTF8.self) }
        return Expect.mismatches(expect, try TestData.json(RemoteConfigReader.read(text, context: context)), name)
    }
}

/// `testdata/chat/api/` の1ファイル。
package struct ChatApiCase: Codable {
    package struct Expected: Codable, Equatable {
        package let events: [ChatEvent]
        package let nextPageToken: String?
        package let pollingIntervalMs: Int64?
        package let offlineAtMs: Int64?
    }

    package let name: String
    package let response: JSONValue
    package let expect: Expected

    package static func all() throws -> [ChatApiCase] { try TestData.cases("chat/api") }

    package func read() throws -> Expected {
        let page = try ChatApiCodec.decodePage(try response.data(), nowMs: 0)
        return Expected(
            events: page.events, nextPageToken: page.nextPageToken,
            pollingIntervalMs: page.pollingIntervalMs, offlineAtMs: page.offlineAtMs
        )
    }
}

/// `testdata/chat/hub/` の1ファイル。取得口が順に返す束と、窓口の結果。
package struct ChatHubCase: Codable {
    /// `open` 番目（0から）を受け取り終えたら `eventId` を固定する。
    package struct PinStep: Codable {
        package let open: Int
        package let eventId: String
    }

    package struct Expected: Codable {
        package let received: Int64
        package let receivedSupport: Int64
        package let duplicates: Int64
        /// 受け手に渡った出来事の `dedupeKey` を、届いた順に。
        package let delivered: [String]
        /// 最後に固定が残っているコメントの ID。
        package let pinnedId: String?
        /// 画面に残ってはいけないコメントの ID。
        package let notDisplayed: [String]?
    }

    package let name: String
    package let opens: [[ChatEvent]]
    package let pinAfterOpen: PinStep?
    package let expect: Expected

    package static func all() throws -> [ChatHubCase] { try TestData.cases("chat/hub") }
}
