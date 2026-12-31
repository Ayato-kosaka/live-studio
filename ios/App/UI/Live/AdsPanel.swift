import LiveApp
import LiveCore
import LiveMediaCore
import LiveStream
import SwiftUI

/// YouTube Studio の、その配信の管理画面。このアプリでできない操作はここへ送る。
func studioURL(_ broadcastId: String) -> URL { URL(string: "https://studio.youtube.com/video/\(broadcastId)/livestreaming") ?? URL(string: "https://studio.youtube.com/")! }

/// 広告（F-32）。使えるチャンネルだけに出す。
struct AdsPanel: View {
    let onClose: () -> Void

    @Environment(AppModel.self) private var model
    /// 続けて押して、広告を重ねて入れないため。
    @State private var waiting = false

    var body: some View {
        BottomPanel(title: "広告", onClose: onClose) {
            if model.status.ads?.on == true { YellowHead(art: .horn, text: "流れているあいだ、その人には配信が見えません。話の切れ目に、どうぞ。") }
            ActingChannel(broadcastTitle: model.status.broadcast?.title).frame(maxWidth: .infinity, alignment: .leading)
            if let ads = model.status.ads, let broadcast = model.status.broadcast {
                if ads.on { controls(ads) } else {
                    Note(text: "この配信では広告を切ってあります。")
                    Link(destination: studioURL(broadcast.id)) { SecondaryLabel(title: "YouTube Studio で変える", icon: .openLink) }
                }
            }
        }
    }

    @ViewBuilder
    private func controls(_ ads: AdStatus) -> some View {
        PrimaryButton(title: waiting ? "広告を入れました" : "いま広告を入れる", icon: .horn) {
            waiting = true
            Task {
                guard await model.insertAd() else { return waiting = false }
                try? await Task.sleep(for: .seconds(120))
                waiting = false
            }
        }
        .disabled(waiting)
        Text("自動で入れる間隔").textStyle(.row).foregroundStyle(Paint.text2).frame(maxWidth: .infinity, alignment: .leading)
        FlowLayout {
            let choices = [AdSchedule.off] + adMinutes.map { .every(seconds: $0 * 60) }
            ForEach(choices, id: \.text) { schedule in
                ChoiceChip(title: schedule.text, selected: ads.schedule == schedule) { model.setAds(schedule) }
            }
            // Studio でほかの間隔や、おまかせを選んであるとき。
            if !choices.contains(ads.schedule) { ChoiceChip(title: ads.schedule.text, selected: true) {} }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
