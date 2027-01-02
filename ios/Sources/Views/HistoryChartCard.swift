import SwiftUI

/// Карточка графика — ЕДИНСТВЕННАЯ вьюха, читающая живое `model.window`.
/// Кадры жеста дальше неё не выходят.
struct HistoryChartCard: View {
    @Environment(\.palette) private var palette
    @Environment(AppSettings.self) private var settings
    @Environment(\.scenePhase) private var scenePhase

    let model: WeightChartModel
    /// Высота полотна в списке и на панели. Во весь экран полотно забирает всё,
    /// что осталось от остальных строк.
    var chartHeight: CGFloat = 240
    /// График во весь экран: карточка занимает ВСЁ стекло, и каждая её строка
    /// сама обходит углы и вырез камеры. `nil` — обычная карточка.
    var screen: ScreenEdges?
    var onToggleFullscreen: (() -> Void)?

    private var fullscreen: Bool { screen != nil }

    private static let headerHeight: CGFloat = 52
    private static let brushHeight: CGFloat = 44
    private static let controlsHeight: CGFloat = 28
    private static let brushGap: CGFloat = 10
    private static let controlsGap: CGFloat = 12

    /// Всё, что карточка занимает помимо полотна: шапка, щётка и ряд кнопок.
    /// Одним числом и в одном месте — из него раскладки считают высоту
    /// графика, и разъехаться этим двум нельзя.
    static let chromeHeight = headerHeight + brushGap + brushHeight + controlsGap + controlsHeight

    /// Поля каждой строки карточки.
    private struct Room {
        var top: CGFloat = 0
        var bottom: CGFloat = 0
        var header = ScreenEdges.Sides(leading: 6, trailing: 6)
        var canvas = ScreenEdges.Sides()
        var brush = ScreenEdges.Sides()
        var controls = ScreenEdges.Sides(leading: 6, trailing: 6)

        init(_ screen: ScreenEdges?, showsFat: Bool) {
            guard let e = screen else { return }
            top = e.top
            bottom = e.bottom
            let canvasTop = top + headerHeight
            let controlsTop = e.size.height - bottom - controlsHeight
            let brushTop = controlsTop - controlsGap - brushHeight
            header = e.row(top...(canvasTop - 8))
            canvas = e.canvas(canvasTop...Swift.max(canvasTop, brushTop - brushGap),
                              labels: .init(leading: showsFat ? 38 : 0, trailing: 38))
            brush = e.row(brushTop...(brushTop + brushHeight))
            controls = e.row(controlsTop...(controlsTop + controlsHeight))
            // Углы у шапки и кнопок срезают чуть по-разному. Почти одинаковые
            // отступы делаем одинаковыми — иначе это читается как небрежность;
            // большая разница значит вырез или прямой угол, её не трогаем.
            func align(_ a: inout CGFloat, _ b: inout CGFloat) {
                if abs(a - b) < 20 { a = Swift.max(a, b); b = a }
            }
            align(&header.leading, &controls.leading)
            align(&header.trailing, &controls.trailing)
        }
    }

    private var showsFat: Bool { settings.showFatSeries || settings.showFatAverage }

    /// Колонка слева появляется ТОЛЬКО под шкалу жира: без второго ряда это
    /// просто отнятая у кривой ширина.
    private func padding(_ sides: ScreenEdges.Sides) -> WeightPlot.Padding {
        guard fullscreen else {
            return .init(top: 14, bottom: 28, leading: showsFat ? 30 : 2, trailing: 40)
        }
        // Кривая и сетка — от самого края стекла, отступают только цифры.
        let left = Swift.max(ScreenEdges.gap, sides.leading + 2)
        let right = Swift.max(ScreenEdges.gap, sides.trailing + 2)
        return .init(top: 14, bottom: 28,
                     leading: showsFat ? left + 28 : sides.leading, trailing: right + 38,
                     labelLeading: left, labelTrailing: right)
    }

    var body: some View {
        let room = Room(screen, showsFat: showsFat)
        VStack(spacing: 0) {
            header
                .padding(.leading, room.header.leading)
                .padding(.trailing, room.header.trailing)
                .padding(.top, room.top)

            GeometryReader { proxy in
                // РОВНО ОДНА сборка геометрии на кадр — её видят и полотно, и
                // метка, и жестовый слой.
                let plot = WeightPlot.build(model.snapshot, window: model.window,
                                            goal: settings.goalWeight,
                                            pullGoal: model.digest.pullGoal,
                                            showGoalLine: settings.showGoalLine,
                                            showForecast: settings.showForecast,
                                            showDots: model.visibleDays <= 45,
                                            size: CGSize(width: proxy.size.width,
                                                         height: proxy.size.height),
                                            padding: padding(room.canvas), niceScale: true,
                                            showFat: settings.showFatSeries,
                                            showFatAverage: settings.showFatAverage,
                                            smooth: settings.smoothCurve)
                let mark = marker(plot)
                ZStack(alignment: .topLeading) {
                    WeightChartCanvas(plot: plot, palette: palette,
                                      markerX: mark?.point.x, markerPoint: mark?.point,
                                      markerFatPoint: mark?.fatPoint,
                                      markerAveragePoint: mark?.averagePoint,
                                      markerHeld: model.markerHeld,
                                      showGoalLine: settings.showGoalLine,
                                      showForecast: settings.showForecast,
                                      showAxis: true)
                        .equatable()

                    // Жестовому слою передаётся ПОЛОСА ЛИНИИ, а не весь кадр:
                    // иначе доля касания в колонке подписей считается неверно.
                    ChartTouchLayer(plot: plot.plot, resetToken: model.resetToken) {
                        model.handle($0, plot: plot)
                    }
                }
            }
            .frame(height: fullscreen ? nil : chartHeight)

            WeightBrush(model: model, height: Self.brushHeight)
                .padding(.leading, room.brush.leading)
                .padding(.trailing, room.brush.trailing)
                .padding(.top, Self.brushGap)

            controls
                .padding(.leading, room.controls.leading)
                .padding(.trailing, room.controls.trailing)
                .padding(.top, Self.controlsGap)
                .padding(.bottom, room.bottom)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { model.abortGestures() }
        }
    }

    // MARK: Шапка

    /// Показания метки живут ЗДЕСЬ, а не выноской над полотном.
    ///
    /// Выноска висела рядом с пальцем и закрывала ровно тот участок кривой,
    /// ради которого её и вызывали (заказ владельца 24.08.2026). Место в шапке
    /// постоянное: цифры не прыгают, кадр не перекрыт, а высота строки одна и
    /// та же с меткой и без неё — от появления подписи ничего не съезжает.
    private var header: some View {
        let marked = model.marked
        return HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 1) {
                Text(marked.map { Fmt.dayLabel($0.date) + ", " + Fmt.time($0.date) }
                     ?? L("range · %d d", model.visibleDays))
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .foregroundStyle(palette.fg2)
                HStack(alignment: .lastTextBaseline, spacing: 5) {
                    // Перекатывание цифр СНЯТО: оно запускало анимацию на
                    // каждом кадре протяжки.
                    Text(marked.map { Fmt.n($0.kg) } ?? spanLabel)
                        .font(.system(size: 24, weight: .semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .foregroundStyle(palette.fg)
                    Text(L("kg"))
                        .font(.system(size: 13))
                        .foregroundStyle(palette.fg2)
                }
            }
            Spacer(minLength: 8)
            if let m = marked {
                readout(m)
            } else {
                // Взвешивается раз-два в неделю — средней линии не будет вовсе,
                // и молчать об этом нельзя: кнопка выглядела бы сломанной.
                Text(settings.showFatAverage && model.snapshot.fatAverage.isEmpty
                     ? L("too few days for an average")
                     : L("press and hold — marker\npinch — zoom"))
                    .font(.system(size: 10))
                    .multilineTextAlignment(.trailing)
                    .foregroundStyle(palette.fg3)
                    .padding(.top, 3)
            }
        }
        .padding(.bottom, 8)
    }

    /// Правая колонка шапки при поднятой метке: дельта и, если включены линии
    /// жира, их значения в том же измерении.
    private func readout(_ m: WeightPoint) -> some View {
        // Дельта берётся ГОТОВОЙ из снимка, а не поиском по всей истории.
        let d = model.snapshot.deltas[m.id]
        return VStack(alignment: .trailing, spacing: 1) {
            Text(d.map { L("%@ kg", Fmt.signed($0)) } ?? L("first"))
                .font(.system(size: 13, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(d.map { palette.delta($0) } ?? palette.fg3)
            if showsFat {
                let fat = fatLabel(m)
                Text(fat ?? L("no body fat"))
                    .font(.system(size: 11))
                    .lineLimit(1)
                    .monospacedDigit()
                    .foregroundStyle(fat == nil ? palette.fg3 : palette.orange)
            }
        }
        .padding(.top, 2)
    }

    /// `nil` — жира у записи нет: добавлена руками, импеданса не было. Молчать
    /// об этом нельзя — читалось бы как «не измерено сегодня».
    private func fatLabel(_ m: WeightPoint) -> String? {
        guard let fat = m.fat else { return nil }
        let raw = settings.showFatSeries ? Fmt.n(fat, 1) : nil
        let average = average(at: m).map { Fmt.n($0.value, 1) }
        switch (raw, average) {
        case (let r?, let a?): return L("body fat %@ %%", r) + " · " + L("avg %@ %%", a)
        case (let r?, nil): return L("body fat %@ %%", r)
        case (nil, let a?): return L("avg body fat %@ %%", a)
        case (nil, nil): return L("too few days for an average")
        }
    }

    private func average(at m: WeightPoint) -> FatAverage.Point? {
        guard settings.showFatAverage else { return nil }
        return model.snapshot.fatAverage.first { $0.date == m.date }
    }

    // MARK: Кнопки под графиком

    private var controls: some View {
        @Bindable var s = settings
        // Полные подписи — где есть место, короткие — на узком телефоне. Рамка
        // на всю ширину вместо Spacer: со Spacer строка отдала бы кнопкам лишь
        // половину места, и короткий вариант выбирался бы всегда.
        func chips(fat: Bool = true, average: String, smooth: Bool) -> some View {
            HStack(spacing: 8) {
                chip(fat ? L("Body fat") : nil, spoken: L("Body fat"),
                     isOn: $s.showFatSeries, tint: palette.orange) {
                    Image(systemName: "percent")
                }
                // Вместо значка — образец линии: она толстая, дневная тонкая.
                chip(average, spoken: L("Average body fat"), isOn: $s.showFatAverage, tint: palette.orange) {
                    Capsule().frame(width: 14, height: 3)
                }
                chip(smooth ? L("Smooth") : nil, spoken: L("Smooth"), isOn: $s.smoothCurve, tint: palette.blue) {
                    Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                }
            }
        }
        return HStack(spacing: 8) {
            ViewThatFits(in: .horizontal) {
                chips(average: L("Average body fat"), smooth: true)
                chips(average: L("Avg fat"), smooth: true)
                chips(average: L("Avg fat"), smooth: false)
                // Самый узкий экран: слово остаётся у ОДНОЙ из двух оранжевых
                // кнопок — без слов их было бы не различить.
                chips(fat: false, average: L("Avg fat"), smooth: false)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let toggle = onToggleFullscreen {
                Button(fullscreen ? L("Exit full screen") : L("Full screen"),
                       systemImage: fullscreen
                       ? "arrow.down.right.and.arrow.up.left"
                       : "arrow.up.left.and.arrow.down.right") {
                    toggle()
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
            }
        }
        .controlSize(.small)
        // Остальной текст карточки постоянного размера, а у ряда — постоянная
        // высота: на самых крупных шрифтах подписи превращались в «Ср.…».
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    /// Кнопка-тумблер со значком и подписью ОДНОГО цвета и размера. Системный
    /// `Label` внутри такой кнопки красил значок в цвет акцента приложения, а
    /// не в цвет тумблера, и рисовал его крупнее слова — «%» выходил синим и
    /// большим рядом с оранжевым «Жир».
    ///
    /// `spoken` — полное имя для VoiceOver там, где подпись сокращена или убрана.
    private func chip(_ title: String?, spoken: String? = nil, isOn: Binding<Bool>, tint: Color,
                      @ViewBuilder icon: () -> some View) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 5) {
                icon()
                if let title { Text(title).lineLimit(1) }
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(isOn.wrappedValue ? tint : palette.fg2)
        }
        .toggleStyle(.button)
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .tint(tint)
        .accessibilityLabel(spoken ?? title ?? "")
    }

    /// Размах берётся из ОСЕВШЕГО окна: на кадрах жеста цифра не пляшет.
    private var spanLabel: String {
        guard let lo = model.digest.lo, let hi = model.digest.hi else { return "—" }
        return "\(Fmt.n(lo, 1)) – \(Fmt.n(hi, 1))"
    }

    /// Метка хранится ДАТОЙ, поэтому при смене окна остаётся на своей секунде
    /// сама. Уехала за край — не рисуем: это замер, и показывать его над чужим
    /// местом нельзя.
    ///
    /// Измерение выбирает `model.marked` — ОДИН раз и по снимку; здесь берётся
    /// ровно оно, по идентификатору. Два независимых поиска «ближайшего» (один
    /// по снимку для шапки, другой по засечкам кадра для кружка) на краю окна
    /// расходились: шапка показывала бы одно измерение, кружок стоял бы на
    /// другом.
    private func marker(_ plot: WeightPlot) -> (sample: WeightPlot.Sample, point: CGPoint,
                                                fatPoint: CGPoint?, averagePoint: CGPoint?)? {
        guard let m = model.marked, m.date >= plot.t0, m.date <= plot.t1,
              let s = plot.samples.first(where: { $0.id == m.id }) else { return nil }
        func onFat(_ v: Double?) -> CGPoint? {
            plot.hasFat ? v.map { CGPoint(x: s.point.x, y: plot.fatY($0)) } : nil
        }
        return (s, s.point, onFat(settings.showFatSeries ? s.fat : nil), onFat(average(at: m)?.value))
    }
}
