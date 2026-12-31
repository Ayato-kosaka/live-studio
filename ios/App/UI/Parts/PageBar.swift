import SwiftUI
import UIKit

/// 映像の無い画面の、上の帯。戻る動き（左の端から引く・長く押して戻り先を選ぶ）は OS のものを使い、色・字・印だけを合わせる。
@MainActor
enum PageBar {
    static func dress() {
        let look = UINavigationBarAppearance()
        look.configureWithOpaqueBackground()
        look.backgroundColor = both(\.panel)
        look.shadowColor = both(\.groove)
        look.titleTextAttributes = [.foregroundColor: both(\.text), .font: font(.heading)]
        let words: [NSAttributedString.Key: Any] = [.foregroundColor: both(\.text), .font: font(.row)]
        look.buttonAppearance.normal.titleTextAttributes = words
        look.backButtonAppearance.normal.titleTextAttributes = words
        let back = ImageRenderer(content: LineIcon(.back).foregroundStyle(Color.black))
        back.scale = 3
        if let image = back.uiImage?.withRenderingMode(.alwaysTemplate) { look.setBackIndicatorImage(image, transitionMaskImage: image) }
        let bar = UINavigationBar.appearance()
        bar.standardAppearance = look
        bar.scrollEdgeAppearance = look
        bar.compactAppearance = look
    }

    /// 帯の高さは変わらないので、字も大きくしない。
    private static func font(_ kind: TextKind) -> UIFont {
        UIFont(name: kind.spec.font, size: min(kind.spec.size, 18)) ?? .systemFont(ofSize: kind.spec.size, weight: .bold)
    }

    private static func both(_ color: KeyPath<SurfaceColors, Color>) -> UIColor {
        let (day, night) = (UIColor(SurfaceColors.day[keyPath: color]), UIColor(SurfaceColors.night[keyPath: color]))
        return UIColor { $0.userInterfaceStyle == .dark ? night : day }
    }
}
