import LiveApp
import LiveCore
import PhotosUI
import SwiftUI

/// 説明・カテゴリ・サムネイル・遅延（F-31）。変えたものは、次の配信にも使う。
struct SetupScreen: View {
    @Environment(AppModel.self) private var model
    @State private var description = ""
    @State private var choosingCategory = false
    @State private var photo: PhotosPickerItem?

    var body: some View {
        let setup = model.settings.setup
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Note(text: "変えるまで、次の配信にも使います。")
                SectionLabel(title: "サムネイル")
                thumbnail
                HStack(spacing: 10) {
                    let title = model.settings.thumbnailAssetId == nil ? "画像を選ぶ" : "替える"
                    PhotosPicker(selection: $photo, matching: .images) {
                        SecondaryLabel(title: title, icon: "photo")
                    }
                    .buttonStyle(.plain)
                    if model.settings.thumbnailAssetId != nil {
                        SecondaryButton(title: "外す", icon: "trash") { Task { await model.setThumbnail(jpeg: nil) } }
                    }
                }
                SectionLabel(title: "説明")
                TextField("説明", text: $description, axis: .vertical)
                    .lineLimit(3...8)
                    .field()
                    .onAppear { description = setup.description }
                    .onChange(of: description) {
                        let kept = LiveApp.clipped(description, to: BroadcastSetup.maxDescription)
                        if kept != description { description = kept }
                        if description != model.settings.setup.description { model.changeSetup(description: description) }
                    }
                LabeledAction(label: "カテゴリ", value: categoryText(setup.categoryId)) {
                    SecondaryButton(title: "選ぶ") {
                        choosingCategory = true
                        Task { await model.loadCategories() }
                    }
                }
                Text("遅延")
                Choice(options: Latency.allCases, selected: setup.latency, label: latencyText) { model.changeSetup(latency: $0) }
                Note(text: latencyNote(setup.latency))
                SwitchRow(title: "見る人が巻き戻せる", isOn: setup.dvr) { model.changeSetup(dvr: $0) }
            }
            .padding(20)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) { PrimaryButton(title: "決める") { model.back() }.padding(20) }
        .page("配信の設定")
        .task { await model.loadCategories() }
        .onChange(of: photo) {
            guard let photo else { return }
            self.photo = nil
            Task {
                guard let data = try? await photo.loadTransferable(type: Data.self), let jpeg = await Pictures.thumbnail(data) else {
                    return model.say("この画像は使えません")
                }
                await model.setThumbnail(jpeg: jpeg)
            }
        }
        .sheet(isPresented: $choosingCategory) {
            Panel(title: "カテゴリ", onClose: { choosingCategory = false }) {
                FlowLayout {
                    category(nil, "決めない")
                    ForEach(model.categories) { category($0.id, $0.title) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if model.categories.isEmpty { Note(text: "カテゴリを読めませんでした。") }
            }
            .presentationDetents([.medium, .large])
        }
    }

    private func category(_ id: String?, _ title: String) -> some View {
        ChoiceChip(title: title, selected: model.settings.setup.categoryId == id) {
            model.changeSetup(categoryId: .some(id))
            choosingCategory = false
        }
    }

    private func categoryText(_ id: String?) -> String {
        guard let id else { return "決めていません" }
        return model.categories.first { $0.id == id }?.title ?? "選んであります"
    }

    private var thumbnail: some View {
        Group {
            if let id = model.settings.thumbnailAssetId {
                AssetImage(id: id, pixels: 640).scaledToFill()
            } else {
                Image(systemName: "photo").font(.title).foregroundStyle(Palette.textMuted)
            }
        }
        .frame(width: 208, height: 117)
        .background(Palette.surfaceHigh)
        .clipShape(.rect(cornerRadius: 14))
        .accessibilityLabel(model.settings.thumbnailAssetId == nil ? "サムネイルはまだありません" : "選んだサムネイル")
    }
}

/// 予約した配信の一覧（F-31）。始める・URL を送る・取り消す。
struct ReservationsScreen: View {
    @Environment(AppModel.self) private var model
    @State private var making = false
    @State private var cancelling: Broadcast?

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                if !model.account.upcoming.isEmpty { DevelopedWithYouTube() }
                ForEach(model.account.upcoming) { row($0) }
            }
            .padding(20)
        }
        .overlay {
            if model.account.upcoming.isEmpty {
                if model.account.loading { ProgressView() } else if model.account.problem != nil {
                    EmptyState(icon: "wifi.slash", title: "予約を読めませんでした")
                } else {
                    EmptyState(icon: "calendar", title: "予約はありません", note: "予約すると、始める前に視聴 URL を配れます。")
                }
            }
        }
        .safeAreaInset(edge: .bottom) { PrimaryButton(title: "予約を作る", icon: "calendar.badge.plus") { making = true }.padding(20) }
        .page("予約した配信")
        .task { model.refreshAccount() }
        .sheet(isPresented: $making) { ReservePanel { making = false } }
        .alert("予約を取り消しますか", isPresented: Binding(get: { cancelling != nil }, set: { if !$0 { cancelling = nil } }), presenting: cancelling) { broadcast in
            Button("取り消す", role: .destructive) { model.cancelReservation(broadcast) }
            Button("やめる", role: .cancel) {}
        } message: { Text("\(model.actingText(on: $0.title))。視聴 URL は使えなくなります。") }
    }

    private func row(_ broadcast: Broadcast) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(broadcast.title).font(.headline).lineLimit(2)
            Note(text: [broadcast.scheduledStartMs.map { dateTimeText(epochMs: $0) }, privacyText(broadcast.privacy)].compactMap(\.self).joined(separator: "・"))
            HStack(spacing: 8) {
                SecondaryButton(title: "始める", icon: "video.fill") {
                    model.home()
                    model.start(broadcast)
                }
                if let url = URL(string: broadcast.watchUrl) {
                    ShareLink(item: url) { SecondaryLabel(title: "URL を送る", icon: "square.and.arrow.up") }.buttonStyle(.plain)
                }
            }
            Button("予約を取り消す") { cancelling = broadcast }.foregroundStyle(Palette.danger).frame(minHeight: 44)
        }
        .card()
    }
}

private struct ReservePanel: View {
    let onClose: () -> Void

    @Environment(AppModel.self) private var model
    @State private var title = ""
    @State private var at = Date.now.addingTimeInterval(3_600)
    @State private var sending = false

    var body: some View {
        Panel(title: "予約を作る", onClose: onClose) {
            TextField("題", text: $title).field().onChange(of: title) {
                let kept = oneLine(title, maxTitle)
                if kept != title { title = kept }
            }
            DatePicker("始める日時", selection: $at, in: Date.now..., displayedComponents: [.date, .hourAndMinute])
                .environment(\.locale, Locale(identifier: "ja_JP"))
            Choice(options: Privacy.allCases, selected: model.settings.privacy, label: privacyText) { choice in model.change { $0.privacy = choice } }
            KidsChoice()
            SecondaryButton(title: "説明・サムネイルなど", icon: "slider.horizontal.3") {
                onClose()
                model.open(.setup)
            }
            ActingChannel()
            PrimaryButton(title: sending ? "予約しています" : "予約する") {
                sending = true
                Task {
                    let done = await model.reserve(title: title, at: at)
                    sending = false
                    if done { onClose() }
                }
            }
            .disabled(sending || title.allSatisfy(\.isWhitespace) || model.settings.madeForKids == nil || at <= .now)
            UploadNotice(button: "予約する")
        }
        .onAppear {
            title = model.settings.title
            // 次のちょうどの時刻から選び始める。
            at = Calendar.current.nextDate(after: .now, matching: DateComponents(minute: 0), matchingPolicy: .nextTime) ?? at
        }
    }
}
