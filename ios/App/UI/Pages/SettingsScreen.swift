import LiveApp
import LiveCore
import SwiftUI

/// 設定。よく変える4つを上に、残りを何のための物かで分けて並べる。
struct SettingsScreen: View {
    private enum Board: String, Identifiable {
        case streamKey, split, dim
        var id: String { rawValue }
    }

    @Environment(AppModel.self) private var model
    @Environment(Boot.self) private var boot
    @State private var board: Board?
    @State private var forgetting = false
    @State private var erasing = false
    @State private var resetting = false
    @State private var signingOut = false

    private var settings: AppSettings { model.settings }
    private var readsChat: Bool { model.canSignIn || model.canReadPublicChat }

    var body: some View {
        ScrollPage(title: "設定") {
            ScreenHead(left: settings.leftHanded)
            Tiles(tiles: tiles)
            destination
            PageSection("電池と画面")
            SettingRow(title: "自動で省電力表示にする", icon: .dim, value: dimText(minutes: settings.dimAfterMinutes)) { board = .dim }
            contents
            about
            data
            if readsChat { DevelopedWithYouTube().padding(.top, 18) }
            AboutThisApp()
        }
        .task { model.loadProfile() }
        .panel(item: $board, dim: true) { panel($0) }
        .confirm("学んだ内容を消しますか", isPresented: $resetting, note: "次の配信から、設定したとおりの画質で始めます。", yes: "消す") { model.resetProfile() }
        .confirm(
            "ログアウトしますか", isPresented: $signingOut,
            note: "このアプリへの許可も取り消し、YouTube から受け取った題・数・投げ銭の記録を、この端末から消します。", yes: "ログアウト"
        ) { model.signOut() }
        .confirm(
            "YouTube のデータを消しますか", isPresented: $forgetting,
            note: "この端末に残っている、配信の題・視聴者数・高評価・コメント数・投げ銭の記録を消します。YouTube にある配信と、この端末の録画は残ります。", yes: "消す"
        ) { model.deleteYouTubeData() }
        .confirm(
            "この端末のデータを消しますか", isPresented: $erasing,
            note: "設定・場面・素材・配信キー・配信の記録と、このアプリの中の録画を消し、ログアウトします。元に戻せません。写真に保存した録画と、YouTube にある配信は残ります。",
            yes: "全部消す"
        ) { eraseEverything() }
    }

    private var tiles: [Tile] {
        var tiles = [
            Tile(title: "持つ手", value: settings.leftHanded ? "左手" : "右手", opens: .handSettings),
            Tile(title: "映像を2回触る", value: settings.doubleTapFlips ? "前後を切り替え" : "何もしない", opens: .handSettings),
        ]
        if readsChat { tiles.append(Tile(title: "コメントの字", value: "\(Int((settings.commentScale * 100).rounded()))%", opens: .lookSettings)) }
        tiles.append(Tile(title: "操作の面", value: lightText(settings.panelLight), opens: .lookSettings))
        return tiles
    }

    @ViewBuilder
    private var destination: some View {
        PageSection("配信")
        if model.canSignIn {
            if model.auth == .signedIn {
                SettingRow(title: "YouTube からログアウト", note: model.account.channel?.title, icon: .person) { signingOut = true }
            } else {
                SettingRow(title: "YouTube にログイン", icon: .person) { model.signIn() }
            }
        }
        SettingRow(title: "配信キー", icon: .key, value: model.hasKey ? "保存してあります" : "まだありません") { board = .streamKey }
        SettingRow(title: "画質", icon: .film, value: qualityText(settings.quality)) { model.open(.quality) }
        if model.isOn(.personalization) {
            SwitchRow(
                title: "いつもの配信に合わせる", note: "熱や回線の実績から、始めるときの画質を決めます。この端末の中だけで行います",
                isOn: model.profile?.enabled == true, onChange: model.setPersonalize
            )
            .disabled(model.profile == nil)
            if let count = model.profile?.outcomes.count, count > 0 { SettingRow(title: "学んだ内容を消す", value: "\(count)回ぶん") { resetting = true } }
        }
        if model.isOn(.recording) {
            SwitchRow(title: "配信と同時に録画する", note: "\(settings.recordSplitMinutes)分ごとに、ファイルを分けて残します", isOn: settings.autoRecord) { on in
                model.change { $0.autoRecord = on }
            }
            SettingRow(title: "録画のファイルを分ける長さ", value: "\(settings.recordSplitMinutes)分") { board = .split }.disabled(model.status.isOnAir)
        }
        SwitchRow(title: "通話中はマイクを切る", note: "話した内容が、配信に入らないようにします", isOn: settings.muteDuringCalls) { on in
            model.change { $0.muteDuringCalls = on }
        }
    }

    @ViewBuilder
    private var contents: some View {
        PageSection("配信の中身")
        if model.canUseAccount, model.auth == .signedIn { SettingRow(title: "予約した配信", icon: .calendar) { model.open(.reservations) } }
        SettingRow(title: "過去の配信", icon: .history, value: model.recaps.isEmpty ? nil : "\(model.recaps.count)回") { model.open(.recaps) }
        SettingRow(title: "素材", note: "場面に置く画像・動画と、流す曲", icon: .library) { model.open(.assets) }
    }

    @ViewBuilder
    private var about: some View {
        PageSection("このアプリについて")
        SettingRow(title: "お知らせ", icon: .horn, badge: model.hasNews) { model.open(.notices) }
        SettingRow(title: "要望を送る", note: "困ったこと・ほしい機能", icon: .mail) { model.open(.feedback) }
        if !model.status.isOnAir, model.canUseCompanion {
            SettingRow(title: "リモコンとして使う", note: "もう1台の配信を、この端末で操作します", icon: .remote) { model.open(.companionRemote) }
        }
        SettingRow(title: "規約と許可", icon: .document) { model.open(.rules) }
        SettingRow(title: "使っている部品", icon: .info) { model.open(.licenses) }
    }

    @ViewBuilder
    private var data: some View {
        Group {
            if model.canUseAccount || model.canReadPublicChat {
                SettingRow(title: "YouTube のデータを消す", note: "配信の題・視聴者数・コメント数・投げ銭の記録") { forgetting = true }
            }
            SettingRow(title: "この端末のデータを消す", note: "設定・場面・素材・録画・配信の記録の全部") { erasing = true }
        }
        .disabled(!model.canDeleteData)
        if !model.canDeleteData { PageNote("配信中は消せません。") }
    }

    @ViewBuilder
    private func panel(_ board: Board) -> some View {
        let close = { self.board = nil }
        switch board {
        case .streamKey: BottomPanel(title: "配信キー", onClose: close) { StreamKeySection(onClose: close) }
        case .split: pick("録画のファイルを分ける長さ", \.recordSplitMinutes, AppSettings.splitMinutes, close) { "\($0)分" }
        case .dim: pick("自動で省電力表示にする", \.dimAfterMinutes, AppSettings.dimMinutes, close) { dimText(minutes: $0) }
        }
    }

    private func pick(
        _ title: String, _ path: WritableKeyPath<AppSettings, Int> & Sendable, _ options: [Int], _ close: @escaping () -> Void, _ label: @escaping (Int) -> String
    ) -> some View {
        let now = settings[keyPath: path]
        return BottomPanel(title: title, onClose: close) {
            // 前の版で選んだ値が選べなくなっていても、いまの値を見せる。
            ForEach(options.contains(now) ? options : options + [now], id: \.self) { option in
                PickRow(title: label(option), selected: option == now) {
                    model.change { $0[keyPath: path] = option }
                    close()
                }
            }
        }
    }

    private func eraseEverything() {
        let model = model
        Task {
            if await boot.deleteEverything() { boot.model?.say("この端末のデータを消しました") } else { model.say("消せませんでした") }
        }
    }
}

/// いまの配信の画面を、下のほうだけ大きく見せる。下の4つで変わる所。
private struct ScreenHead: View {
    let left: Bool

    var body: some View {
        HeadPlace {
            Text("いまの\n配信の画面").textStyle(.heading).accessibilityAddTraits(.isHeader)
            Words("下の4つで変わります", .note)
        } picture: { _ in
            Color.clear.frame(width: 190, height: 140).overlay(alignment: .bottom) {
                ZStack(alignment: .bottom) {
                    Circle().fill(Paint.ink).frame(width: 218, height: 218).offset(y: 42)
                    LiveSketch(left: left)
                        .clipShape(.rect(cornerRadius: 12))
                        .padding(5)
                        .background(Paint.ink, in: .rect(cornerRadius: 16))
                        .padding(5)
                        .background(Paint.white, in: .rect(cornerRadius: 20))
                        .frame(width: 172, height: 340)
                        .rotationEffect(.degrees(-9))
                        .offset(y: 28)
                }
            }
        }
    }
}

private struct Tile {
    let title, value: String
    let opens: AppScreen
}

/// 2列の札。字を大きくしているときは、値が折れて読みにくいので1列にする。
private struct Tiles: View {
    let tiles: [Tile]
    @Environment(AppModel.self) private var model
    @TextScale private var scale

    var body: some View {
        let columns = scale > 1.5 ? 1 : 2
        ForEach(Array(stride(from: 0, to: tiles.count, by: columns)), id: \.self) { first in
            HStack(spacing: 0) {
                ForEach(first..<min(first + columns, tiles.count), id: \.self) { index in
                    if index > first { Paint.groove.frame(width: Space.hairline) }
                    cell(tiles[index])
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .groove()
        }
    }

    private func cell(_ tile: Tile) -> some View {
        Button { model.open(tile.opens) } label: {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    Words(tile.title, .label).foregroundStyle(Paint.text2)
                    Words(tile.value, .button)
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                LineIcon(.next, size: 20)
            }
            .padding(.leading, Space.edge)
            .padding(.trailing, 8)
            .padding(.vertical, 9)
            .frame(minHeight: 72, maxHeight: .infinity)
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
    }
}

/// 名前と版。
private struct AboutThisApp: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 16) {
            ArtImage(.mark).frame(width: 76, height: 76)
            VStack(alignment: .leading, spacing: 0) {
                Text(appName).textStyle(.title)
                Words("版 \(model.services.app.version)", .row)
            }
        }
        .padding(.horizontal, Space.edge)
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { Paint.yellow.padding(.horizontal, -400) }
        .onYellow()
        .padding(.top, 18)
        .accessibilityElement(children: .combine)
    }
}
