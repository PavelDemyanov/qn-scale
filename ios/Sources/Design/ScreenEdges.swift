import CoreGraphics

/// Физический край экрана: скруглённые углы, вырез камеры, системные поля.
///
/// Во весь экран график занимает ВСЮ площадь стекла, а безопасная зона системы
/// для этого не годится: на раскрытом Duo она отдаёт колонку в 84 pt под значки
/// строки состояния, даже когда самой строки нет. Поэтому кривая идёт от края
/// до края, а строкам с текстом и кнопками поля считаются здесь — каждой свои,
/// по её расстоянию до угла.
///
/// Файл намеренно без SwiftUI — арифметику гоняет `scripts/chart-tests.sh`.
struct ScreenEdges: Equatable {
    /// Поля строки слева и справа.
    struct Sides: Equatable {
        var leading: CGFloat = 0
        var trailing: CGFloat = 0
    }

    /// Радиусы скругления. Все четыре порознь: у внешнего экрана Duo со стороны
    /// шарнира они 8 pt, с другой — 59.
    struct Corners: Equatable {
        var topLeading: CGFloat = 0
        var topTrailing: CGFloat = 0
        var bottomLeading: CGFloat = 0
        var bottomTrailing: CGFloat = 0
    }

    var size: CGSize = .zero
    var corners = Corners()
    /// Безопасная зона — запасной ответ для систем, которые о вырезах не
    /// рассказывают.
    var safeTop: CGFloat = 0
    var safeBottom: CGFloat = 0
    var safeSides = Sides()
    /// Вырезы, под которыми ничего не видно. `nil` — система старее iOS 27.1 и
    /// спросить её не о чем.
    var occlusions: [CGRect]?

    /// Зазор между содержимым и краем стекла.
    static let gap: CGFloat = 10
    /// Поле сверху и снизу. Прижать строку к самому краю нельзя: у угла в 55 pt
    /// пришлось бы отступать вбок на все 55.
    static let margin: CGFloat = 16

    /// Насколько отступить вбок строке, чей ближний край отстоит от верха или
    /// низа экрана на `d`, чтобы скругление её не срезало.
    ///
    /// Дуга берётся с ТЕМ ЖЕ центром, что у стекла, но на `gap` меньше: зазор
    /// выходит одинаковым вдоль всего угла.
    static func cornerInset(radius r: CGFloat, distance d: CGFloat) -> CGFloat {
        let up = r - d
        guard up > 0 else { return gap }
        let inner = r - gap
        guard inner > up else { return Swift.max(r, gap) }
        return Swift.max(gap, r - (inner * inner - up * up).squareRoot())
    }

    /// Поля строки, занимающей по высоте `y`.
    func row(_ y: ClosedRange<CGFloat>) -> Sides {
        let top = Swift.max(0, y.lowerBound), bottom = Swift.max(0, size.height - y.upperBound)
        // Задетая краешком строка не страдает, а место по другую сторону от
        // камеры потеряла бы целиком — до трети экрана.
        let cut = sides(blocking: y, share: 0.1)
        return Sides(
            leading: Swift.max(Self.cornerInset(radius: corners.topLeading, distance: top),
                               Self.cornerInset(radius: corners.bottomLeading, distance: bottom),
                               cut.leading),
            trailing: Swift.max(Self.cornerInset(radius: corners.topTrailing, distance: top),
                                Self.cornerInset(radius: corners.bottomTrailing, distance: bottom),
                                cut.trailing))
    }

    /// Поля полотна: кривая доходит до самого края стекла и отступает только от
    /// выреза, который закрыл бы её всерьёз, — как «остров» у телефона на боку.
    /// Вырез, задевший полотно краешком, ширины не отнимает.
    ///
    /// `labels` — ширина колонок с цифрами шкал. Вырез, целиком лежащий внутри
    /// полотна поверх такой колонки (камера раскрытого Duo во время звонка),
    /// закрыл бы цифру — от него отступаем, какой бы он ни был низкий.
    func canvas(_ y: ClosedRange<CGFloat>, labels: Sides = Sides()) -> Sides {
        var s = sides(blocking: y, share: 0.25)
        for r in occlusions ?? [] where r.minY >= y.lowerBound && r.maxY <= y.upperBound {
            switch side(of: r) {
            case .leading where r.minX < labels.leading: s.leading = Swift.max(s.leading, r.maxX)
            case .trailing where size.width - r.maxX < labels.trailing:
                s.trailing = Swift.max(s.trailing, size.width - r.minX)
            default: break
            }
        }
        return s
    }

    /// Поле сверху для строки шапки. Вырез по центру сбоку не обойти — строка
    /// опускается под него.
    var top: CGFloat {
        guard let occlusions else { return Swift.max(Self.margin, safeTop) }
        let centred = occlusions.filter { side(of: $0) == nil && $0.minY < size.height / 4 }
        return Swift.max(Self.margin, centred.map(\.maxY).max() ?? 0)
    }

    /// Поле снизу. Полоска «Домой» спрятана, но от касания возвращается, и
    /// кнопки не должны на ней лежать. Полной безопасной зоны ей не нужно:
    /// сама полоска кончается в 13 pt от края.
    var bottom: CGFloat { Swift.max(Self.margin, Swift.min(safeBottom, 24)) }

    private enum Side { case leading, trailing }

    /// С какой стороны экрана вырез. `nil` — посередине.
    private func side(of r: CGRect) -> Side? {
        if r.maxX < size.width / 3 { return .leading }
        if r.minX > size.width * 2 / 3 { return .trailing }
        return nil
    }

    /// Поля от вырезов, закрывающих больше `share` высоты полосы.
    private func sides(blocking y: ClosedRange<CGFloat>, share: CGFloat) -> Sides {
        guard let occlusions else { return safeSides }
        var s = Sides()
        for r in occlusions {
            let common = Swift.min(r.maxY, y.upperBound) - Swift.max(r.minY, y.lowerBound)
            guard common > 0, common > (y.upperBound - y.lowerBound) * share else { continue }
            switch side(of: r) {
            case .leading: s.leading = Swift.max(s.leading, r.maxX)
            case .trailing: s.trailing = Swift.max(s.trailing, size.width - r.minX)
            case nil: break
            }
        }
        return s
    }
}
