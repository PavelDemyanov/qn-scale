import SwiftUI
import SwiftData

@main
struct LibraApp: App {
    /// Делегат нужен ровно за одним: он отдаёт системе разрешённые ориентации
    /// (см. `OrientationLock`). Без него альбомный график включить нечем.
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var settings = AppSettings()
    @State private var scale = ScaleManager()
    @State private var health = HealthStore()
    /// Выбранная вкладка живёт ЗДЕСЬ, выше пересборки дерева по языку:
    /// иначе переключение языка в настройках выбрасывало на первую вкладку.
    @State private var tab: Tab = .weigh

    var body: some Scene {
        WindowGroup {
            RootView(tab: $tab)
                .environment(settings)
                .environment(scale)
                .environment(health)
                .environment(\.palette, settings.palette)
                // Локаль системных элементов (выбор даты, форматы) идёт за
                // языком приложения, а не за языком телефона.
                .environment(\.locale, L10n.locale)
                .preferredColorScheme(settings.theme.colorScheme)
                .tint(settings.palette.blue)
                // Пересборка всего дерева при смене языка: строки берутся
                // функцией `L()`, а не свойством наблюдаемого объекта, и сами
                // по себе SwiftUI перерисовать не заставят.
                .id(settings.language)
        }
        .modelContainer(for: WeighIn.self)
    }
}

/// Подзаголовок навигации появился в iOS 26; на 17–18 просто ничего не добавляем.
struct NavigationSubtitle: ViewModifier {
    let text: String
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), !text.isEmpty {
            content.navigationSubtitle(text)
        } else {
            content
        }
    }
}

enum Tab: String, CaseIterable {
    case weigh, history, settings

    var title: String {
        switch self {
        case .weigh: return L("Weight")
        case .history: return L("History")
        case .settings: return L("Settings")
        }
    }

    var symbol: String {
        switch self {
        case .weigh: return "scalemass"
        case .history: return "chart.xyaxis.line"
        case .settings: return "slider.horizontal.3"
        }
    }
}

struct RootView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(ScaleManager.self) private var scale
    @Environment(HealthStore.self) private var health
    @Environment(\.palette) private var palette
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase

    @Query(sort: \WeighIn.date, order: .forward) private var items: [WeighIn]

    @Binding var tab: Tab
    @State private var sheet: ActiveSheet?
    @State private var showLive = false
    @State private var showOnboarding = false
    @State private var showManualEntry = false
    @State private var selectedDay: WeighIn?

    private enum ActiveSheet: Identifiable {
        case connect, healthImport
        var id: Int { self == .connect ? 0 : 1 }
    }

    /// Замер вкладки. Живёт здесь, чтобы не обнуляться при смене вкладки.
    @State private var tabMeasure = WindowSpace.Measure()
    @State private var keeper = WindowKeeper()

    /// На раскрытом экране заголовок мелкий: высоты там меньше, чем на
    /// телефоне, и крупный отнимал бы её у графиков.
    private func titleMode(_ window: WindowSpace) -> NavigationBarItem.TitleDisplayMode {
        window.isUnfolded ? .inline : .automatic
    }

    /// Высоты шторок — от полной высоты экрана, как в макете (шторка поиска
    /// начинается в 120 пунктах от верха, импорт — в 150, день — в 300).
    private func sheetHeight(_ window: WindowSpace, topInset: CGFloat) -> CGFloat {
        // Внешний и раскрытый книжкой экран Duo низкие: полный отступ сверху
        // отнял бы место у шагов подключения. А на раскрытом и повёрнутом
        // шторка в полный рост стояла бы пустой на две трети.
        let available = window.size.height - (window.size.height < 750 ? 60 : topInset)
        return max(320, window.isUnfolded ? min(600, available) : available)
    }

    var body: some View {
        // Окно читается прямо при раскладке и дальше передаётся значением —
        // запоминать его нельзя, см. `WindowSpace`.
        let background = scenePhase == .background
        return GeometryReader { proxy in
            content(keeper.settle(proxy.window(fold: proxy.fold), background: background))
        }
        .ignoresSafeArea(.keyboard)
    }

    private func content(_ window: WindowSpace) -> some View {
        // Панель вкладок — системная: на iOS 26 она сама рисуется «жидким стеклом»
        // и сама отводит место содержимому. Содержимое неактивной вкладки НЕ строится
        // (заглушка обязана быть непустой, иначе SwiftUI убирает кнопку вкладки).
        TabView(selection: $tab) {
            Group { if tab == .weigh { weighTab(window) } else { Color.clear } }
                .tabItem { Label(Tab.weigh.title, systemImage: Tab.weigh.symbol) }
                .tag(Tab.weigh)

            Group { if tab == .history { historyTab(window) } else { Color.clear } }
                .tabItem { Label(Tab.history.title, systemImage: Tab.history.symbol) }
                .tag(Tab.history)

            Group { if tab == .settings { settingsTab(window) } else { Color.clear } }
                .tabItem { Label(Tab.settings.title, systemImage: Tab.settings.symbol) }
                .tag(Tab.settings)
        }
        .ignoresSafeArea(.keyboard)
        .environment(\.pane, window.pane(measured: tabMeasure))
        .environment(\.fold, Fold(x: window.foldX, y: window.foldY))
        .onAppear(perform: configure)
        // Пока приложение открыто, оно всё время слушает эфир: наступили на весы —
        // экран взвешивания открывается сам, нажимать ничего не нужно.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { scale.startSearching() } else { scale.stop() }
        }
        .onChange(of: scale.liveWeightKg) { old, new in
            if old == nil, new != nil, sheet == nil, selectedDay == nil,
               !showOnboarding, !showManualEntry {
                // Экран взвешивания рисуется только в портрет, а приложение
                // всё время слушает эфир: наступить на весы могут и тогда,
                // когда график развёрнут на бок. Возвращаем портрет ДО показа,
                // иначе результат откроется лёжа.
                OrientationLock.relock()
                showLive = true
            }
        }
        .fullScreenCover(isPresented: $showLive) {
            LiveWeighView(items: items) {
                showLive = false
                // Не `startSearching()`: он начинает НОВЫЙ сеанс, а весы ещё
                // передают старый — и экран открывался повторно. К поиску
                // приложение вернётся само, когда весы заснут и отключатся.
                scale.dismissLiveResult()
            }
            .environment(\.fold, Fold(x: window.foldX, y: window.foldY))
        }
        .fullScreenCover(isPresented: $showOnboarding) {
            // Шторку поиска онбординг показывает сам: два модальных экрана с одного
            // контроллера UIKit не показывает, и запрос молча терялся.
            OnboardingView(sheetHeight: sheetHeight(window, topInset: 120),
                           onFinish: { showOnboarding = false })
                .environment(\.fold, Fold(x: window.foldX, y: window.foldY))
        }
        .sheet(isPresented: $showManualEntry) {
            ManualWeightSheet(lastWeight: items.last?.weightKg) { weight, date in
                addManual(weight: weight, date: date)
            }
        }
        .sheet(item: $sheet) { which in
            switch which {
            case .connect:
                ConnectSheet()
                    .presentationDetents([.height(sheetHeight(window, topInset: 120))])
                    .presentationCornerRadius(22)
            case .healthImport:
                HealthImportSheet(items: items)
                    .presentationDetents([.height(sheetHeight(window, topInset: 150))])
                    .presentationCornerRadius(22)
            }
        }
        .sheet(item: $selectedDay) { item in
            DaySheet(item: item, delta: delta(for: item)) { delete(item) }
                // Не `.medium`: на половине экрана «Удалить измерение» уходило
                // за нижний край, и кнопку было видно только прокруткой. Доли
                // экрана мало и на низком Duo — поэтому не ниже содержимого.
                .presentationDetents([.height(min(window.size.height - 40,
                                                   max(560, window.size.height * 0.62))),
                                      .large])
                .presentationDragIndicator(.visible)
        }
    }

    // MARK: - Вкладки

    private func weighTab(_ window: WindowSpace) -> some View {
        NavigationStack {
            ScrollView {
                MainView(items: items,
                         onManualAdd: { showManualEntry = true },
                         onGoal: { tab = .settings },
                         onOpenHistory: { tab = .history },
                         onOpenDay: { selectedDay = $0 },
                         onLoadSample: loadSample,
                         onRemoveSample: removeSample,
                         onImportHealth: { sheet = .healthImport })
            }
            .background(palette.bg)
            .readsFrame(into: $tabMeasure, window: window)
            .steadyBar(cover: window.isCover)
            .navigationTitle(L("Weight"))
            .navigationBarTitleDisplayMode(titleMode(window))
            // Дата последнего взвешивания — системным подзаголовком под крупным
            // заголовком (iOS 26), а не своей строкой рядом с ним.
            .modifier(NavigationSubtitle(text: lastWeighInLabel))
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button(L("Add weight manually"), systemImage: "plus") {
                        showManualEntry = true
                    }
                }
            }
        }
    }

    private func historyTab(_ window: WindowSpace) -> some View {
        NavigationStack {
            HistoryView(items: items, onOpenDay: { selectedDay = $0 },
                        onManualAdd: { showManualEntry = true },
                        onLoadSample: loadSample,
                        onImportHealth: { sheet = .healthImport })
                .readsFrame(into: $tabMeasure, window: window)
                .steadyBar(cover: window.isCover)
                .navigationTitle(L("History"))
                .navigationBarTitleDisplayMode(titleMode(window))
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button(L("Add weight manually"), systemImage: "plus") {
                            showManualEntry = true
                        }
                    }
                }
        }
    }

    private func settingsTab(_ window: WindowSpace) -> some View {
        NavigationStack {
            SettingsView(items: items,
                         onSearchScale: { sheet = .connect },
                         onImportHealth: { sheet = .healthImport },
                         onRestartOnboarding: { showOnboarding = true },
                         onLoadSample: loadSample,
                         onRemoveSample: removeSample)
                .readsFrame(into: $tabMeasure, window: window)
                .steadyBar(cover: window.isCover)
                .navigationBarTitleDisplayMode(titleMode(window))
        }
    }

    private var lastWeighInLabel: String {
        guard let last = items.last else { return "" }
        return Fmt.dayLabel(last.date) + ", " + Fmt.time(last.date)
    }

    // MARK: - Данные

    private func configure() {
        scale.knownScaleID = settings.knownScaleID
        scale.onScaleRemembered = { id, mac in
            settings.knownScaleID = id
            if let mac { settings.knownScaleMAC = mac }
        }
        scale.onStableReading = { reading in save(reading) }
        if !settings.onboardingDone { showOnboarding = true }
    }

    private func save(_ reading: QNProtocol.Reading) {
        // Весы повторяют финальный кадр — не плодим одинаковые записи.
        if let last = items.last,
           abs(last.weightKg - reading.weightKg) < 0.01,
           Date().timeIntervalSince(last.date) < 120 {
            return
        }
        let weighIn = WeighIn(weightKg: reading.weightKg,
                              impedance1: reading.impedance1,
                              impedance2: reading.impedance2)
        context.insert(weighIn)
        try? context.save()

        Reminders.cancelToday()
        let enabled = settings.healthEnabled
        let profile = settings.profile
        Task { await health.save(weighIn: weighIn, profile: profile, enabled: enabled) }
    }

    private func addManual(weight: Double, date: Date) {
        let weighIn = WeighIn(date: date, weightKg: weight, impedance1: 0, impedance2: 0)
        context.insert(weighIn)
        try? context.save()
        Reminders.cancelToday()
        let enabled = settings.healthEnabled
        let profile = settings.profile
        Task { await health.save(weighIn: weighIn, profile: profile, enabled: enabled) }
    }

    /// Пример истории — обычное действие пользователя, доступное в любой
    /// сборке: без него человек без весов видит пустое приложение.
    private func loadSample() {
        guard !items.contains(where: { $0.isSample }) else { return }
        SampleHistory.insert(into: context)
    }

    private func removeSample() {
        SampleHistory.remove(from: context, items: items)
    }

    private func delete(_ item: WeighIn) {
        context.delete(item)
        try? context.save()
    }

    private func delta(for item: WeighIn) -> Double? {
        guard let idx = items.firstIndex(where: { $0.id == item.id }), idx > 0 else { return nil }
        return item.weightKg - items[idx - 1].weightKg
    }
}
