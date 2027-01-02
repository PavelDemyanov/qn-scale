import SwiftUI
import UIKit

/// Разрешённые ориентации ВСЕГО окна.
///
/// iOS не умеет «повернуть одну вьюху»: маску он спрашивает один раз у делегата
/// приложения и применяет ко всему `UIWindowScene`. Поэтому по умолчанию здесь
/// портрет — ровно как было записано в `Info.plist`, — а расширяет её и
/// возвращает обратно РОВНО ОДИН экран, «История» с графиком.
///
/// Почему не переопределить `supportedInterfaceOrientations` у контроллера:
/// своего `UIViewController` в SwiftUI-приложении нет, хост создаёт
/// `UIHostingController` сам. Пришлось бы заворачивать всё дерево в свой
/// сабкласс хостинга или свизлить — оба варианта хуже одного статического поля,
/// которое читает делегат. Приём взят из EUC Logger, где он уже отработан.
///
/// Зачем при этом ВСЁ РАВНО нужен `requestGeometryUpdate`: маска — только
/// разрешение, а поворачивает экран человек. При включённом в Пункте управления
/// замке поворота устройство не повернётся никогда, и без явной кнопки «во весь
/// экран» альбомный режим был бы недоступен тем, кто держит замок включённым.
/// Обратная сторона того же: без кнопки «свернуть» из альбома было бы не выйти.
///
/// НА ВНУТРЕННЕМ ЭКРАНЕ iPhone Duo ничего из этого не действует: сцена там в
/// режиме «любая ориентация», маску система не спрашивает, а каждый
/// `requestGeometryUpdate` получает отказ (UISceneErrorDomain 101; замерено в
/// EUC Logger). Поэтому экраны там раскладываются по своей геометрии (`Pane`),
/// а «во весь экран» обходится без поворота (`HistoryView.expandedIn`).
///
/// С iOS 27 поворачиваем ТОЛЬКО МАСКОЙ, без `requestGeometryUpdate`. На внешнем
/// экране Duo запрос принимается, но прилипает к сцене навсегда: телефон
/// раскрывали, и приложение больше не поворачивалось до перезапуска — хватало
/// зайти в «Историю» на сложенном. Снять его нечем: раскрытый отказывает и в
/// запросе `.all` (проверено 28.12.2026). А маски системе достаточно: по
/// `setNeedsUpdate…` она сама поворачивает экран в разрешённую сторону.
enum OrientationLock {

    /// Читается делегатом приложения. Только с главного потока — и чтение, и
    /// запись: UIKit спрашивает маску на главном.
    static var mask: UIInterfaceOrientationMask = .portrait

    static let landscapeCapable: UIInterfaceOrientationMask = [.portrait, .landscapeLeft, .landscapeRight]

    /// Сцену НЕ кешируем: после возврата из фона она может быть уже другой.
    private static var scene: UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    }

    /// Самый верхний контроллер: вопрос об ориентации UIKit задаёт именно ему,
    /// и `setNeedsUpdate…` звать надо тоже на нём. Обход `presentedViewController`
    /// обязателен — над «Историей» открываются шторки (день, ручной ввод).
    private static var topViewController: UIViewController? {
        var vc = scene?.keyWindow?.rootViewController
        while let presented = vc?.presentedViewController { vc = presented }
        return vc
    }

    /// Разрешить альбом. Дальше решает человек: повернул телефон — повернулось.
    static func unlock() {
        guard mask != landscapeCapable else { return }
        turned = nil
        mask = landscapeCapable
        topViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        if #available(iOS 27.0, *) { return }
        // Телефон УЖЕ лежит горизонтально: расширить маску мало — система
        // поворачивает по СОБЫТИЮ от акселерометра, а его не будет, пока
        // телефон не шевельнут. Просим поворот сами, в ту сторону, куда он и
        // повёрнут.
        switch UIDevice.current.orientation {
        case .landscapeLeft: rotate(to: .landscapeRight)
        case .landscapeRight: rotate(to: .landscapeLeft)
        default: break
        }
    }

    /// Положить экран на бок по кнопке «во весь экран».
    ///
    /// `refused` — не вышло: кнопка, которая ждёт поворота, иначе осталась бы
    /// мёртвой.
    static func layDown(refused: @escaping () -> Void) {
        unlock()
        guard #available(iOS 27.0, *) else {
            rotate(to: .landscapeRight, refused: refused)
            return
        }
        // Разрешаем только альбом, и система поворачивает сама — даже когда
        // телефон держат стоймя. Повернут его вслед за экраном — разрешаем
        // снова всё, чтобы обратно он вернулся вместе с телефоном.
        //
        // «Стоймя» сразу после «стоймя» — тоже возврат: событие приходит только
        // о перемене, значит, «набок» между ними пропало (однажды так и было, и
        // график остался лежать). А «стоймя» после «плашмя» — не возврат:
        // телефон просто подняли со стола.
        held = UIDevice.current.orientation
        mask = .landscape
        topViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        turned = NotificationCenter.default.addObserver(
            forName: UIDevice.orientationDidChangeNotification, object: nil, queue: .main
        ) { _ in
            let now = UIDevice.current.orientation
            let back = now.isPortrait && held.isPortrait
            held = now
            if now.isLandscape || back { letGo() }
        }
        // Об отказе система не сообщает — смотрим сами, повернулось ли. А если
        // телефон уже лежал на боку, события о повороте не будет: разрешаем
        // всё сразу, иначе график так и лежал бы, когда телефон поставят стоймя.
        //
        // Смотрим не на ориентацию сцены — в половине раскрытого Duo она
        // альбомная, хотя окно осталось стоячим, — а на то же, по чему график
        // узнаёт альбом «История»: компактную высоту.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            guard mask == .landscape, let window = scene?.keyWindow else { return }
            if window.traitCollection.verticalSizeClass != .compact {
                letGo()
                refused()
            } else if UIDevice.current.orientation.isLandscape {
                letGo()
            }
        }
    }

    /// Снять «только альбом», если он ещё стоит (`layDown`): экран сменился,
    /// телефон повернули вслед или поворот не вышел. Портрет не трогаем — его
    /// могли вернуть намеренно, под экран взвешивания.
    static func letGo() {
        guard mask == .landscape else { return }
        unlock()
    }

    /// Как держали телефон при последнем событии (`layDown`).
    private static var held = UIDeviceOrientation.unknown

    /// Ждём, пока телефон повернут вслед за экраном (`layDown`).
    private static var turned: NSObjectProtocol? {
        didSet { if let oldValue { NotificationCenter.default.removeObserver(oldValue) } }
    }

    /// Повернуть принудительно. Работает и при включённом замке поворота: замок
    /// глушит поворот ОТ УСТРОЙСТВА, а этот запрос идёт от приложения.
    ///
    /// Звать только ПОСЛЕ `unlock()`: ориентацию вне текущей маски UIKit
    /// отклоняет молча — классический симптом «кнопка не работает».
    ///
    /// `refused` — система отказала: кнопка, которая ждёт поворота, иначе
    /// осталась бы мёртвой.
    private static func rotate(to orientation: UIInterfaceOrientationMask, refused: (() -> Void)? = nil) {
        guard let scene else {
            refused?()
            return
        }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: orientation)) { _ in
            guard let refused else { return }
            DispatchQueue.main.async { refused() }
        }
    }

    /// Вернуть портрет при уходе с экрана графика.
    ///
    /// До iOS 27 одного сужения маски мало: UIKit перечитывает её только по явному
    /// `setNeedsUpdate…`, а при включённом замке поворота устройство из альбома
    /// само не повернётся уже никогда — приложение осталось бы лежать на боку.
    static func relock() {
        guard mask != .portrait else { return }
        turned = nil
        mask = .portrait
        if #unavailable(iOS 27.0) { rotate(to: .portrait) }
        topViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
    }
}

/// ЕДИНСТВЕННАЯ обязанность делегата — отдавать маску. Инициализацию сюда не
/// класть: весы, «Здоровье» и напоминания живут в своих объектах, а делегат
/// создаётся SwiftUI в неопределённый относительно них момент.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        OrientationLock.mask
    }
}
