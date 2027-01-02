import SwiftUI

/// История: график с щёткой, итоги за окно и список измерений.
///
/// Живое окно живёт в `WeightChartModel` и читается ТОЛЬКО карточкой графика.
/// Этот экран читает `digest` — сводку по зафиксированному окну, — поэтому на
/// кадрах жеста список не перестраивается вовсе.
struct HistoryView: View {
    @Environment(\.palette) private var palette
    @Environment(AppSettings.self) private var settings
    /// Телефон на боку — компактная высота. Именно по ней, а не по
    /// `UIDevice.orientation`: последняя врёт, когда телефон лежит на столе.
    @Environment(\.verticalSizeClass) private var vClass
    @Environment(\.pane) private var pane

    let items: [WeighIn]
    let onOpenDay: (WeighIn) -> Void
    let onManualAdd: () -> Void
    let onLoadSample: () -> Void
    let onImportHealth: () -> Void

    @State private var model = WeightChartModel()
    /// «Во весь экран» без поворота: на раскрытом Duo система поворачивать
    /// отказывается, и график разворачивается сменой раскладки. Помнит, в
    /// какой раскладке просили: сложили телефон — просьба была не об этом экране.
    @State private var expandedIn: Pane.Shape?

    /// Ключ пересборки снимка. Взвешивания только добавляются и удаляются —
    /// правки веса в середине истории в приложении нет, поэтому количество и
    /// крайние даты ключ исчерпывают.
    private struct SnapshotKey: Equatable {
        var count: Int
        var first: Date?
        var last: Date?
        var goal: Double
        var forecast: Bool
        var profile: Profile
    }

    private var key: SnapshotKey {
        SnapshotKey(count: items.count, first: items.first?.date, last: items.last?.date,
                    goal: settings.goalWeight, forecast: settings.showForecast,
                    profile: settings.profile)
    }

    private var landscape: Bool { vClass == .compact }
    private var fullscreen: Bool { !items.isEmpty && (landscape || expandedIn == pane.shape) }

    var body: some View {
        Group {
            if items.isEmpty {
                emptyState
            } else if fullscreen {
                fullscreenChart
            } else if pane.shape != .narrow {
                unfolded
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .listBackdrop()
            } else {
                List {
                    Section {
                        // Переключатель — ОТДЕЛЬНОЙ строкой, а не внутри карточки:
                        // внутри он рисовался, но в область нажатия строки не
                        // попадал и молча не работал, пока список не прокрутят.
                        periodPicker

                        HistoryChartCard(model: model, onToggleFullscreen: enterFullscreen)
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))

                    summarySection
                    measurementsSection
                }
                // Прокрутку гасим только на время жеста ПО ГРАФИКУ и метки.
                // Для щётки — НЕ гасим: переключение `scrollDisabled` посреди
                // жеста само способно его отменить, а от отмены щётку защищает
                // `@GestureState`.
                .scrollDisabled(model.gesturing || model.markerHeld)
            }
        }
        // Тулбары гасятся ЗДЕСЬ, а не внутри альбомной ветки: модификатор на
        // всём экране переживает смену ветки, и таббар не мигает на повороте.
        .toolbar(fullscreen ? .hidden : .visible, for: .navigationBar)
        .toolbar(fullscreen ? .hidden : .visible, for: .tabBar)
        .statusBarHidden(fullscreen)
        .persistentSystemOverlays(fullscreen ? .hidden : .automatic)
        // Поворот сносит ветку вместе с жестовым слоем, и терминального
        // события от распознавателей может не прийти вовсе: флаги залипнут, а
        // с ними — заблокированная прокрутка списка.
        .onChange(of: fullscreen) { _, _ in model.abortGestures() }
        // Сложили, раскрыли или повернули — экран другой, и просьба «во весь
        // экран» относилась не к нему.
        .onChange(of: pane.shape) { _, _ in
            model.abortGestures()
            expandedIn = nil
            OrientationLock.letGo()
        }
        .onChange(of: key, initial: true) { _, k in
            model.digestGoal = k.goal
            model.digestForecast = k.forecast
            model.reload(items: items, settings: settings)
        }
        // Альбом разрешён РОВНО на этом экране: маску отдаёт делегат
        // приложения, и вне «Истории» она снова портретная — иначе на боку
        // оказывались бы и весы, и настройки, под которые раскладки нет.
        // Пустой истории поворот тоже ни к чему: там показывать нечего.
        .onChange(of: items.isEmpty, initial: true) { _, empty in
            empty ? OrientationLock.relock() : OrientationLock.unlock()
        }
        .onDisappear { OrientationLock.relock() }
    }

    private var periodPicker: some View {
        Picker(L("Period"), selection: periodBinding) {
            // Только те пресеты, что на этой истории означают разное: на
            // трёхдневной «30 дней» и «Всё» — одно и то же окно.
            ForEach(model.timeline.availablePeriods) { p in
                Text(p.title).tag(Optional(p))
            }
        }
        .pickerStyle(.segmented)
    }

    private func enterFullscreen() {
        guard pane.shape == .narrow else {
            expandedIn = pane.shape
            return
        }
        // Замок поворота в Пункте управления держат включённым многие: без
        // явной кнопки альбом был бы им недоступен вовсе.
        OrientationLock.layDown { expandedIn = .narrow }
    }

    private func exitFullscreen() {
        expandedIn = nil
        if landscape { OrientationLock.relock() }
    }

    // MARK: - Раскрытый Duo

    /// График и список видны ОДНОВРЕМЕННО, каждый на своей стороне сгиба, и
    /// прокручивается только список: кривую незачем увозить с глаз ради
    /// вчерашнего измерения.
    @ViewBuilder
    private var unfolded: some View {
        if pane.shape == .wide {
            let height = pane.height - 8 - 12
            FoldColumns(minHeight: height) {
                chartPanel(height: height)
            } trailing: {
                summaryGrid
                measurementsList
            }
            .padding(.top, 8)
        } else {
            let upper = pane.upperHeight - 4
            VStack(spacing: Pane.gutter) {
                chartPanel(height: upper)
                    .padding(.horizontal, Pane.margin)
                VStack(spacing: 0) {
                    summaryRow
                    measurementsList
                }
                .padding(.horizontal, Pane.margin)
            }
            .padding(.top, 4)
        }
    }

    private func chartPanel(height: CGFloat) -> some View {
        VStack(spacing: 12) {
            periodPicker
            HistoryChartCard(model: model,
                             // Вычтены поля панели, переключатель периода и
                             // всё, что карточка занимает помимо полотна.
                             chartHeight: max(160, height - 24 - 32 - 12 - HistoryChartCard.chromeHeight),
                             onToggleFullscreen: enterFullscreen)
        }
        .padding(12)
        .frame(height: height, alignment: .top)
        .card()
    }

    private var summaryTiles: [(caption: String, value: String, color: Color)] {
        let d = model.digest
        return [
            (L("Change"), d.change.map { Fmt.signed($0) } ?? "—",
             d.change.map { palette.delta($0) } ?? palette.fg2),
            (L("Weigh-ins"), "\(d.count)", palette.fg),
            (L("Minimum"), d.lo.map { Fmt.n($0) } ?? "—", palette.fg),
            (L("Maximum"), d.hi.map { Fmt.n($0) } ?? "—", palette.fg),
        ]
    }

    private func summaryTile(_ i: Int) -> some View {
        let t = summaryTiles[i]
        return StatTile(caption: t.caption, value: t.value, color: t.color)
    }

    private var summaryGrid: some View {
        Grid(horizontalSpacing: 11, verticalSpacing: 11) {
            GridRow { summaryTile(0); summaryTile(1) }
            GridRow { summaryTile(2); summaryTile(3) }
        }
    }

    private var summaryRow: some View {
        HStack(spacing: 11) { ForEach(0..<4, id: \.self) { summaryTile($0) } }
    }

    private var measurementsList: some View {
        List { measurementsSection }
            .contentMargins(.top, 4, for: .scrollContent)
            .columnList()
            // Список уходит под нижний край колонки — срез скруглён так же,
            // как у карточки графика рядом, а не обрублен по линейке.
            .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 22, bottomTrailingRadius: 22,
                                              style: .continuous))
    }

    /// Альбом: график во весь экран, без списка, шапки и таббара.
    ///
    /// Модель та же самая, поэтому окно, метка и включённый ряд жира
    /// переживают поворот — человек продолжает смотреть ровно то место, на
    /// которое смотрел до того, как повернул телефон.
    ///
    /// Занимает 100 % стекла (заказ владельца 28.12.2026): строка состояния
    /// скрыта, но колонку под её значки раскрытый Duo всё равно держал пустой.
    private var fullscreenChart: some View {
        FullBleed { edges in
            HistoryChartCard(model: model, screen: edges, onToggleFullscreen: exitFullscreen)
        }
        .background(palette.bg)
    }

    /// Выбранный период. `nil` — окно не совпадает ни с одним пресетом (щипок
    /// или щётка), и тогда не подсвечен ни один сегмент: подсветить наугад
    /// значит соврать ровно там, где щётка говорит правду.
    private var periodBinding: Binding<WeightPeriod?> {
        Binding(get: { model.period },
                set: { if let p = $0 { model.apply(p) } })
    }

    private var emptyState: some View {
        ContentUnavailableView(L("Nothing here yet"),
                               systemImage: "chart.xyaxis.line",
                               description: Text(L("Step on the scale — your first measurement will show up here.")))
            // Набок по центру экрана проходит сгиб — надпись встаёт над ним.
            .frame(height: pane.shape == .tall ? pane.upperHeight : nil)
            .frame(maxHeight: .infinity, alignment: pane.shape == .tall ? .top : .center)
    }

    private var summarySection: some View {
        let d = model.digest
        return Section(L("Period summary")) {
            LabeledContent(L("Change")) {
                // Прочерк, а не «0,00 кг»: в окне без измерений менятьcя нечему.
                Text(d.change.map { L("%@ kg", Fmt.signed($0)) } ?? "—")
                    .foregroundStyle(d.change.map { palette.delta($0) } ?? Color.secondary)
            }
            LabeledContent(L("Minimum"), value: d.lo.map { L("%@ kg", Fmt.n($0)) } ?? "—")
            LabeledContent(L("Maximum"), value: d.hi.map { L("%@ kg", Fmt.n($0)) } ?? "—")
            LabeledContent(L("Weigh-ins"), value: "\(d.count)")
        }
    }

    private var measurementsSection: some View {
        Section {
            ForEach(model.digest.rows) { p in
                Button { open(p) } label: { row(p) }
                    .buttonStyle(.plain)
            }
        } header: {
            Text(L("Measurements"))
        } footer: {
            Text(model.digest.count > 18
                 ? L("Showing the last 18 of %d for the period", model.digest.count)
                 : L("%@ for the period", Ln(model.digest.count, "measurement")))
        }
    }

    private func row(_ p: WeightPoint) -> some View {
        // Дельта из готовой таблицы: прежде на КАЖДУЮ строку шёл линейный поиск
        // по всей истории.
        let d = model.snapshot.deltas[p.id]
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(Fmt.dayLabel(p.date))
                Text(p.fat.map { L("%@ · body fat %@ %%", Fmt.time(p.date), Fmt.n($0, 1)) } ?? Fmt.time(p.date))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Text(Fmt.n(p.kg))
                .monospacedDigit()
            Text(d.map { Fmt.signed($0) } ?? "—")
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(d.map { palette.delta($0) } ?? Color.secondary)
                .frame(minWidth: 58, alignment: .trailing)
        }
        .contentShape(Rectangle())
    }

    /// Строка хранит СНИМОК, а не ссылку на объект хранилища: удалённая запись
    /// иначе доживает до отрисовки. Настоящий объект ищем только по тапу.
    private func open(_ p: WeightPoint) {
        guard let item = items.first(where: { $0.persistentModelID == p.id }) else { return }
        onOpenDay(item)
    }
}
