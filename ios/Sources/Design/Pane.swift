import Foundation

/// Место, которое экрану досталось на самом деле, и где в нём сгиб.
///
/// Раскладка выбирается ПО ЭТОМУ, а не по модели телефона: iPhone Duo меняет
/// экран на ходу (сложили — раскрыли — повернули), и любое «если это Duo»
/// врёт ровно в момент складывания. Обычный iPhone всегда узкий, и для него
/// всё остаётся как было.
///
/// Файл намеренно без SwiftUI — арифметику колонок гоняет
/// `scripts/chart-tests.sh`.
struct Pane: Equatable {
    enum Shape: Equatable {
        /// Телефон и внешний экран Duo: одна колонка.
        case narrow
        /// Раскрытый Duo книжкой: сгиб вертикальный, две колонки по его сторонам.
        case wide
        /// Раскрытый Duo, повёрнутый набок: сгиб горизонтальный, главное сверху.
        case tall
    }

    /// Полезный размер — уже без системных колонок и вырезов.
    var width: Double = 0
    var height: Double = 0
    /// Середина сгиба в координатах полезного места. `nil` — сгиба нет или он
    /// идёт в другую сторону.
    var foldX: Double?
    var foldY: Double?

    /// Уже этого две колонки не помещаются: карточки рассчитаны на 300 pt.
    static let twoColumnWidth: Double = 600
    static let minColumn: Double = 300
    /// Поля экрана и зазор между колонками.
    static let margin: Double = 16
    static let gutter: Double = 16
    /// Ниже этого главное над сгибом не ужимается — лучше пусть переедет его.
    static let minUpper: Double = 280

    var shape: Shape {
        guard width >= Self.twoColumnWidth else { return .narrow }
        return width > height ? .wide : .tall
    }

    /// Ширины колонок. Стык ставится НА СГИБ, даже когда телефон раскрыт
    /// плоско: иначе при каждом сгибании раскладка дёргалась бы на пару
    /// десятков пунктов. Сгиб слишком близко к краю — делим поровну.
    var columns: (leading: Double, trailing: Double) {
        let even = max(0, (width - 2 * Self.margin - Self.gutter) / 2)
        guard let foldX else { return (even, even) }
        let leading = foldX - Self.gutter / 2 - Self.margin
        let trailing = width - Self.margin - foldX - Self.gutter / 2
        guard leading >= Self.minColumn, trailing >= Self.minColumn else { return (even, even) }
        return (leading, trailing)
    }

    /// Сколько места сверху до сгиба — столько отдаётся главному в высокой
    /// раскладке. Без сгиба — половина.
    var upperHeight: Double {
        guard let foldY, foldY > height * 0.25, foldY < height * 0.75 else { return height / 2 }
        return foldY - Self.gutter / 2
    }
}

/// Окно приложения, каким система отдаёт его ПРЯМО СЕЙЧАС: размер, безопасная
/// зона и сгиб.
///
/// Раскладка раньше бралась из запомненного замера вкладки, а замер приходит
/// обратным вызовом, и вызов может потеряться. Уходя с экрана СЛОЖЕННОГО Duo,
/// приложение на миг получает размер раскрытого (система снимает картинку для
/// переключателя программ) и тут же возвращается обратно. Кадров в фоне нет,
/// второй замер того же «кадра» SwiftUI выбрасывает — и на внешнем экране
/// оставались две колонки, вторая за краем (снимок владельца 28.12.2026).
/// Поэтому главное — сложен телефон или раскрыт — решает само окно, а замер
/// вкладки только уточняет место внутри раскрытого.
struct WindowSpace: Equatable {
    /// Место вкладки и окно, в котором его мерили: замер из чужого окна —
    /// просроченный.
    struct Measure: Equatable {
        var frame = CGRect.zero
        var window = CGSize.zero
    }

    var size = CGSize.zero
    var top: CGFloat = 0
    var leading: CGFloat = 0
    var bottom: CGFloat = 0
    var trailing: CGFloat = 0
    /// Сгиб в координатах окна.
    var foldX: CGFloat?
    var foldY: CGFloat?

    /// Короткая сторона раскрытого Duo — 669, внешнего экрана — 466, самого
    /// большого iPhone — 440. Ширина для этого не годится: внешний экран на
    /// боку — 678, шире раскрытого стоймя.
    static let unfoldedSide: CGFloat = 500
    /// Низ мелкой шапки раскрытого экрана — пока вкладку ещё не измерили.
    /// Стоймя система уже включает её в безопасную зону, книжкой — нет.
    static let barBottom: CGFloat = 82
    /// Панель вкладок раскрытого экрана, повёрнутого набок: она внизу, и в
    /// безопасную зону окна не входит. Книжкой панель сбоку и уже учтена.
    static let tabBar: CGFloat = 49

    var isUnfolded: Bool { min(size.width, size.height) >= Self.unfoldedSide }

    /// Внешний экран Duo. Он приземистый — 678 на 466, стороны как 1,45 к 1, —
    /// а у обычных iPhone длинная сторона больше короткой хотя бы в 1,77 раза.
    var isCover: Bool {
        !isUnfolded && max(size.width, size.height) < 1.6 * min(size.width, size.height)
    }

    /// Место с известной рамкой в координатах окна.
    func pane(in frame: CGRect) -> Pane {
        guard isUnfolded else { return Pane() }
        var pane = Pane(width: frame.width, height: frame.height)
        if let x = foldX, x > frame.minX, x < frame.maxX { pane.foldX = x - frame.minX }
        if let y = foldY, y > frame.minY, y < frame.maxY { pane.foldY = y - frame.minY }
        return pane
    }

    /// Место вкладки. Замер просрочен или невозможен — считаем от безопасной
    /// зоны: на несколько пунктов грубее, зато про тот самый экран.
    func pane(measured m: Measure) -> Pane {
        let whole = CGRect(origin: .zero, size: size).insetBy(dx: -1, dy: -1)
        if m.window == size, m.frame.width >= Pane.twoColumnWidth, whole.contains(m.frame) {
            return pane(in: m.frame)
        }
        let y = max(top, Self.barBottom)
        let tabs = size.height > size.width ? Self.tabBar : 0
        return pane(in: CGRect(x: leading, y: y,
                               width: max(0, size.width - leading - trailing),
                               height: max(0, size.height - y - bottom - tabs)))
    }
}

/// Не даёт фоновой примерке раскрытого экрана перестроить сложенный.
///
/// Без этого уход из приложения и возврат пересобирали списки: прокрутка
/// терялась, а «Настройки» возвращались с уехавшим под край заголовком.
/// Обратное не держим: телефон, сложенный в фоне, сложен по-настоящему.
/// И сравниваем только с тем, что было на экране: раскрытому в фоне примеряют
/// сложенный, и запомни мы его — раскрытый остался бы в одну колонку.
///
/// Класс, а не значение в `@State`: пишется прямо во время раскладки, и
/// перерисовку это вызывать не должно.
final class WindowKeeper {
    private var seen: WindowSpace?

    func settle(_ now: WindowSpace, background: Bool) -> WindowSpace {
        guard background else {
            seen = now
            return now
        }
        if now.isUnfolded, let seen, !seen.isUnfolded { return seen }
        return now
    }
}
