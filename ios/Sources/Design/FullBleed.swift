import SwiftUI

/// Содержимое на 100 % площади экрана — под строкой состояния, под углами, под
/// системной колонкой Duo. Куда при этом нельзя ставить текст и кнопки,
/// говорит `ScreenEdges`.
struct FullBleed<Content: View>: View {
    @ViewBuilder let content: (ScreenEdges) -> Content

    var body: some View {
        GeometryReader { outer in
            // Безопасная зона меряется СНАРУЖИ: внутри вьюхи, которая её
            // игнорирует, она уже нулевая.
            let safe = outer.safeAreaInsets
            GeometryReader { proxy in
                content(proxy.screenEdges(safe: safe))
                    .frame(width: proxy.size.width, height: proxy.size.height)
            }
            .ignoresSafeArea()
        }
    }
}

private extension GeometryProxy {
    /// Звать только у вьюхи во весь экран: радиусы система отдаёт за вычетом
    /// расстояния до угла.
    func screenEdges(safe: EdgeInsets) -> ScreenEdges {
        var e = ScreenEdges(size: size, safeTop: safe.top, safeBottom: safe.bottom,
                            safeSides: .init(leading: safe.leading, trailing: safe.trailing))
        // До iOS 27 радиус не узнать. 62 — самый большой у iPhone; у телефонов
        // с кнопкой «Домой» углы прямые, и безопасной зоны у них нет вовсе.
        let square = safe.top + safe.bottom + safe.leading + safe.trailing <= 0
        let r: CGFloat = square ? 0 : 62
        e.corners = .init(topLeading: r, topTrailing: r, bottomLeading: r, bottomTrailing: r)
        if #available(iOS 27.0, *), let c = concentricCornerRadii {
            e.corners = .init(topLeading: c.topLeading, topTrailing: c.topTrailing,
                              bottomLeading: c.bottomLeading, bottomTrailing: c.bottomTrailing)
        }
        if #available(iOS 27.1, *) {
            e.occlusions = reservedRegions(kind: .occlusion).map(\.frame)
        }
        return e
    }
}
