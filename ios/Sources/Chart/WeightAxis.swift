import Foundation

/// Шкала весов. Круглые деления — не косметика: пока `lo`/`hi` брались сырыми,
/// все четыре подписи менялись на каждом кадре протяжки.
enum WeightAxis {

    static let steps: [Double] = [0.2, 0.5, 1, 2, 5, 10, 20]

    /// Самый МЕЛКИЙ круглый шаг, при котором засечек не больше `maxTicks`.
    ///
    /// Считать шаг как «размах, делённый на число делений» нельзя: соседние
    /// круглые шаги отличаются вдвое, и размах 16,8 кг попадал на шаг 10 —
    /// шкала растягивалась с 76…92 до 70…100, а кривая садилась на треть
    /// высоты кадра. Перебор от мелкого к крупному берёт первый подходящий,
    /// то есть самую тесную круглую шкалу.
    static func nice(lo: Double, hi: Double,
                     maxTicks: Int = 5) -> (lo: Double, hi: Double, step: Double) {
        let want = Double(Swift.max(2, maxTicks) - 1)
        for step in steps {
            let a = (lo / step).rounded(.down) * step
            let b = (hi / step).rounded(.up) * step
            if (b - a) / step <= want + 1e-9 {
                return (a, b > a ? b : a + step, step)
            }
        }
        let step = steps.last!
        let a = (lo / step).rounded(.down) * step
        var b = (hi / step).rounded(.up) * step
        if b <= a { b = a + step }
        return (a, b, step)
    }

    /// Шкала ВТОРОГО ряда, подогнанная под чужую сетку.
    ///
    /// Линии сетки рисуются по засечкам веса. Если у второго ряда делений
    /// другое число, его подписи повиснут между линиями — и это читается как
    /// ошибка отрисовки, а не как другая шкала. Поэтому шаг берётся сразу под
    /// нужное число засечек, а верх наращивается до РОВНО того же их числа:
    /// обе шкалы кладутся на одну высоту кадра, значит при равном числе
    /// делений j-я подпись садится точно на j-ю линию.
    static func aligned(lo: Double, hi: Double,
                        ticks want: Int) -> (lo: Double, hi: Double, step: Double) {
        guard want >= 2 else { return nice(lo: lo, hi: hi) }
        var s = nice(lo: lo, hi: hi, maxTicks: want)
        // `nice` в крайнем случае отдаёт засечек БОЛЬШЕ, чем просили: таблица
        // шагов кончается на 20, и размах, который в неё не влез, разбивается
        // мельче нужного. Тогда укрупняем шаг сами — иначе подписи второго ряда
        // разъедутся с сеткой ровно там, где данные и так необычные.
        while ticks(lo: s.lo, hi: s.hi, step: s.step).count > want {
            let step = s.step * 2
            let a = (lo / step).rounded(.down) * step
            var b = (hi / step).rounded(.up) * step
            if b <= a { b = a + step }
            s = (a, b, step)
        }
        var n = ticks(lo: s.lo, hi: s.hi, step: s.step).count
        while n < want {
            s.hi += s.step
            n += 1
        }
        return s
    }

    /// Сколько дат подписать под полотном шириной `width` с окном в `days` суток.
    ///
    /// На широком экране трёх дат мало. Там их число ВСЕГДА чётное: у нечётного
    /// средняя подпись встаёт ровно посередине — на сгиб раскрытого Duo.
    /// Соседние подписи не ближе суток: на коротком окне одна и та же дата
    /// иначе повторялась бы дважды.
    static func dateLabels(width: Double, days: Double) -> Int {
        guard width >= 480 else { return 3 }
        let fit = Swift.max(2, Int((width / 300).rounded()))
        let apart = Int(Swift.min(Swift.max(days, 0), 1000) + 1 + 1e-6) / 2
        return 2 * Swift.max(1, Swift.min(fit, apart))
    }

    /// Сколько засечек помещается на полотне высотой `height`. Пять — как было
    /// в карточке; на высоком экране пяти мало: шкала выходит вдвое шире самих
    /// данных, и половина площади пустует.
    static func maxTicks(height: Double) -> Int {
        Swift.min(9, Swift.max(5, Int(height / 70) + 1))
    }

    static func ticks(lo: Double, hi: Double, step: Double) -> [Double] {
        guard step > 0, hi > lo, ((hi - lo) / step) < 100 else { return [lo] }
        return stride(from: lo, through: hi + step / 2, by: step).map { $0 }
    }
}
