import Foundation

/// Средний процент жира: среднее СУТОЧНЫХ средних за 7 календарных дней,
/// заканчивая днём измерения.
///
/// Ровно неделя — потому что у веса и импеданса недельный ход (в понедельник
/// воды в теле больше, чем в субботу), и окно в 7 дней гасит его целиком: в нём
/// каждый день недели встречается не больше одного раза. Окно в 168 ЧАСОВ этого
/// не гарантирует: взвесился в прошлый понедельник в 8:00, в этот в 7:00 — и
/// понедельников в окне два. Поэтому счёт идёт номерами календарных дней.
///
/// Окно смотрит только НАЗАД: добавленное измерение никогда не меняет уже
/// нарисованную часть линии.
enum FatAverage {
    /// Ширина окна, календарных дней.
    static let days = 7
    /// Меньше стольких РАЗНЫХ дней в окне — значения нет.
    static let minDays = 3
    /// Уже этого шкала не бывает, если в окне есть только среднее, процентных
    /// пунктов. Среднее за недели гуляет на пункт-полтора из-за воды в теле, и
    /// на тесной шкале этот почти ровный уровень выглядел бы горами. Четыре
    /// пункта — обычный размах дневной линии.
    static let minSpan = 4.0

    struct Point: Equatable {
        let date: Date
        let value: Double
        /// Окна этой и предыдущей точки не имеют общего дня — линия рвётся.
        let breakBefore: Bool
    }

    /// Номер местного календарного дня. Не `Calendar`: здесь нужны только
    /// равенство и разность дней, а перевод часов учтён смещением пояса.
    static func dayNumber(_ d: Date, _ tz: TimeZone) -> Int {
        Int(((d.timeIntervalSinceReferenceDate + Double(tz.secondsFromGMT(for: d))) / 86_400)
            .rounded(.down))
    }

    /// `items` — ПО ВОЗРАСТАНИЮ даты. Записи без жира пропускаются и линию НЕ
    /// рвут: ручная запись среди недели среднему не мешает.
    static func series(_ items: [(date: Date, fat: Double?)],
                       timeZone tz: TimeZone = .current) -> [Point] {
        var out: [Point] = []
        // Не больше `days` ведёрок, поэтому весь проход — O(n), а сумма
        // собирается заново и не копит ошибку вычитаний.
        var buckets: [(day: Int, sum: Double, n: Int)] = []
        var lastDay: Int?
        for it in items {
            guard let f = it.fat, f.isFinite else { continue }
            let day = dayNumber(it.date, tz)
            if let l = buckets.last, l.day == day {
                buckets[buckets.count - 1].sum += f
                buckets[buckets.count - 1].n += 1
            } else {
                buckets.append((day, f, 1))
            }
            buckets.removeAll { $0.day <= day - days }
            guard buckets.count >= minDays else { continue }
            let mean = buckets.reduce(0) { $0 + $1.sum / Double($1.n) } / Double(buckets.count)
            out.append(Point(date: it.date, value: mean,
                             breakBefore: lastDay.map { day - $0 >= days } ?? true))
            lastDay = day
        }
        return out
    }

    /// Размах ВИДИМОЙ части линии вместе со значениями ровно на краях окна.
    static func extent(_ s: [Point], from t0: Date, to t1: Date) -> (lo: Double, hi: Double)? {
        var lo = Double.infinity, hi = -Double.infinity
        func add(_ v: Double) { lo = Swift.min(lo, v); hi = Swift.max(hi, v) }
        for (i, p) in s.enumerated() {
            if p.date >= t0, p.date <= t1 { add(p.value) }
            guard i > 0, !p.breakBefore else { continue }
            let a = s[i - 1], dt = p.date.timeIntervalSince(a.date)
            guard dt > 0 else { continue }
            for e in [t0, t1] where a.date < e && e < p.date {
                add(a.value + (p.value - a.value) * e.timeIntervalSince(a.date) / dt)
            }
        }
        return lo <= hi ? (lo, hi) : nil
    }

    /// Что обязана вместить шкала жира: дневная линия, средняя или обе сразу.
    /// `nil` — в окне нет ни той, ни другой.
    static func span(raw: (lo: Double, hi: Double)?,
                     average: (lo: Double, hi: Double)?) -> (lo: Double, hi: Double)? {
        guard let a = average else { return raw }
        guard let r = raw else {
            let more = Swift.max(0, minSpan - (a.hi - a.lo)) / 2
            return (a.lo - more, a.hi + more)
        }
        return (Swift.min(r.lo, a.lo), Swift.max(r.hi, a.hi))
    }
}
