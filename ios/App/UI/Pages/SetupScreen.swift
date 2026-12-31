import LiveApp
import LiveCore
import PhotosUI
import SwiftUI

/// 説明・カテゴリ・サムネイル・遅延（F-31）。変えたものは、次の配信にも使う。
struct SetupScreen: View {
    @Environment(AppModel.self) private var model
    @State private var description = ""
    @State private var photo: PhotosPickerItem?

    private var hasThumbnail: Bool { model.settings.thumbnailAssetId != nil }

    var body: some View {
        let setup = model.settings.setup
        ScrollPage(title: "配信の設定") {
            WatchPage(description: description)
            HStack(spacing: Space.button) {
                PhotosPicker(selection: $photo, matching: .images) {
                    SecondaryLabel(title: hasThumbnail ? "サムネイルを替える" : "サムネイルを選ぶ", icon: .image)
                }
                .buttonStyle(PressStyle())
                if hasThumbnail { SecondaryButton(title: "外す", icon: .delete) { Task { await model.setThumbnail(jpeg: nil) } }.fixedSize(horizontal: true, vertical: false) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Space.edge)
            .padding(.top, 14)
            PageSection("説明")
            VStack(alignment: .trailing, spacing: 4) {
                TextField("説明", text: $description, prompt: hint("どこを歩くか、いつごろ何をするか"), axis: .vertical)
                    .lineLimit(4...10)
                    .field()
                    .onAppear { description = setup.description }
                    .onChange(of: description) {
                        let kept = LiveApp.clipped(description, to: BroadcastSetup.maxDescription)
                        if kept != description { description = kept }
                        if description != model.settings.setup.description { model.changeSetup(description: description) }
                    }
                Words("\(countText(Int64(description.utf16.count))) / \(countText(Int64(BroadcastSetup.maxDescription)))字", .small).foregroundStyle(Paint.text2)
            }
            .padding(.horizontal, Space.edge)
            .padding(.vertical, 12)
            PageSection("カテゴリ")
            categories(setup).padding(.horizontal, Space.edge).padding(.vertical, 14)
            PageSection("視聴者に届くまでの遅れ")
            Choice(options: Latency.allCases, selected: setup.latency, label: latencyText) { model.changeSetup(latency: $0) }
                .padding(.horizontal, Space.edge)
                .padding(.top, 14)
            PageNote(latencyNote(setup.latency))
            SwitchRow(title: "見る人が巻き戻せる", isOn: setup.dvr) { model.changeSetup(dvr: $0) }.padding(.top, 8)
            PageNote("変えるまで、次の配信にも使います。")
        }
        .footer { PrimaryButton(title: "これで決める") { model.back() } }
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
    }

    @ViewBuilder
    private func categories(_ setup: BroadcastSetup) -> some View {
        if model.categories.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Note(text: setup.categoryId == nil ? "カテゴリを読めませんでした。" : "いまのカテゴリは、選んであります。")
                SecondaryButton(title: "読み直す") { Task { await model.loadCategories() } }
            }
        } else {
            FlowLayout {
                ChoiceChip(title: "決めない", selected: setup.categoryId == nil) { model.changeSetup(categoryId: .some(nil)) }
                ForEach(model.categories) { category in
                    ChoiceChip(title: category.title, selected: setup.categoryId == category.id) { model.changeSetup(categoryId: .some(category.id)) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// 視聴者のページでの見え方。題・説明・サムネイルが、どこに出る物かを先に見せる。
private struct WatchPage: View {
    let description: String

    @Environment(AppModel.self) private var model
    @TextScale private var scale

    var body: some View {
        let card = scale > 1.4 ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
        let title = model.settings.title
        HeadPlace {
            Text("視聴者のページには、こう出ます").textStyle(.label)
            card {
                thumbnail.frame(maxWidth: scale > 1.4 ? .infinity : 132)
                VStack(alignment: .leading, spacing: 3) {
                    Words(title.isEmpty ? "題はまだありません" : title, .row).lineLimit(2)
                    Text(description.isEmpty ? "説明はまだありません" : description).textStyle(.small).lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(10)
            .background(Paint.white)
            .padding(.top, 4)
            .accessibilityElement(children: .combine)
        } picture: { _ in EmptyView() }
    }

    private var thumbnail: some View {
        Paint.ink
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                if let id = model.settings.thumbnailAssetId {
                    AssetImage(id: id, pixels: 640).scaledToFill().accessibilityLabel("選んだサムネイル")
                } else {
                    LineIcon(.image, size: 28, label: "サムネイルはまだありません").foregroundStyle(Paint.white)
                }
            }
            .clipped()
    }
}
