import LiveApp
import LiveCore
import LiveMediaCore
import LiveStream
import SwiftUI

struct LiveHeader: View {
    let nowMs: Int64
    @Binding var panel: PanelKind?

    @Environment(AppModel.self) private var model

    var body: some View {
        let status = model.status
        HStack(alignment: .top, spacing: 8) {
            FlowLayout(spacing: 6) {
                if let started = status.startedAtMs {
                    let connected = status.publish.isLive
                    SlabTag(color: connected ? .red : .slab) {
                        Rectangle().frame(width: 8, height: 8)
                        Text("LIVE")
                        Text(clockText(ms: nowMs - started))
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(connected ? "配信中" : "つなぎ直しています") \(durationText(ms: nowMs - started))")
                }
                if let viewers = status.viewers {
                    SlabTag {
                        LineIcon(.people, size: 16)
                        Text(countText(viewers))
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("YouTube で見ている人 \(countText(viewers))人")
                }
                if let likes = status.likes {
                    SlabTag {
                        LineIcon(.thumbUp, size: 16)
                        Text(countText(likes))
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("YouTube の高評価 \(countText(likes))")
                }
                if status.startedAtMs != nil {
                    Button { panel = .status } label: {
                        SlabTag {
                            Text(speedText(kbps: status.sentKbps))
                            if status.quality.map({ $0.thermalLevel >= .hot }) == true {
                                LineIcon(.heat, size: 16, label: "本体が熱い").foregroundStyle(Paint.danger)
                            }
                            if let percent = model.device.batteryPercent { Text("\(percent)%") }
                        }
                    }
                    .accessibilityHint("配信の状態を見る")
                }
                if status.isRecording {
                    SlabTag {
                        LineIcon(.record, size: 16).foregroundStyle(Paint.red)
                        Text("録画")
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("録画中")
                }
                if let broadcast = status.broadcast {
                    Button { panel = .broadcast } label: {
                        SlabTag {
                            LineIcon(.edit, size: 16)
                            Text(broadcast.title).lineLimit(1).frame(maxWidth: 150)
                        }
                    }
                    .accessibilityHint("題と公開範囲を変える")
                }
                if status.broadcast == nil, status.publicLive == nil, status.stage == .live, model.canReadPublicChat {
                    Button { panel = .publicChat } label: {
                        SlabTag {
                            LineIcon(.comment, size: 16)
                            Text("コメントを読む")
                        }
                    }
                }
            }
            .buttonStyle(PressStyle())
            if status.stage == .live {
                Button { panel = .end } label: {
                    Text("終了")
                        .textStyle(.label)
                        .foregroundStyle(Paint.red)
                        .padding(.horizontal, 20)
                        .frame(minHeight: 48)
                        .background(Paint.white, in: CutShape(corner: .bottomLeading))
                }
                .buttonStyle(PressStyle())
                .accessibilityHint("配信を終える")
            }
        }
    }
}

struct LiveNotices: View {
    let nowMs: Int64

    @Environment(AppModel.self) private var model

    var body: some View {
        let notices = liveNotices(
            status: model.status, device: model.device, chat: model.hasChat ? model.chat.connection : nil, scene: model.scenes.active,
            externalCamera: model.externalCamera
        )
        ForEach(notices, id: \.text) { notice in
            NoticeView(notice: notice, nowMs: nowMs) { action in
                switch action {
                case .end: model.end(completeBroadcast: false)
                case .dismissProblem: model.dismissApiProblem()
                case .dismissLowered: model.dismissStartedLowered()
                case .dismissSetup: model.dismissSetupProblems()
                case .showCamera: model.setCameraOff(false)
                case .skipOpening: model.skipOpening()
                case .openExternalCamera: model.open(.externalCamera)
                case .openScreenShare: model.open(.screenShare)
                case .retryPreview, .useOwnSettings: break
                }
            }
        }
    }
}
