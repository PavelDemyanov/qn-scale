import CoreGraphics
import Foundation

/// Миниатюра всей истории для щётки: одна НЕПРЕРЫВНАЯ линия.
///
/// Прежде линия рвалась на каждом перерыве длиннее двух суток, а при
/// прореживании флаги складывались по ИЛИ. На истории в 2585 взвешиваний это
/// дало 109 разрывов на 125 точек: 99 «участков» из одной точки не рисовались
/// вовсе, и от одиннадцати лет оставались 11 чёрточек. Двое суток на такой
/// полосе — четверть пункта, показывать там нечего.
///
/// Считается ОДИН раз на смену истории и от ширины полосы не зависит: все
/// решения «в пунктах» принимает `strokes(width:height:)`.
struct WeightOverview: Equatable {

    /// Корзин времени на весь домен. 180: на полосе 170 pt это точка на пункт,
    /// на 900 pt — точка на пять. Больше — на узкой полосе линия превращается
    /// в щетину, меньше — на широкой видны грани.
    static let buckets = 180
    /// Пол вертикального размаха, кг: плоская история не должна дрожать во всю
    /// высоту полосы.
    static let minSpanKg = 0.6
    /// Насколько одиночный выброс может растянуть шкалу — доля размаха
    /// остальной линии с каждой стороны.
    static let spikeRoom = 0.5
    /// Уже этого, pt, хвост прогноза не рисуется.
    static let minTail = 6.0
    static let insetTop = 6.0
    static let insetBottom = 5.0

    struct Vertex: Equatable {
        /// Доля домена 0…1.
        var x: Double
        /// Доля размаха 0…1, снизу вверх.
        var y: Double
    }

    /// Линия в пунктах: одна ломаная без дыр. Долгие перерывы на ней не
    /// выделены — их серым показывает сам график, а здесь отрезок другой
    /// толщины читался как изъян линии.
    struct Strokes: Equatable {
        var all: [CGPoint] = []
        var forecast: [CGPoint] = []
    }

    var vertices: [Vertex] = []
    /// Высота прогноза на правом краю домена; nil — прогноза нет.
    var forecastY: Double?

    /// `samples` — ПО ВОЗРАСТАНИЮ даты. `slope` — кг в сутки.
    static func build(_ samples: [(date: Date, kg: Double)],
                      timeline: WeightTimeline, slope: Double?) -> WeightOverview {
        let pts = samples.filter { $0.kg.isFinite }
        guard let first = pts.first, let last = pts.last else { return WeightOverview() }
        let x0 = timeline.fraction(of: first.date), x1 = timeline.fraction(of: last.date)
        guard x1 > x0 else { return WeightOverview() }

        // ---- корзины: среднее веса и времени
        var xs: [Double] = [], kg: [Double] = []
        var bucket = -1, n = 0.0, sx = 0.0, sk = 0.0
        func flush() {
            guard n > 0 else { return }
            xs.append(sx / n)
            kg.append(sk / n)
            n = 0; sx = 0; sk = 0
        }
        for p in pts {
            let x = timeline.fraction(of: p.date)
            let b = Swift.min(Int(x * Double(buckets)), buckets - 1)
            if b != bucket {
                flush()
                bucket = b
            }
            n += 1; sx += x; sk += p.kg
        }
        flush()
        if xs.count == 1 {
            // Вся история уместилась в одну корзину — отрезок между краями.
            xs = [x0, x1]; kg = [first.kg, last.kg]
        } else {
            // Линия обязана начинаться и кончаться РОВНО на краях данных.
            xs[0] = x0
            xs[xs.count - 1] = x1
        }

        // ---- шкала
        var r = range(kg)
        var ahead: Double?
        if let slope, slope.isFinite, timeline.tail > 0 {
            // Прогноз раздвигает шкалу, но не больше, чем выброс: зажатый у
            // кромки, падающий прогноз выглядел бы ровным.
            let f = kg[kg.count - 1] + slope * timeline.tail / WeightTimeline.day
            let room = (r.hi - r.lo) * spikeRoom
            r = (Swift.min(r.lo, Swift.max(f, r.lo - room)), Swift.max(r.hi, Swift.min(f, r.hi + room)))
            ahead = f
        }
        func y(_ v: Double) -> Double { Swift.min(Swift.max((v - r.lo) / (r.hi - r.lo), 0), 1) }
        var o = WeightOverview()
        o.vertices = xs.indices.map { Vertex(x: xs[$0], y: y(kg[$0])) }
        o.forecastY = ahead.map(y)
        return o
    }

    /// Размах по линии, из которой скользящая медиана по пяти вершинам убрала
    /// одиночные выбросы (на весы встал кто-то другой). Сам выброс виден, но
    /// растянуть шкалу больше чем на `spikeRoom` не может. Квантили тут не
    /// годятся: «быстро похудел и пять лет держу» они сочли бы выбросом.
    static func range(_ v: [Double]) -> (lo: Double, hi: Double) {
        guard let mn = v.min(), let mx = v.max() else { return (0, minSpanKg) }
        var lo = mn, hi = mx
        if v.count >= 5 {
            let m = v.indices.map { i -> Double in
                let w = v[Swift.max(0, i - 2)...Swift.min(v.count - 1, i + 2)].sorted()
                return w[w.count / 2]
            }
            let a = m.min()!, b = m.max()!
            let room = Swift.max(b - a, minSpanKg) * spikeRoom
            lo = Swift.max(mn, a - room)
            hi = Swift.min(mx, b + room)
        }
        if hi - lo < minSpanKg {
            let c = (lo + hi) / 2
            lo = c - minSpanKg / 2
            hi = c + minSpanKg / 2
        }
        return (lo, hi)
    }

    /// Доли → пункты. `x` умножается ровно на ширину, как в `BrushLayout`:
    /// любой другой отступ увёл бы линию от окна, которое по ней двигают.
    func strokes(width w: Double, height h: Double) -> Strokes {
        var s = Strokes()
        guard vertices.count > 1, w > 0, h > Self.insetTop + Self.insetBottom else { return s }
        func p(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: x * w, y: Self.insetTop + (1 - y) * (h - Self.insetTop - Self.insetBottom))
        }
        s.all = vertices.map { p($0.x, $0.y) }
        if let f = forecastY, let l = vertices.last, (1 - l.x) * w >= Self.minTail {
            s.forecast = [s.all[s.all.count - 1], p(1, f)]
        }
        return s
    }
}
