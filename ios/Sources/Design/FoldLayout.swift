import SwiftUI

// Раскладка вокруг сгиба iPhone Duo. Арифметика — в `Pane`, здесь только
// связь с SwiftUI.

private struct PaneKey: EnvironmentKey {
    static let defaultValue = Pane()
}

private struct CardInsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 16
}

private struct FoldKey: EnvironmentKey {
    static let defaultValue = Fold()
}

extension EnvironmentValues {
    var fold: Fold {
        get { self[FoldKey.self] }
        set { self[FoldKey.self] = newValue }
    }

    var pane: Pane {
        get { self[PaneKey.self] }
        set { self[PaneKey.self] = newValue }
    }

    /// Отступ карточек от края. Внутри колонки поля уже отступлены самой
    /// колонкой, и там он нулевой.
    var cardInset: CGFloat {
        get { self[CardInsetKey.self] }
        set { self[CardInsetKey.self] = newValue }
    }
}

/// Где проходит сгиб — в координатах окна.
///
/// Мерить его надо на КОРНЕ окна и ровно один раз. Вьюха, которую только что
/// создали (переключили вкладку), спрашивает систему раньше, чем та ей о сгибе
/// скажет, получает пустоту — и второго вопроса не будет, размер-то больше не
/// меняется. Так «История» делила экран пополам мимо сгиба.
struct Fold: Equatable {
    var x: CGFloat?
    var y: CGFloat?
}

extension GeometryProxy {
    /// Неактивный сгиб (телефон раскрыт плоско) берём тоже: стык колонок стоит
    /// на нём всегда, см. `Pane.columns`.
    var fold: Fold {
        var fold = Fold()
        if #available(iOS 27.1, *) {
            let origin = frame(in: .global).origin
            for region in reservedRegions(kind: .division, options: .includeInactive) {
                if region.frame.height >= region.frame.width {
                    fold.x = origin.x + region.frame.midX
                } else {
                    fold.y = origin.y + region.frame.midY
                }
            }
        }
        return fold
    }

    /// Окно целиком: эта вьюха и безопасная зона вокруг неё.
    func window(fold: Fold) -> WindowSpace {
        let safe = safeAreaInsets
        return WindowSpace(size: CGSize(width: size.width + safe.leading + safe.trailing,
                                        height: size.height + safe.top + safe.bottom),
                           top: safe.top, leading: safe.leading,
                           bottom: safe.bottom, trailing: safe.trailing,
                           foldX: fold.x, foldY: fold.y)
    }
}

extension View {
    /// Измерить место под этой вьюхой в окне.
    ///
    /// Сложенному экрану и обычному iPhone замер не нужен — его и не отдаём:
    /// крупный заголовок сжимается при прокрутке, высота менялась бы каждый
    /// кадр и перерисовывала весь экран впустую.
    func readsFrame(into measure: Binding<WindowSpace.Measure>, window: WindowSpace) -> some View {
        fillsPlace()
            .onGeometryChange(for: WindowSpace.Measure.self) { proxy in
                WindowSpace.Measure(frame: window.isUnfolded ? proxy.frame(in: .global) : .zero,
                                    window: window.size)
            } action: { new in
                // Замер, который ничего не меняет, не записываем: запись
                // перестраивает всё приложение. После раскрытия верный замер
                // приходит с опозданием — на первой же прокрутке, и она
                // начиналась с рывка в 0,13 с.
                //
                // На сложенном раскладке замер безразличен, но оставшийся от
                // раскрытого обнуляем: он снят на полпути складывания, и
                // следующее раскрытие началось бы с колонок мимо сгиба.
                let old = measure.wrappedValue
                let stale = !window.isUnfolded && old.frame != .zero
                if stale || window.pane(measured: new) != window.pane(measured: old) {
                    measure.wrappedValue = new
                }
            }
            // Клавиатура шторки отъедала низ и у экрана ПОД шторкой: высота
            // становилась меньше ширины, и повёрнутая раскладка перестраивалась
            // в книжную прямо на глазах.
            .ignoresSafeArea(.keyboard)
    }

    /// Шапка стоит на месте, пока список прокручивают.
    ///
    /// На экранах Duo система сама прячет её при прокрутке вниз и возвращает
    /// при прокрутке вверх. На раскрытом место вкладки при этом растёт и
    /// сжимается каждый кадр, а от него считаются колонки: каждый раз
    /// перестраивалось всё приложение, и прокрутка замирала на 0,15–0,2 с при
    /// смене направления (жалоба владельца 28.12.2026). Отсюда же и лишние 58
    /// пунктов в замере, с которыми верх «Настроек» уезжал под шапку.
    ///
    /// На сложенном место не меряется, но шапка нужна твёрдая и там: после
    /// прокрученной «Истории» её «+» застревал в шапке соседней вкладки, и в
    /// «Профиле» он стоял вместо «назад».
    ///
    /// Ставится на каждый экран стопки: у открытого внутри вкладки шапка своя.
    ///
    /// `cover` — вкладка на внешнем экране. Под шапкой, которая не прячется,
    /// система добавляет списку пустые 35 пунктов сверху, хотя заголовок там
    /// крупный и отступ уже есть; их убираем.
    @ViewBuilder
    func steadyBar(cover: Bool = false) -> some View {
        if #available(iOS 27.0, *) {
            toolbarMinimizationBehavior(.never, for: .navigationBar)
                .contentMargins(.top, cover ? 0 : nil, for: .scrollContent)
        } else {
            self
        }
    }

    /// Занять ровно отведённое место, каким бы высоким ни было содержимое.
    ///
    /// Один `maxHeight: .infinity` пропускает содержимое выше места: рамка
    /// вырастает вместе с ним. А раскладка берёт высоту из замера ЭТОЙ рамки —
    /// и круг замыкался: один замер на 58 пунктов больше места (снятый, пока
    /// шапка спрятана, см. `steadyBar`) делал колонки выше места, те
    /// растягивали рамку, рамка подтверждала замер. Лишнее расходилось поровну
    /// вверх и вниз, и верх «Настроек» навсегда уезжал под шапку (снимок
    /// владельца 28.12.2026). Нижняя граница 0 круг размыкает, а прижатое к
    /// верху содержимое под шапку не попадёт, даже если окажется выше места.
    func fillsPlace() -> some View {
        frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity,
              alignment: .top)
    }

    /// Список внутри колонки: карточки ровно по её ширине. Поля совсем в ноль
    /// убирать нельзя — система тогда считает список «от края до края» и
    /// теряет скругления, поэтому он чуть шире колонки, а поля это возвращают.
    func columnList() -> some View {
        contentMargins(.horizontal, 6, for: .scrollContent)
            .scrollContentBackground(.hidden)
            .padding(.horizontal, -6)
            .frame(maxHeight: .infinity)
    }

    /// Фон под двумя списками — тот же, что система кладёт под один. Свой фон
    /// каждый список спрятал (`columnList`), и в светлой теме белые карточки
    /// лежали бы на белом.
    func listBackdrop() -> some View {
        background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
    }
}

/// Экран, который сам меряет своё место и отдаёт раскладку: полноэкранный
/// поверх вкладок или открытый внутри вкладки.
///
/// У первого нет ни шапки, ни панели вкладок. А второй ЗАКРЫВАЕТ собой экран,
/// по которому меряется вкладка: закрытый система не пересчитывает, и после
/// складывания телефона профиль оставался двухколоночным на внешнем экране.
/// Сгиб у обоих тот же, с корня окна.
struct FoldScreen<Content: View>: View {
    @Environment(\.fold) private var fold
    @Environment(\.pane) private var outer
    @Environment(\.scenePhase) private var scenePhase
    @State private var keeper = WindowKeeper()
    @ViewBuilder let content: (Pane.Shape) -> Content

    var body: some View {
        // Место берётся прямо при раскладке, а не запоминается: запомненное
        // отстаёт от экрана (см. `WindowSpace`).
        let background = scenePhase == .background
        return GeometryReader { proxy in
            // Пока ширина та же, что у вкладки, верим замеру вкладки: свой во
            // время выезда скачет по высоте, и списки оставались прокрученными
            // под заголовок. Разошлись — телефон сложили или повернули, и свой
            // точнее.
            let window = keeper.settle(proxy.window(fold: fold), background: background)
            let own = window.pane(in: proxy.frame(in: .global))
            let pane = own.width == outer.width ? outer : own
            content(pane.shape)
                .fillsPlace()
                .environment(\.pane, pane)
        }
        .ignoresSafeArea(.keyboard)
    }
}

/// Две половины по сторонам сгиба: рядом или одна над другой.
struct FoldHalves<Leading: View, Trailing: View>: View {
    @Environment(\.pane) private var pane
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing

    var body: some View {
        if pane.shape == .wide {
            let split = pane.foldX.map { CGFloat($0) } ?? pane.width / 2
            HStack(spacing: Pane.gutter * 2) {
                leading.frame(width: max(0, split - Pane.gutter))
                trailing.frame(maxWidth: .infinity)
            }
        } else {
            VStack(spacing: Pane.gutter * 2) {
                leading.frame(height: max(0, pane.upperHeight - Pane.gutter / 2))
                trailing.frame(maxHeight: .infinity)
            }
        }
    }
}

/// Две колонки одинаковой высоты со стыком на сгибе.
struct FoldColumns<Leading: View, Trailing: View>: View {
    @Environment(\.pane) private var pane
    var spacing: CGFloat = 12
    /// Не ниже этого: на раскрытом экране колонки тянутся до низа, и карточка,
    /// умеющая растягиваться (график), забирает остаток.
    var minHeight: CGFloat = 0
    /// Во всю высоту места — для списков, которые прокручиваются сами.
    var fills = false
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing

    var body: some View {
        FoldColumnsLayout(pane: pane, minHeight: minHeight, fills: fills) {
            VStack(spacing: spacing) { leading }
            VStack(spacing: spacing) { trailing }
        }
        .environment(\.cardInset, 0)
    }
}

private struct FoldColumnsLayout: Layout {
    let pane: Pane
    let minHeight: CGFloat
    let fills: Bool

    private func widths() -> [CGFloat] {
        let c = pane.columns
        return [c.leading, c.trailing]
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        // Высота — сколько дают, а не сколько намерено: замер отстаёт от экрана.
        if fills {
            return CGSize(width: proposal.width ?? pane.width, height: proposal.height ?? pane.height)
        }
        let tallest = zip(subviews, widths())
            .map { $0.sizeThatFits(ProposedViewSize(width: $1, height: nil)).height }
            .max() ?? 0
        return CGSize(width: proposal.width ?? pane.width, height: max(minHeight, tallest))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize,
                       subviews: Subviews, cache: inout ()) {
        let w = widths()
        var x = bounds.minX + Pane.margin
        for (view, width) in zip(subviews, w) {
            view.place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading,
                       proposal: ProposedViewSize(width: width, height: bounds.height))
            x += width + Pane.gutter
        }
    }
}
