import LiveApp
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// 取り込んだ素材の一覧（F-36）。
struct AssetsScreen: View {
    @Environment(AppModel.self) private var model
    @State private var deleting: Asset?
    @State private var naming: Asset?
    @State private var name = ""

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                ForEach(model.assets) { asset in
                    let users = model.users(ofAsset: asset.id)
                    HStack {
                        AssetRow(asset: asset, detail: users.isEmpty ? "使っていません" : "使用中: \(users.joined(separator: "・"))")
                        Menu {
                            Button("名前を変える", systemImage: "character.cursor.ibeam") {
                                name = asset.name
                                naming = asset
                            }
                            Button("消す", systemImage: "trash", role: .destructive) { deleting = asset }
                        } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(.rect) }
                            .foregroundStyle(Palette.text)
                            .accessibilityLabel("\(asset.displayName)の操作")
                    }
                }
            }
            .padding(20)
        }
        .overlay {
            if model.assets.isEmpty { EmptyState(icon: "photo.on.rectangle", title: "素材はまだありません", note: "画像・動画・曲を取り込んで、どの場面でも使えます。") }
        }
        .safeAreaInset(edge: .bottom) { ImportButtons(kinds: AssetKind.allCases) { _ in }.padding(20).background(Palette.background) }
        .page("素材")
        .alert("名前を変える", isPresented: isPresented($naming), presenting: naming) { asset in
            TextField("名前", text: $name)
            Button("決める") { model.renameAsset(asset.id, to: oneLine(name, 80)) }.disabled(name.allSatisfy(\.isWhitespace))
            Button("やめる", role: .cancel) {}
        }
        .alert("「\(deleting?.displayName ?? "")」を消しますか", isPresented: isPresented($deleting), presenting: deleting) { asset in
            Button("消す", role: .destructive) { model.deleteAsset(asset.id) }
            Button("やめる", role: .cancel) {}
        } message: { asset in
            let users = model.users(ofAsset: asset.id)
            if !users.isEmpty { Text("\(users.joined(separator: "・"))で使っています。そこからも消えます。") }
        }
    }
}

extension Asset {
    var displayName: String { name.allSatisfy(\.isWhitespace) ? kind.label : name }
}

/// 取り込んだ素材から選ぶ・新しく取り込む。どこから選ぶときも、この1枚を使う。
struct AssetPicker: View {
    let kinds: [AssetKind]
    let onPick: (Asset) -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Panel(title: "素材", onClose: { dismiss() }) {
            ImportButtons(kinds: kinds, onAdded: pick)
            ForEach(model.assets.filter { kinds.contains($0.kind) }) { asset in
                Button { pick(asset) } label: { AssetRow(asset: asset).contentShape(.rect) }.buttonStyle(.plain)
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func pick(_ asset: Asset) {
        dismiss()
        onPick(asset)
    }
}

struct AssetRow: View {
    let asset: Asset
    var detail: String?

    var body: some View {
        HStack(spacing: 14) {
            Group {
                switch asset.kind {
                case .image, .animation: AssetImage(id: asset.id, pixels: 200).scaledToFill()
                case .video, .audio: Image(systemName: asset.kind.symbol).foregroundStyle(Palette.textMuted)
                }
            }
            .frame(width: 56, height: 56)
            .background(Palette.surfaceHigh)
            .clipShape(.rect(cornerRadius: 10))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(asset.displayName).lineLimit(1)
                Text(asset.kind.label).font(.subheadline).foregroundStyle(Palette.textMuted)
                if let detail { Text(detail).font(.subheadline).foregroundStyle(Palette.textMuted).lineLimit(2) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 64)
    }
}

/// 端末から取り込む2つの入口。写真のアプリと、「ファイル」。
struct ImportButtons: View {
    let kinds: [AssetKind]
    /// 取り込めたものを1つずつ渡す。
    let onAdded: (Asset) -> Void

    @Environment(AppModel.self) private var model
    @State private var photos: [PhotosPickerItem] = []
    @State private var choosingFiles = false
    @State private var importing = false

    var body: some View {
        HStack(spacing: 10) {
            if let filter {
                // 絵札の中身は、画面のスレッドの外で作られうる。値を先に読んでおく。
                let title = importing ? "取り込んでいます" : "写真から足す"
                PhotosPicker(selection: $photos, maxSelectionCount: 20, matching: filter) {
                    SecondaryLabel(title: title, icon: "photo.badge.plus")
                }
                .buttonStyle(.plain)
            }
            SecondaryButton(title: "ファイルから足す", icon: "folder") { choosingFiles = true }
        }
        .disabled(importing)
        .onChange(of: photos) {
            guard !photos.isEmpty else { return }
            let picked = photos
            photos = []
            run { for item in picked { await add(photo: item) } }
        }
        .fileImporter(isPresented: $choosingFiles, allowedContentTypes: types, allowsMultipleSelection: true) { result in
            guard case .success(let files) = result else { return }
            run { for file in files { await add(file: file) } }
        }
    }

    private func run(_ work: @escaping @MainActor () async -> Void) {
        importing = true
        Task {
            await work()
            importing = false
        }
    }

    private var filter: PHPickerFilter? {
        let filters = [kinds.contains(.image) || kinds.contains(.animation) ? PHPickerFilter.images : nil, kinds.contains(.video) ? .videos : nil]
            .compactMap(\.self)
        return filters.isEmpty ? nil : .any(of: filters)
    }

    private var types: [UTType] {
        var types: [UTType] = []
        if kinds.contains(.image) || kinds.contains(.animation) { types.append(.image) }
        if kinds.contains(.video) { types.append(.movie) }
        if kinds.contains(.audio) { types.append(.audio) }
        return types
    }

    private func add(photo: PhotosPickerItem) async {
        if photo.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
            guard let movie = try? await photo.loadTransferable(type: ImportedMovie.self) else { return model.say("この動画は使えません") }
            defer { try? FileManager.default.removeItem(at: movie.file) }
            await keep(model.addAsset(file: movie.file, name: "動画", kind: .video))
        } else {
            guard let data = try? await photo.loadTransferable(type: Data.self) else { return model.say("この画像は使えません") }
            await add(image: data, name: "画像")
        }
    }

    private func add(file: URL) async {
        // 「ファイル」から選んだものは、読むあいだだけ許しをもらう。
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        let name = file.deletingPathExtension().lastPathComponent
        let type = UTType(filenameExtension: file.pathExtension) ?? .data
        if type.conforms(to: .image) {
            guard let data = await Pictures.read(file) else { return model.say("この画像は使えません") }
            await add(image: data, name: name)
        } else {
            await keep(model.addAsset(file: file, name: name, kind: type.conforms(to: .audio) ? .audio : .video))
        }
    }

    private func add(image: Data, name: String) async {
        guard let picture = await Pictures.importable(image, maxSide: AssetLibrary.maxImageSide) else { return model.say("この画像は使えません") }
        await keep(model.addAsset(data: picture.data, name: name, kind: picture.isAnimated ? .animation : .image, fileExtension: picture.fileExtension))
    }

    private func keep(_ asset: Asset?) { if let asset { onAdded(asset) } }
}

/// 写真のアプリから受け取る動画。大きいので、メモリーに載せずにファイルのまま受ける。
private struct ImportedMovie: Transferable {
    let file: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            // 受け取ったファイルは、この関数を抜けると消える。
            let copy = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(received.file.pathExtension)
            try FileManager.default.copyItem(at: received.file, to: copy)
            return ImportedMovie(file: copy)
        }
    }
}
