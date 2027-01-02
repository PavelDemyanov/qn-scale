import Foundation

// Проверки ядра графика: окно, щётка, ось времени, шкала. Всё это чистая
// арифметика без SwiftUI и SwiftData, поэтому собирается и гоняется за секунду
// (см. scripts/chart-tests.sh). Каждая проверка сторожит инвариант, который
// уже ломался: смотрите комментарии в самих файлах.

var failures = 0
var checks = 0

func check(_ ok: Bool, _ what: String, _ detail: @autoclosure () -> String = "") {
    checks += 1
    if !ok {
        failures += 1
        let d = detail()
        print("❌ \(what)\(d.isEmpty ? "" : " — \(d)")")
    }
}

func near(_ a: Double, _ b: Double, _ eps: Double = 1e-6) -> Bool { abs(a - b) <= eps }

// MARK: Пол окна

let day: TimeInterval = 86_400
let hour: TimeInterval = 3600

do {
    // История ровно 100 суток, ячейка — час.
    let start = Date(timeIntervalSinceReferenceDate: 0)
    let t = WeightTimeline(start: start, dataEnd: start.addingTimeInterval(100 * day), forecast: false)
    let floor = ChartWindow.minSpan(cells: t.cells)
    let w = ChartWindow(w0: 0.5, w1: 0.5, cells: t.cells)   // схлопнутое окно
    check(near(w.span, floor, 1e-9), "схлопнутое окно расширяется до пола")
    let hours = w.span * Double(t.cells - 1)
    check(near(hours, Double(ChartWindow.minCells), 1e-6),
          "пол окна равен minCells часов", "получилось \(hours)")

    // Пол в ЯЧЕЙКАХ, а не в долях: на вдвое длинной истории тот же пол в часах.
    let t2 = WeightTimeline(start: start, dataEnd: start.addingTimeInterval(200 * day), forecast: false)
    let w2 = ChartWindow(w0: 0.5, w1: 0.5, cells: t2.cells)
    let hours2 = w2.span * Double(t2.cells - 1)
    check(near(hours2, Double(ChartWindow.minCells), 1e-6),
          "пол окна не зависит от длины истории", "получилось \(hours2)")

    // Перевёрнутые края чинятся молча, а не роняют.
    let flipped = ChartWindow(w0: 0.8, w1: 0.2, cells: t.cells)
    check(flipped.w0 < flipped.w1, "перевёрнутые края меняются местами")
    let nan = ChartWindow(w0: .nan, w1: .infinity, cells: t.cells)
    check(nan.w0.isFinite && nan.w1.isFinite, "нечисло не проходит в окно")
    check(ChartWindow.minSpan(cells: 1) == 1, "сетки нет — окно только целиком")
}

// MARK: Щипок и протяжка

do {
    let cells = 2401                                   // 100 суток по часу
    let w = ChartWindow(w0: 0.4, w1: 0.6, cells: cells)

    // Якорь: глобальная доля точки под пальцами остаётся на месте.
    for anchor in [0.0, 0.25, 0.5, 0.75, 1.0] {
        let z = w.zoomed(by: 2, around: anchor, cells: cells)
        let before = w.w0 + anchor * w.span
        let after = z.w0 + anchor * z.span
        check(near(before, after, 1e-9), "щипок держит якорь \(anchor)",
              "было \(before), стало \(after)")
    }

    // У края домена окно ЕДЕТ, а не теряет ширину.
    let atEdge = ChartWindow(w0: 0.0, w1: 0.2, cells: cells)
    let zoomedOut = atEdge.zoomed(by: 0.5, around: 0, cells: cells)
    check(near(zoomedOut.span, 0.4, 1e-9), "у края окно расширяется внутрь домена",
          "ширина \(zoomedOut.span)")
    let panned = atEdge.panned(byWindowFraction: -5, cells: cells)
    check(near(panned.span, atEdge.span, 1e-9), "протяжка за край не теряет ширину")
    check(panned.w0 == 0, "протяжка за левый край упирается в ноль")
    let pannedRight = ChartWindow(w0: 0.8, w1: 1, cells: cells)
        .panned(byWindowFraction: 5, cells: cells)
    check(near(pannedRight.span, 0.2, 1e-9) && pannedRight.w1 == 1,
          "протяжка за правый край не теряет ширину")

    // Вырожденный масштаб ничего не двигает.
    check(w.zoomed(by: 0, around: 0.5, cells: cells) == w, "нулевой масштаб не двигает окно")
    check(w.zoomed(by: .nan, around: 0.5, cells: cells) == w, "нечисловой масштаб не двигает окно")
    check(w.panned(byWindowFraction: .nan, cells: cells) == w, "нечисловой сдвиг не двигает окно")

    // Щипок сильнее пола не ужимает.
    let tiny = w.zoomed(by: 10_000, around: 0.5, cells: cells)
    check(tiny.span >= ChartWindow.minSpan(cells: cells) - 1e-12, "щипок не пробивает пол окна")
}

// MARK: Щётка

do {
    let cells = 8761                                   // год по часу
    // Окно «неделя» на годовой истории — это около 2 % полосы.
    let w = ChartWindow(w0: 0.97, w1: 0.99, cells: cells)

    for width in [342.0, 502.0] {
        let l = BrushLayout(window: w, width: width)
        check(l.hi - l.lo >= BrushLayout.minThumb - 1e-9,
              "бегунок не уже пола при ширине \(width)", "\(l.hi - l.lo)")
        check(l.widened, "раздутый бегунок помечен как врущий")

        // Обе ручки и середина достижимы.
        check(l.hit(l.lo) == .left, "левая ручка ловится (\(width))")
        check(l.hit(l.hi) == .right, "правая ручка ловится (\(width))")
        check(l.hasPan, "у бегунка есть середина (\(width))")
        check(l.hit((l.lo + l.hi) / 2) == .pan, "середина тащит окно (\(width))")

        // Зоны смыкаются ровно на краях капсул, дыр нет.
        check(l.hit(l.lo + BrushLayout.inwardGrab - 0.5) == .left,
              "зона левой ручки кончается на краю капсулы (\(width))")
        check(l.hit(l.lo + BrushLayout.inwardGrab + 0.5) == .pan,
              "сразу за капсулой начинается середина (\(width))")
        check(l.hit(l.lo - BrushLayout.grab / 2 + 0.5) == .left,
              "наружу зона ручки шириной в половину цели (\(width))")
        check(l.hit(l.lo - BrushLayout.grab / 2 - 1) == nil,
              "дальше зоны — промах, то есть перенос окна (\(width))")

        // Цель пальца — величина ФИЗИЧЕСКАЯ: одинакова в пунктах на любой полосе.
        let target = (l.lo + BrushLayout.inwardGrab) - (l.lo - BrushLayout.grab / 2)
        check(near(target, BrushLayout.grab / 2 + BrushLayout.inwardGrab, 1e-9),
              "цель ручки одинакова в пунктах (\(width))", "\(target)")
    }

    // Вся ВИДИМАЯ капсула хватается, даже когда бегунок прижат к краю полосы.
    // Прежде зажим капсулы жил в рисовании, и внутренняя половина ручки была
    // мёртвой: на окне «Всё» ручка нарисована в [0…14], а ловилась до 7.
    for window in [ChartWindow.full,
                   ChartWindow(w0: 0, w1: 0.02, cells: cells),
                   ChartWindow(w0: 0.98, w1: 1, cells: cells)] {
        let l = BrushLayout(window: window, width: 342)
        let half = BrushLayout.handle / 2
        for dx in stride(from: -half + 0.5, through: half - 0.5, by: 1) {
            check(l.hit(l.capLo + dx) == .left,
                  "вся левая капсула ловится (окно \(window.w0)…\(window.w1), смещение \(dx))")
            check(l.hit(l.capHi + dx) == .right,
                  "вся правая капсула ловится (окно \(window.w0)…\(window.w1), смещение \(dx))")
        }
        // Капсула целиком внутри полосы — за краем рисовать нечего.
        check(l.capLo >= half - 1e-9 && l.capHi <= 342 - half + 1e-9,
              "капсулы не выезжают за полосу")
        // Середина, если она есть, по-прежнему тащит окно.
        if l.hasPan {
            check(l.hit((l.capLo + l.capHi) / 2) == .pan, "середина между капсулами тащит окно")
        }
    }

    // Нулевая и нечисловая ширина не роняют арифметику.
    let zero = BrushLayout(window: w, width: 0)
    check(zero.width >= 1, "нулевая ширина полосы чинится")
    let nanW = BrushLayout(window: w, width: .nan)
    check(nanW.width >= 1, "нечисловая ширина полосы чинится")

    // Захват помнит смещение: край едет за пальцем без прыжка.
    let width = 342.0
    let l = BrushLayout(window: w, width: width)
    let grabX = (l.lo - 10) / width                    // палец в 10 pt снаружи от ручки
    let begun = ChartWindow.begin(at: grabX, in: w, cells: cells, width: width)
    if case .left(let offset) = begun.grab {
        check(near(offset, grabX - w.w0, 1e-12), "захват левого края помнит смещение")
        let moved = w.dragging(begun.grab, to: grabX - 0.1, cells: cells)
        check(near(moved.w0, w.w0 - 0.1, 1e-9), "край едет ровно за пальцем",
              "\(moved.w0) против \(w.w0 - 0.1)")
        check(near(moved.w1, w.w1, 1e-12), "неподвижный край не шевелится")
    } else {
        check(false, "захват за 10 pt снаружи — это левая ручка", "\(begun.grab)")
    }

    // Тап МИМО бегунка переносит окно центром под палец.
    let far = ChartWindow.begin(at: 0.2, in: w, cells: cells, width: width)
    check(near((far.window.w0 + far.window.w1) / 2, 0.2, 1e-9),
          "тап мимо бегунка переносит окно под палец")
    check(near(far.window.span, w.span, 1e-9), "перенос не меняет ширину окна")
    if case .pan = far.grab {} else { check(false, "после переноса палец держит середину") }

    // Пол ширины при перетаскивании края: движется ТОЛЬКО схваченный край.
    let floor = ChartWindow.minSpan(cells: cells)
    let squeezed = w.dragging(.left(offset: 0), to: w.w1 + 0.5, cells: cells)
    check(near(squeezed.w1, w.w1, 1e-9), "правый край не уезжает от левого")
    check(squeezed.span >= floor - 1e-12, "ширина не проваливается ниже пола")
}

// MARK: Пресеты — круг «пресет → окно → пресет»

do {
    let start = Date(timeIntervalSinceReferenceDate: 0)
    let histories: [(String, Double, Bool)] = [
        ("3 дня", 3, true), ("ровно 7 дней", 7, true), ("ровно 30 дней", 30, true),
        ("90 дней", 90, true), ("год", 365, true), ("год без прогноза", 365, false),
        ("сутки", 1, true),
    ]
    for (name, days, forecast) in histories {
        let t = WeightTimeline(start: start, dataEnd: start.addingTimeInterval(days * day),
                               forecast: forecast)
        // Показываются только пресеты, которые на этой истории означают разное.
        check(t.availablePeriods.contains(.all), "«Всё» есть всегда («\(name)»)")
        for p in t.availablePeriods {
            let w = t.window(for: p)
            check(t.period(of: w) == p, "круг пресета \(p.title) замкнут на истории «\(name)»",
                  "вернулось \(String(describing: t.period(of: w)))")
        }
        for p in WeightPeriod.allCases where !t.availablePeriods.contains(p) {
            check((p.days ?? 0) >= days - 0.5,
                  "спрятан только пресет длиннее истории («\(name)»: \(p.title))")
        }
        // Своё окно (щипок) НЕ должно совпасть ни с одним пресетом. На совсем
        // короткой истории увеличивать нечего — любое окно там равно полному,
        // и «Всё» подсвечено правильно.
        if ChartWindow.minSpan(cells: t.cells) < 1 {
            let odd = ChartWindow(w0: 0.13, w1: 0.61, cells: t.cells)
            if t.period(of: odd) != nil {
                check(false, "произвольное окно не подсвечивает сегмент на истории «\(name)»")
            }
        }
        // Пресет всегда прижат к правому краю ДАННЫХ.
        let w30 = t.window(for: .d30)
        let right = t.date(at: w30.w1)
        check(right >= t.dataEnd.addingTimeInterval(-hour) && right <= t.end.addingTimeInterval(hour),
              "пресет прижат к правому краю данных («\(name)»)")
    }

    // Хвост прогноза — свойство данных: не больше 14 суток и не больше 30 % истории.
    check(near(WeightTimeline.tailDays(historyDays: 10), 3), "хвост — 30 % короткой истории")
    check(near(WeightTimeline.tailDays(historyDays: 1000), 14), "хвост упирается в 14 суток")
    check(near(WeightTimeline.tailDays(historyDays: 0), 0), "у пустой истории хвоста нет")

    // Ось времени: доля и дата обратимы.
    let t = WeightTimeline(start: start, dataEnd: start.addingTimeInterval(100 * day))
    for f in [0.0, 0.3, 0.77, 1.0] {
        check(near(t.fraction(of: t.date(at: f)), f, 1e-9), "доля ↔ дата обратимы (\(f))")
    }
}

// MARK: Шкала весов

do {
    let n = WeightAxis.nice(lo: 80.685, hi: 83.565)
    check(n.step == 1, "шаг шкалы круглый", "\(n.step)")
    check(n.lo <= 80.685 && n.hi >= 83.565, "шкала накрывает данные")
    check(near(n.lo.truncatingRemainder(dividingBy: n.step), 0, 1e-9), "низ шкалы кратен шагу")
    let ticks = WeightAxis.ticks(lo: n.lo, hi: n.hi, step: n.step)
    check(ticks.count >= 2 && ticks.count <= 5, "засечек не больше пяти", "\(ticks.count)")
    // Шкала не растягивает кадр вдвое ради круглого шага: размах 16,8 кг
    // (данные 81…90,6 плюс цель 77,5) обязан лечь в 75…95, а не в 70…100.
    let wide = WeightAxis.nice(lo: 75.66, hi: 92.49)
    check(wide.step == 5, "выбран самый тесный круглый шаг", "\(wide.step)")
    check(wide.lo == 75 && wide.hi == 95, "шкала не раздувается",
          "\(wide.lo)…\(wide.hi)")
    check(WeightAxis.ticks(lo: wide.lo, hi: wide.hi, step: wide.step).count == 5,
          "на широком размахе пять засечек")
    // Вырожденный вход не вешает stride.
    check(WeightAxis.ticks(lo: 5, hi: 5, step: 0).count == 1, "нулевой шаг не роняет засечки")
    check(WeightAxis.ticks(lo: 0, hi: 1e9, step: 0.2).count == 1, "абсурдный размах не плодит засечки")
    // Плоская история: размах меньше пола 0,6 всё равно даёт рабочую шкалу.
    let flat = WeightAxis.nice(lo: 81.0, hi: 81.0)
    check(flat.hi > flat.lo, "плоская история не схлопывает шкалу")
}

// MARK: Шкала второго ряда

do {
    // Сетку рисует ВЕС, значит у жира должно быть ровно столько же засечек:
    // иначе оранжевые подписи висят между серыми линиями и читаются как брак.
    let w = WeightAxis.nice(lo: 79.4, hi: 83.1)
    let want = WeightAxis.ticks(lo: w.lo, hi: w.hi, step: w.step).count
    let f = WeightAxis.aligned(lo: 24.2, hi: 28.7, ticks: want)
    let got = WeightAxis.ticks(lo: f.lo, hi: f.hi, step: f.step)
    check(got.count == want, "у жира столько же засечек, сколько у веса",
          "\(got.count) против \(want)")
    check(f.lo <= 24.2 && f.hi >= 28.7, "шкала жира накрывает данные",
          "\(f.lo)…\(f.hi)")
    check(near(f.lo.truncatingRemainder(dividingBy: f.step), 0, 1e-9),
          "низ шкалы жира кратен шагу")

    // Дотягивать приходится и снизу, и сверху: проверяем на нескольких
    // размахах, что число засечек совпадает ВСЕГДА, а не случайно.
    for (lo, hi) in [(10.0, 11.0), (18.5, 33.2), (25.0, 25.0), (0.4, 0.9)] {
        for want in 2...5 {
            let a = WeightAxis.aligned(lo: lo, hi: hi, ticks: want)
            let n = WeightAxis.ticks(lo: a.lo, hi: a.hi, step: a.step).count
            check(n == want, "совмещение держится на размахе \(lo)…\(hi) при \(want) засечках",
                  "получилось \(n)")
            check(a.lo <= lo && a.hi >= hi, "совмещённая шкала накрывает данные \(lo)…\(hi)",
                  "\(a.lo)…\(a.hi)")
        }
    }

    // Вырожденная просьба не роняет и не зацикливает.
    let one = WeightAxis.aligned(lo: 20, hi: 30, ticks: 1)
    check(one.hi > one.lo, "просьба об одной засечке не схлопывает шкалу")
}

// MARK: Сглаживание без перелёта

do {
    // Зубчатые данные — тот самый случай, на котором прежнее сглаживание
    // заворачивалось петлёй: ±1 кг за сутки при шаге в пиксели.
    let zig: [CGPoint] = [(0, 50), (20, 10), (40, 48), (60, 12), (80, 52), (100, 9), (120, 30)]
        .map { CGPoint(x: $0.0, y: $0.1) }
    let segs = MonotoneCurve.segments(zig)
    check(segs.count == zig.count - 1, "сегментов на один меньше, чем точек")
    var overshoot = 0
    var xBackwards = 0
    for (i, sg) in segs.enumerated() {
        let a = zig[i], b = zig[i + 1]
        let lo = min(a.y, b.y), hi = max(a.y, b.y)
        var prevX = a.x
        for k in 0...50 {
            let pt = MonotoneCurve.point(from: a, sg, t: CGFloat(k) / 50)
            if pt.y < lo - 1e-6 || pt.y > hi + 1e-6 { overshoot += 1 }
            if pt.x < prevX - 1e-6 { xBackwards += 1 }
            prevX = pt.x
        }
        check(sg.end == b, "сегмент кончается ровно в измерении")
    }
    check(overshoot == 0, "кривая не выходит за пределы соседних измерений", "перелётов \(overshoot)")
    check(xBackwards == 0, "кривая не заворачивает назад по времени", "шагов назад \(xBackwards)")

    // В вершине касательная горизонтальна: контрольные точки по обе стороны
    // от пика лежат на его высоте.
    let peak = zig[4]
    check(near(Double(segs[3].control2.y), Double(peak.y), 1e-9), "у вершины касательная горизонтальна (слева)")
    check(near(Double(segs[4].control1.y), Double(peak.y), 1e-9), "у вершины касательная горизонтальна (справа)")

    // Монотонный ряд остаётся монотонным.
    let ramp = (0..<8).map { CGPoint(x: CGFloat($0) * 10, y: CGFloat($0 * $0)) }
    var prevY: CGFloat = -1
    var nonMonotone = 0
    for (i, sg) in MonotoneCurve.segments(ramp).enumerated() {
        for k in 0...50 {
            let y = MonotoneCurve.point(from: ramp[i], sg, t: CGFloat(k) / 50).y
            if y < prevY - 1e-6 { nonMonotone += 1 }
            prevY = y
        }
    }
    check(nonMonotone == 0, "растущий ряд не идёт вниз между точками", "нарушений \(nonMonotone)")

    // Плато: две одинаковые высоты подряд — между ними ровно прямая.
    let flat = [CGPoint(x: 0, y: 5), CGPoint(x: 10, y: 20), CGPoint(x: 20, y: 20), CGPoint(x: 30, y: 3)]
    let mid = MonotoneCurve.point(from: flat[1], MonotoneCurve.segments(flat)[1], t: 0.5)
    check(near(Double(mid.y), 20, 1e-9), "плато остаётся плоским", "\(mid.y)")

    // Вырожденные входы не роняют.
    check(MonotoneCurve.segments([]).isEmpty, "пустой вход — пусто")
    check(MonotoneCurve.segments([CGPoint(x: 1, y: 1)]).isEmpty, "одна точка — пусто")
    let two = MonotoneCurve.segments([CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 10)])
    check(two.count == 1 && near(Double(MonotoneCurve.point(from: .zero, two[0], t: 0.5).y), 5, 1e-9),
          "две точки — прямая")
}

// MARK: Раскладка вокруг сгиба iPhone Duo

do {
    // Обычный iPhone и внешний экран Duo (в обоих положениях) — одна колонка.
    check(Pane(width: 402, height: 0).shape == .narrow, "iPhone — узкая раскладка")
    check(Pane(width: 382, height: 0).shape == .narrow, "внешний экран Duo — узкая раскладка")
    check(Pane().shape == .narrow, "до первого замера — узкая раскладка")

    // Внутренний экран книжкой: сгиб посередине ОКНА, а справа 84 pt занимает
    // система, поэтому колонки не равны, зато стык лежит ровно на сгибе.
    let book = Pane(width: 867, height: 557, foldX: 475.5)
    let c = book.columns
    check(book.shape == .wide, "книжкой — две колонки")
    check(near(Pane.margin + c.leading + Pane.gutter / 2, 475.5), "стык колонок лежит на сгибе")
    check(near(c.leading + c.trailing + 2 * Pane.margin + Pane.gutter, 867), "колонки занимают всё место")
    check(min(c.leading, c.trailing) >= Pane.minColumn, "обе колонки не уже минимума")

    // Сгиб неизвестен или прижат к краю — поровну, а не обрубок в 40 pt.
    let even = Pane(width: 867, height: 557).columns
    check(near(even.leading, even.trailing), "без сгиба колонки равны")
    let edge = Pane(width: 867, height: 557, foldX: 100).columns
    check(near(edge.leading, edge.trailing), "сгиб у края — колонки равны")

    // Повёрнут набок: главное целиком над сгибом.
    let turned = Pane(width: 669, height: 869, foldY: 393.5)
    check(turned.shape == .tall, "набок — главное сверху")
    check(turned.upperHeight < 393.5, "верхняя часть не заходит на сгиб")
    check(near(Pane(width: 669, height: 800).upperHeight, 400), "без сгиба верхняя часть — половина")
    check(near(Pane(width: 669, height: 800, foldY: 20).upperHeight, 400), "сгиб у края — половина")

    // Окно решает, сложен ли телефон; замер вкладки — только подробности.
    typealias M = WindowSpace.Measure
    let inner = WindowSpace(size: CGSize(width: 951, height: 669), bottom: 34, trailing: 84, foldX: 475.5)
    let innerTall = WindowSpace(size: CGSize(width: 669, height: 951), top: 82, bottom: 34, foldY: 475.5)
    let cover = WindowSpace(size: CGSize(width: 466, height: 678), bottom: 34, trailing: 84)
    let coverSide = WindowSpace(size: CGSize(width: 678, height: 466), leading: 84, bottom: 34)
    let bookFrame = CGRect(x: 0, y: 82, width: 867, height: 553)

    // Снимок владельца 28.12.2026: на внешнем экране остался замер раскрытого.
    let stale = M(frame: bookFrame, window: inner.size)
    check(cover.pane(measured: stale).shape == .narrow, "сложен стоймя с чужим замером — одна колонка")
    check(coverSide.pane(measured: stale).shape == .narrow, "сложен на боку с чужим замером — одна колонка")
    check(cover.pane(measured: M(frame: bookFrame, window: cover.size)).shape == .narrow,
          "сложен, а ширина в замере раскрытая — всё равно одна колонка")
    check(coverSide.pane(in: CGRect(x: 0, y: 0, width: 678, height: 466)).shape == .narrow,
          "внешний экран на боку во всю ширину (678) — одна колонка")
    for (w, h) in [(402.0, 874.0), (874, 402), (440, 956), (956, 440), (375, 667)] {
        let phone = WindowSpace(size: CGSize(width: w, height: h), top: 62, bottom: 34)
        check(phone.pane(measured: stale).shape == .narrow, "iPhone \(w)×\(h) — одна колонка")
    }

    check(inner.pane(measured: stale) == Pane(width: 867, height: 553, foldX: 475.5), "раскрыт — верим замеру")
    let guess = inner.pane(measured: M(frame: .zero, window: cover.size))
    check(guess.shape == .wide, "раскрыт с замером внешнего экрана — две колонки")
    check(near(guess.width, 867) && near(guess.height, 553), "оценка места совпала с замером книжки")
    check(guess.foldX == 475.5, "сгиб в оценке на месте")
    check(innerTall.pane(measured: stale).shape == .tall, "повернули, замер прежний — высокая раскладка")
    check(innerTall.pane(measured: stale).foldY == 393.5, "и сгиб в ней там же, где по замеру")
    check(innerTall.pane(measured: M(frame: bookFrame, window: innerTall.size)).shape == .tall,
          "рамка не помещается в окно — замеру не верим")

    // Фон: система примеряет сложенному раскрытый экран.
    let keeper = WindowKeeper()
    check(keeper.settle(cover, background: false) == cover, "на экране — как есть")
    check(keeper.settle(inner, background: true) == cover, "примерка в фоне сложенный не перестраивает")
    check(keeper.settle(cover, background: true) == cover, "вернули обратно — тот же")
    check(keeper.settle(inner, background: false) == inner, "раскрыли и открыли — раскрытый")
    check(keeper.settle(cover, background: true) == cover, "сложили в фоне — сразу сложенный")
    check(keeper.settle(inner, background: true) == inner, "раскрытому примерили сложенный — вернулся раскрытым")
    check(WindowKeeper().settle(inner, background: true) == inner, "запуск в фоне — как есть")
}

// MARK: Миниатюра в щётке

do {
    let start = Date(timeIntervalSinceReferenceDate: 0)
    typealias Rec = (date: Date, kg: Double)
    func at(_ d: Double) -> Date { start.addingTimeInterval(d * day) }
    func make(_ r: [Rec], forecast: Bool = false, slope: Double? = nil) -> WeightOverview {
        WeightOverview.build(r, timeline: WeightTimeline(start: r.first?.date ?? start,
                                                         dataEnd: r.last?.date ?? start,
                                                         forecast: forecast), slope: slope)
    }
    let widths = [170.0, 330, 450, 850, 900]

    // Одиннадцать лет с пропусками: каждый седьмой промежуток — трое суток и
    // один перерыв в сто. Ровно тот случай, где от линии оставались обрывки.
    var long: [Rec] = []
    var d = 0.0
    var i = 0
    while d < 4200 {
        long.append((at(d), 80 + 5 * sin(d / 300) + (i % 2 == 0 ? 0.6 : -0.6)))
        d += i == 900 ? 100 : (i % 7 == 0 ? 3 : 1)
        i += 1
    }
    let o = make(long)
    check(o.vertices.count > 100 && o.vertices.count <= WeightOverview.buckets,
          "вершин не больше корзин", "\(o.vertices.count)")
    check(zip(o.vertices.dropFirst(), o.vertices).allSatisfy { $0.x > $1.x }, "x миниатюры строго растёт")
    check(o.vertices.allSatisfy { (0...1).contains($0.x) && (0...1).contains($0.y) }, "вершины в 0…1")
    check(o.vertices.first?.x == 0 && near(o.vertices.last?.x ?? 0, 1, 1e-12),
          "линия идёт от первого взвешивания до последнего")
    for w in widths {
        let s = o.strokes(width: w, height: 44)
        // ГЛАВНОЕ: одна ломаная через ВСЕ вершины, от края до края.
        check(s.all.count == o.vertices.count, "ни одна вершина не потеряна (\(w))", "\(s.all.count)")
        check(zip(s.all.dropFirst(), s.all).allSatisfy { $0.x > $1.x }, "линия идёт только вправо (\(w))")
        check(near(Double((s.all.last?.x ?? 0) - (s.all.first?.x ?? 0)), w, 1e-6), "линия во всю ширину (\(w))")
        check(s.all.allSatisfy { $0.y >= 6 - 1e-9 && $0.y <= 39 + 1e-9 }, "линия не касается краёв полосы (\(w))")
    }

    // Одиночный выброс не плющит линию, а устойчивое изменение выбросом не считается.
    var rogue: [Rec] = (0..<100).map { (at(Double($0)), 90 - Double($0) * 0.09) }
    rogue[40].kg = 52
    let ry = make(rogue).vertices.map(\.y).sorted()
    check(ry[95] - ry[5] >= 0.5, "выброс оставляет линии не меньше половины высоты", "\(ry[95] - ry[5])")
    check(ry[0] == 0, "сам выброс виден у края")
    let kept: [Rec] = (0..<1000).map { (at(Double($0)), $0 < 60 ? 90 - Double($0) / 6 : 80) }
    let ky = make(kept).vertices.map(\.y)
    check(Set(ky.prefix(8)).count == 8, "быстрое похудение не срезано плоской полкой")

    // Плоская история — по середине, а не по нижней кромке.
    let flat = make((0..<40).map { (at(Double($0)), 81) })
    check(flat.vertices.allSatisfy { near($0.y, 0.5, 1e-9) }, "плоская история идёт посередине")

    // Мало записей.
    check(make([]).vertices.isEmpty, "пустая история — пусто")
    check(make([(at(0), 80)]).vertices.isEmpty, "одна запись — линии нет")
    check(make([(at(0), 80), (at(0), 81)]).vertices.isEmpty, "две записи в одну секунду — линии нет")
    let two = make([(at(0), 82), (at(9), 81)])
    check(two.vertices.map(\.x) == [0, 1] && two.vertices.map(\.y) == [1, 0], "две записи — отрезок во всю ширину")
    check(two.strokes(width: 900, height: 44).all.count == 2, "две записи — отрезок и в пунктах")
    check(make([(at(0), 82), (at(0.001), 81)]).vertices.count == 2, "две записи за полторы минуты — отрезок")
    check(make([(at(0), 82), (at(1), .nan), (at(2), 81)]).vertices.allSatisfy { $0.y.isFinite }, "нечисло не проходит")

    // Прогноз: виден на короткой истории, на длинной — уже пункта, и его нет.
    let short = make((0..<60).map { (at(Double($0)), 85 - Double($0) * 0.05) }, forecast: true, slope: -0.05)
    check((short.vertices.last?.x ?? 1) < 1, "линия кончается на данных, а не на прогнозе")
    let tail = short.strokes(width: 450, height: 44).forecast
    check(tail.count == 2 && near(Double(tail[1].x), 450, 1e-9), "прогноз доходит до края полосы")
    check(tail.count == 2 && tail[1].y > tail[0].y + 1, "падающий прогноз идёт вниз, а не вдоль кромки")
    check(make(long, forecast: true, slope: 0.1).strokes(width: 900, height: 44).forecast.isEmpty,
          "хвост уже шести пунктов не рисуется")
    check(make(long, slope: 0.1).forecastY == nil, "без хвоста домена прогноза нет")
    check(o.strokes(width: 0, height: 44).all.isEmpty && o.strokes(width: 300, height: 5).all.isEmpty,
          "вырожденный размер — пусто")
}

// MARK: Средний процент жира

do {
    let msk = TimeZone(secondsFromGMT: 3 * 3600)!
    typealias Rec = (date: Date, fat: Double?)
    func at(_ d: Double, _ h: Double = 8) -> Date {
        Date(timeIntervalSinceReferenceDate: d * day + (h - 3) * hour)
    }
    func series(_ r: [Rec]) -> [FatAverage.Point] { FatAverage.series(r, timeZone: msk) }

    let flat = series((0..<30).map { (at(Double($0)), 19) })
    check(flat.allSatisfy { near($0.value, 19, 1e-12) }, "ровный жир даёт ровное среднее")
    check(flat.count == 30 - (FatAverage.minDays - 1), "первые дни без среднего: измерений мало")

    // ГЛАВНОЕ: недельный ход исчезает целиком, в какое бы время дня ни встать
    // на весы. Окно в 168 часов брало бы один день недели дважды.
    let week: [Double] = [-1.2, -0.6, 0, 0.3, 0.5, 0.6, 0.4]
    let wavy: [Rec] = (0..<60).map { i in
        let f: Double = 19 + week[i % 7]
        return (at(Double(i), 5 + Double((i * 5) % 7)), f)
    }
    let w = series(wavy).dropFirst(4).map(\.value)
    check((w.max() ?? 1) - (w.min() ?? 0) < 1e-9, "недельный ход погашен")

    let once: [Rec] = [(at(0), 18), (at(1), 20), (at(2), 22)]
    let many: [Rec] = [(at(0), 18), (at(1), 20), (at(2, 7), 21), (at(2, 8), 22), (at(2, 9), 23)]
    check(near(series(once).last?.value ?? 0, series(many).last?.value ?? 1, 1e-12),
          "три взвешивания за день — один голос")

    let holes: [Rec] = [(at(0), 18), (at(0.5), nil), (at(1), 20), (at(2), 22), (at(3), nil), (at(4), 20)]
    check(series(holes) == series(holes.filter { $0.fat != nil }), "запись без жира среднего не меняет")
    check(series(holes).last?.breakBefore == false, "запись без жира линию не рвёт")
    check(series([0, 1, 2, 7].map { (at($0), 19) }).last?.breakBefore == false, "пять дней перерыва — линия цела")
    check(series([0, 1, 2, 8, 9, 10].map { (at($0), 19) }).last?.breakBefore == true,
          "общих дней нет — линия рвётся")
    check(series((0..<9).map { (at(Double($0) * 4), 19) }).isEmpty, "раз в четыре дня — среднего нет")
    check(series([]).isEmpty, "пустая история — пусто")

    // Новое измерение не перерисовывает прошлое.
    let all = series(wavy)
    check((0...wavy.count).allSatisfy { k in
        let part = series(Array(wavy.prefix(k)))
        return part == Array(all.prefix(part.count))
    }, "добавленное измерение не меняет прошлое")

    for id in ["Europe/Moscow", "America/New_York", "Asia/Kolkata", "Australia/Lord_Howe"] {
        let tz = TimeZone(identifier: id)!
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let base = cal.startOfDay(for: Date(timeIntervalSinceReferenceDate: 0))
        let zero = FatAverage.dayNumber(base, tz)
        check((0..<2000).allSatisfy { i in
            let d = base.addingTimeInterval(Double(i) * day * 1.0371 + 1234)
            return FatAverage.dayNumber(d, tz) - zero
                == cal.dateComponents([.day], from: base, to: cal.startOfDay(for: d)).day!
        }, "номер дня как у календаря, с переводом часов (\(id))")
    }

    // Размах видимой части: края окна интерполируются, разрыв — нет.
    let line = [FatAverage.Point(date: at(0), value: 18, breakBefore: true),
                FatAverage.Point(date: at(4), value: 22, breakBefore: false),
                FatAverage.Point(date: at(20), value: 30, breakBefore: true)]
    let e = FatAverage.extent(line, from: at(1), to: at(2))
    check(near(e?.lo ?? 0, 19, 1e-9) && near(e?.hi ?? 0, 20, 1e-9), "окно между точками видит линию")
    check(FatAverage.extent(line, from: at(5), to: at(19)) == nil, "в разрыве показывать нечего")

    // Шкала.
    check(FatAverage.span(raw: nil, average: nil) == nil, "нет ни одной линии — нет шкалы")
    let only = FatAverage.span(raw: nil, average: (18.9, 19.1))!
    check(near(only.hi - only.lo, FatAverage.minSpan) && near((only.hi + only.lo) / 2, 19),
          "дрожь среднего не растянута на весь кадр")
    let both = FatAverage.span(raw: (18, 20), average: (17.5, 19))!
    check(both.lo == 17.5 && both.hi == 20, "шкала вмещает обе линии")
    let raw = FatAverage.span(raw: (18, 18.1), average: nil)!
    check(raw.lo == 18 && raw.hi == 18.1, "без среднего шкала прежняя")
    for want in 3...6 {
        let n = WeightAxis.aligned(lo: only.lo, hi: only.hi, ticks: want)
        check(n.lo <= only.lo && n.hi >= only.hi
              && WeightAxis.ticks(lo: n.lo, hi: n.hi, step: n.step).count == want,
              "шкала среднего ложится на сетку веса (\(want))")
    }
}

// MARK: Края экрана

do {
    typealias Edges = ScreenEdges
    // Внутренний экран Duo книжкой: числа — из симулятора (iOS 27.1).
    let book = Edges(size: CGSize(width: 951, height: 669),
                     corners: .init(topLeading: 55, topTrailing: 55, bottomLeading: 55, bottomTrailing: 55),
                     safeSides: .init(leading: 0, trailing: 84), occlusions: [])
    check(book.canvas(68...543) == Edges.Sides(), "полотно на раскрытом Duo — от края до края")
    check(book.top == Edges.margin && book.bottom == Edges.margin, "сверху и снизу обычное поле")
    let head = book.row(16...60)
    check(head.leading == head.trailing && head.leading > 25, "шапка обходит скругление", "\(head.leading)")
    check(book.row(559...603) == Edges.Sides(leading: Edges.gap, trailing: Edges.gap), "щётка выше скругления")

    // Угол строки не ближе `gap` к дуге стекла — на любой высоте.
    for r in [39.0, 55, 59, 62] as [CGFloat] {
        for d in stride(from: CGFloat(0), through: 80, by: 1) {
            let x = Edges.cornerInset(radius: r, distance: d)
            let dx = r - x, dy = r - d
            let inside = dx <= 0 || dy <= 0 || (dx * dx + dy * dy).squareRoot() <= r - Edges.gap + 1e-6
            // У самой кромки места с зазором нет вовсе — там отступ на весь радиус.
            check(inside || (dy > r - Edges.gap && x == r), "строка не заходит на угол (r \(r), d \(d))")
        }
    }
    check(Edges.cornerInset(radius: 0, distance: 0) == Edges.gap, "прямой угол — обычный зазор")

    // Внешний экран Duo на боку: камера слева сверху, а у другого бока — справа снизу.
    let size = CGSize(width: 678, height: 466)
    let camera = [CGRect(x: 29, y: 29, width: 37, height: 37), CGRect(x: 0, y: 0, width: 84, height: 82)]
    let a = Edges(size: size, corners: .init(topLeading: 59, topTrailing: 59, bottomLeading: 8, bottomTrailing: 8),
                  occlusions: camera)
    check(a.row(16...60).leading == 84, "шапка встаёт правее камеры")
    check(a.canvas(68...340) == Edges.Sides(), "камера, задевшая полотно краем, ширины не отнимает")
    check(a.row(356...400).leading == Edges.gap, "щётка внизу камеру не замечает")
    let b = Edges(size: size, corners: .init(topLeading: 8, topTrailing: 8, bottomLeading: 59, bottomTrailing: 59),
                  occlusions: camera.map { CGRect(x: 678 - $0.maxX, y: 466 - $0.maxY, width: $0.width, height: $0.height) })
    check(b.row(422...450).trailing == 84 && b.row(366...410).trailing == 84, "кнопки и щётка левее камеры")
    check(b.row(16...60) == Edges.Sides(leading: Edges.gap, trailing: Edges.gap), "шапка от края до края")

    // Обычный iPhone на боку: «остров» слева закрыл бы кривую.
    var phone = Edges(size: CGSize(width: 874, height: 402),
                      corners: .init(topLeading: 62, topTrailing: 62, bottomLeading: 62, bottomTrailing: 62),
                      safeBottom: 21, safeSides: .init(leading: 62, trailing: 62),
                      occlusions: [CGRect(x: 0, y: 142, width: 62, height: 117)])
    check(phone.canvas(68...276) == Edges.Sides(leading: 62, trailing: 0), "кривая начинается за островом")
    check(phone.row(16...60).leading < 62, "шапка острова не касается")
    // Камера раскрытого Duo во время звонка: книжкой вверх ногами щётку она
    // задевает на два пункта из сорока четырёх, а кнопки — всерьёз.
    var flipped = book
    flipped.occlusions = [CGRect(x: 216, y: 611, width: 58, height: 37)]
    check(flipped.row(569...613).leading == Edges.gap, "задетая краешком щётка места не теряет")
    check(flipped.row(625...653).leading == 274, "кнопки отходят от камеры")
    // Набок камера ложится на колонку цифр: полотно отступает, но только если
    // цифры там есть. У другого бока — то же с весом.
    var aside = Edges(size: CGSize(width: 669, height: 951), corners: book.corners,
                      occlusions: [CGRect(x: 21, y: 215, width: 37, height: 58)])
    check(aside.canvas(68...833, labels: .init(leading: 38, trailing: 38)).leading == 58, "цифры жира не под камерой")
    check(aside.canvas(68...833, labels: .init(leading: 0, trailing: 38)) == Edges.Sides(), "без цифр — от края до края")
    aside.occlusions = [CGRect(x: 611, y: 678, width: 37, height: 58)]
    check(aside.canvas(68...833, labels: .init(leading: 0, trailing: 38)).trailing == 58, "цифры веса не под камерой")
    // Полоска «Домой» возвращается от касания — кнопки на ней не лежат.
    var home = book
    home.safeBottom = 34
    check(home.bottom == 24, "кнопки выше полоски «Домой»")
    // Система старше 27.1 о вырезах молчит — остаётся безопасная зона.
    phone.occlusions = nil
    check(phone.canvas(68...276) == Edges.Sides(leading: 62, trailing: 62), "без вырезов — безопасная зона")
    check(phone.bottom == 21, "снизу — безопасная зона")
    // Стоймя: остров по центру сверху, шапка опускается под него.
    let up = Edges(size: CGSize(width: 402, height: 874), corners: phone.corners,
                   occlusions: [CGRect(x: 142, y: 0, width: 117, height: 62)])
    check(up.top == 62, "шапка под островом")
}

// MARK: Подписи дат

check(WeightAxis.dateLabels(width: 300, days: 30) == 3 && WeightAxis.dateLabels(width: 479, days: 2) == 3,
      "в карточке три даты")
for w in stride(from: 480.0, through: 1400, by: 20) {
    let n = WeightAxis.dateLabels(width: w, days: 30)
    // Колонки цифр по бокам отнимают у дат до 80 pt.
    check(n % 2 == 0 && n >= 4 && (w - 80) / Double(n - 1) >= 110,
          "на широком экране дат чётное число и им не тесно (\(w))", "\(n)")
    for days in stride(from: 2.0, through: 12, by: 0.25) {
        let k = WeightAxis.dateLabels(width: w, days: days)
        check(k % 2 == 0 && k >= 2 && days / Double(k - 1) >= 1, "даты не повторяются (\(w), \(days))", "\(k)")
    }
}

// MARK: Засечки на высоком экране

check(WeightAxis.maxTicks(height: 198) == 5 && WeightAxis.maxTicks(height: 0) == 5, "в карточке засечек не больше пяти")
check(WeightAxis.maxTicks(height: 450) == 7 && WeightAxis.maxTicks(height: 2000) == 9, "на высоком экране их больше")
do {
    let low = WeightAxis.nice(lo: 77.3, hi: 82.9), tall = WeightAxis.nice(lo: 77.3, hi: 82.9, maxTicks: 7)
    check(tall.hi - tall.lo < low.hi - low.lo, "высокий экран даёт шкалу теснее", "\(tall)")
}

print(failures == 0
      ? "✅ ядро графика: \(checks) проверок, все прошли"
      : "\(failures) из \(checks) проверок упали")
exit(failures == 0 ? 0 : 1)
