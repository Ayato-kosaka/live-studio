import LiveApp
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// 取り込んだ素材の一覧（F-36）。
struct AssetsScreen: View {
    @Environment(AppModel.self) private var model
    @TextScale private var scale
    @State private var shelf: AssetKind?
    @State private var opened: Asset?
    @State private var adding = false

    var body: some View {
        // 動く画像は、画像と同じ棚に置く。
        let shelves = [AssetKind.image, .video, .audio].filter { shelf in model.assets.contains { $0.shelf == shelf } }
        let shown = model.assets.filter { asset in shelf.map { !shelves.contains($0) || asset.shelf == $0 } ?? true }
        Group {
            if model.assets.isEmpty {
                EmptyPage(heading: "写真も曲も、\nここから場面へ", text: "画像・動画・曲を取り込んで、どの場面でも使えます。", button: "素材を足す", onButton: { adding = true }) { ArtImage(.photo) }
                    .page("素材")
            } else {
                ScrollView {
                    VStack(spacing: 16) {
                        if shelves.count > 1 { Choice(options: [nil] + shelves, selected: .some(shelf), label: { $0?.label ?? "すべて" }) { shelf = $0 } }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 104 * min(max(scale, 1), 1.5)), spacing: 10, alignment: .top)], alignment: .leading, spacing: 16) {
                            ForEach(shown) { asset in
                                Button { opened = asset } label: { AssetTile(asset: asset, place: model.users(ofAsset: asset.id).first) }
                                    .buttonStyle(PressStyle())
                                    .accessibilityHint("くわしく見る")
                            }
                        }
                    }
                    .padding(Space.edge)
                }
                .scrollCue()
                .footer { PrimaryButton(title: "素材を足す", icon: .add) { adding = true } }
                .page("素材")
            }
        }
        .panel(isPresented: $adding, dim: true) {
            BottomPanel(title: "素材を足す", onClose: { adding = false }) { ImportButtons(kinds: AssetKind.allCases, onAdded: { _ in }, onDone: { adding = false }) }
        }
        .panel(item: $opened, dim: true) { asset in AssetDetail(asset: asset) { opened = nil } }
    }
}

/// 素材1つの、くわしいこと。
private struct AssetDetail: View {
    let asset: Asset
    let onClose: () -> Void

    @Environment(AppModel.self) private var model
    @State private var name = ""
    @State private var bytes: Int64 = 0
    @State private var deleting = false

    var body: some View {
        let users = model.users(ofAsset: asset.id)
        let kept = oneLine(name, 80).trimmingCharacters(in: .whitespaces)
        BottomPanel(title: asset.displayName, onClose: onClose) {
            AssetThumbnail(asset: asset, whole: true).frame(width: 180, height: 180)
            HStack(spacing: Space.button) {
                TextField("名前", text: $name, prompt: hint(asset.kind.label)).field()
                SecondaryButton(title: "名前を変える") {
                    model.renameAsset(asset.id, to: kept)
                    onClose()
                }
                .fixedSize()
                .disabled(kept.isEmpty || kept == asset.name)
            }
            Fact(icon: asset.kind.icon, title: asset.kind.label, note: sizeText(bytes: bytes))
            Fact(icon: .scene, title: users.isEmpty ? "使っていません" : "使っているところ", note: users.isEmpty ? nil : users.joined(separator: "・"))
            SecondaryButton(title: "この素材を消す", icon: .delete) { deleting = true }
        }
        .onAppear {
            name = asset.name
            bytes = model.services.assets.resolve(asset.id).map(Pictures.bytes) ?? 0
        }
        .confirm(
            "「\(asset.displayName)」を消しますか", isPresented: $deleting,
            note: users.isEmpty ? nil : "\(users.joined(separator: "・"))で使っています。そこからも消えます。", yes: "消す"
        ) {
            model.deleteAsset(asset.id)
            onClose()
        }
    }
}

extension Asset {
    var displayName: String { name.allSatisfy(\.isWhitespace) ? kind.label : name }

    /// 絞り込みの棚。
    fileprivate var shelf: AssetKind { kind == .animation ? .image : kind }
}

/// 取り込んだ素材から選ぶ・新しく取り込む。どこから選ぶときも、この1枚を使う。
struct AssetPicker: View {
    let kinds: [AssetKind]
    let onPick: (Asset) -> Void

    @Environment(AppModel.self) private var model
    @TextScale private var scale
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        BottomPanel(title: "素材", onClose: { dismiss() }) {
            ImportButtons(kinds: kinds, onAdded: pick)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: scale > 1.3 ? 2 : 3), spacing: 14) {
                ForEach(model.assets.filter { kinds.contains($0.kind) }) { asset in
                    Button { pick(asset) } label: { AssetTile(asset: asset) }.buttonStyle(PressStyle()).accessibilityHint("使う")
                }
            }
        }
    }

    private func pick(_ asset: Asset) {
        dismiss()
        onPick(asset)
    }
}

/// 素材1つ。`place` は、使っている場面の名前。
private struct AssetTile: View {
    let asset: Asset
    var place: String?

    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AssetThumbnail(asset: asset)
                .aspectRatio(1, contentMode: .fit)
                .overlay(alignment: .topLeading) {
                    if let place {
                        Text(place).textStyle(.small).lineLimit(1).foregroundStyle(Paint.ink).padding(.horizontal, 7).padding(.vertical, 2).background(Paint.yellow)
                            .accessibilityLabel("「\(place)」で使っています")
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if asset.kind == .animation { LineIcon(.film, size: 18).foregroundStyle(Paint.white).padding(5).background(Paint.slab) }
                }
            Text(asset.displayName).textStyle(.row).lineLimit(2).padding(.top, 6)
            Words("\(asset.kind.label) \(sizeText(bytes: model.services.assets.resolve(asset.id).map(Pictures.bytes) ?? 0))", .small).foregroundStyle(Paint.text2)
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

private struct AssetThumbnail: View {
    let asset: Asset
    /// 枠やシールは、端を切ると何の絵か分からない。1枚だけ見せるときは、切らずに出す。
    var whole = false

    var body: some View {
        switch asset.kind {
        case .image, .animation:
            Color.clear.overlay {
                if whole || Self.kept.contains(asset.name) { AssetImage(id: asset.id, pixels: 600).scaledToFit().padding(4) } else { AssetImage(id: asset.id, pixels: 400).scaledToFill() }
            }
            .background(Paint.sunk)
            .clipped()
            .accessibilityHidden(true)
        case .video, .audio:
            Paint.ink.overlay { LineIcon(asset.kind.icon, size: 44).foregroundStyle(asset.kind == .audio ? Paint.yellow : .white) }.accessibilityHidden(true)
        }
    }

    /// アプリに入っている枠とシール。
    private static let kept = Set(Art.allCases.filter { $0.rawValue.hasPrefix("frame_") || $0.rawValue.hasPrefix("sticker_") }.compactMap(\.label))
}

/// 端末から取り込む2つの入口。写真のアプリと、「ファイル」。
struct ImportButtons: View {
    let kinds: [AssetKind]
    /// 取り込めたものを1つずつ渡す。
    let onAdded: (Asset) -> Void
    /// 選んだ全部を取り込み終えた。
    var onDone: () -> Void = {}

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
                    SecondaryLabel(title: title, icon: .library)
                }
                .buttonStyle(PressStyle())
            }
            SecondaryButton(title: "ファイルから足す", icon: .library) { choosingFiles = true }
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
            onDone()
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
            let copy = LiveFiles.incoming(pathExtension: received.file.pathExtension)
            try FileManager.default.copyItem(at: received.file, to: copy)
            return ImportedMovie(file: copy)
        }
    }
}
