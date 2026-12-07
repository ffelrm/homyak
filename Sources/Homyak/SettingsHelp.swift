import AppKit

public enum SettingsHelpTopic: String, CaseIterable, Sendable {
    case modules, brath, recordingPause, localStorage, automaticUpdates
    case screenPermission, inputPermission, accessibilityPermission
    case clipboardShortcut, retention, itemCount, itemSize, historySize, clipboardExclusions, snippets, snippetShortcut
    case screenshotShortcut, videoShortcut, dimming
    case autoSwitch, keepQuotes, typoFix, optionKey, caseShortcut, layoutExclusions, wordRules, ruleSources

    public var title: String { content.0 }
    public var explanation: String { content.1 }
    private var content: (String, String) {
        switch self {
        case .modules: return ("Части Хомяка", "Выключите ненужную часть: её команды и сочетания перестанут работать. Сохранённые данные останутся.")
        case .brath: return ("Brath", "Анимированный персонаж рядом с вырезом экрана. Реагирует на действия Хомяка; для основных функций не нужен.")
        case .recordingPause: return ("Приостановить запись", "Временно не добавлять новые копирования в историю. Уже сохранённые записи остаются доступны.")
        case .localStorage: return ("Хранение истории", "История хранится только на этом Mac. Содержимое записей зашифровано.")
        case .automaticUpdates: return ("Автоматические обновления", "Разрешает проверять и устанавливать обновления. Если выключить, кнопка проверки обновлений тоже станет недоступна.")
        case .screenPermission: return ("Запись экрана", "Нужно для снимков и записи видео. Разрешение выдаётся Хомяку в настройках macOS.")
        case .inputPermission: return ("Мониторинг ввода", "Нужно, чтобы определять набранные клавиши и исправлять раскладку.")
        case .accessibilityPermission: return ("Универсальный доступ", "Нужно для вставки из истории и замены текста при исправлении раскладки.")
        case .clipboardShortcut: return ("Открыть историю буфера", "Открывает историю поверх текущей программы. Нажмите на сочетание и введите новое.")
        case .retention: return ("Срок хранения", "Удалять незакреплённые записи, которыми не пользовались указанное число дней. Закреплённые записи сохраняются.")
        case .itemCount: return ("Количество записей", "При превышении лимита удаляются давно не использованные незакреплённые записи. Закреплённые сохраняются.")
        case .itemSize: return ("Размер одной записи", "Максимальный размер одного копирования. Более крупные данные пропускаются целиком, а не обрезаются. МиБ — единица объёма данных, примерно мегабайт.")
        case .historySize: return ("Размер истории", "Лимит объёма сохранённых записей. При превышении удаляются давно не использованные незакреплённые записи. Размер папки на диске может отличаться.")
        case .clipboardExclusions: return ("Не сохранять копирования", "Копирования из этих программ не попадают в историю. Например, добавьте программу с конфиденциальными данными. Прежние записи останутся.")
        case .snippets: return ("Шаблоны текста", "Сохранённые тексты для повторной вставки, например подпись или типовой ответ. Можно назначить отдельное сочетание клавиш.")
        case .snippetShortcut: return ("Сочетание для шаблона", "Вставляет текст этого шаблона в текущую программу без открытия истории. Можно оставить без сочетания.")
        case .screenshotShortcut: return ("Снимок области", "Открывает выбор области экрана и редактор снимка.")
        case .videoShortcut: return ("Запись видео", "Открывает выбор области экрана для записи видео.")
        case .dimming: return ("Затемнение экрана", "Затемняет область вне выделения при создании снимка или выборе области видео. На сохранённое изображение не влияет.")
        case .autoSwitch: return ("Автопереключение раскладки", "Исправляет слова, набранные не в той раскладке: ghbdtn → привет. Работает между ABC и «Русская — ПК».")
        case .keepQuotes: return ("Не менять кавычки", "Сохраняет прямую двойную кавычку при переводе текста. Если выключить, кавычка и @ переводятся по клавишам вместе с буквами.")
        case .typoFix: return ("Исправлять опечатки", "Исправляет некоторые ошибки в русских словах: получлиось → получилось. Может ошибаться на редких словах; сразу нажмите ⌥, чтобы отменить.")
        case .optionKey: return ("Последнее слово или отмена", "Нажмите и отпустите ⌥ (Option) отдельно: перевести последнее слово в другую раскладку или сразу отменить автоматическое исправление. Если Хомяк не найдёт последнее слово, обработает выделенный текст.")
        case .caseShortcut: return ("Сменить регистр", "Меняет регистр последнего набранного слова; если подходящего слова нет — выделенного текста. Повторное нажатие перебирает варианты.")
        case .layoutExclusions: return ("Не исправлять автоматически", "В этих программах отключены автоматическое переключение и исправление опечаток. Ручные команды продолжают работать.")
        case .wordRules: return ("Слова-исключения", "«Не переключать» оставляет слово как набрано; «Переключать» принудительно меняет его раскладку, например ghbdtn → привет. Ручной ⌥ работает в обоих случаях.")
        case .ruleSources: return ("Источник и счётчик", "«Словарь» — импортированное слово, «Вручную» — ваше правило, «Выучено» — результат повторных ручных исправлений. Счётчик показывает число подтверждений правила.")
        }
    }
}

@MainActor private final class SettingsHelpContent: NSStackView {
    var close: (() -> Void)?
    override var acceptsFirstResponder: Bool { true }
    override func cancelOperation(_ sender: Any?) { close?() }
}

@MainActor public final class SettingsHelpButton: NSButton {
    public let topic: SettingsHelpTopic
    private var popover: NSPopover?
    private static weak var current: SettingsHelpButton?
    public var isHelpShown: Bool { popover?.isShown == true }
    public init(topic: SettingsHelpTopic) {
        self.topic = topic
        super.init(frame: .zero)
        isBordered = false
        imagePosition = .imageOnly
        image = NSImage(systemSymbolName: "questionmark.circle", accessibilityDescription: nil)
        symbolConfiguration = .init(pointSize: 14, weight: .regular)
        contentTintColor = .secondaryLabelColor
        focusRingType = .default
        title = ""
        target = self
        action = #selector(toggleHelp)
        identifier = NSUserInterfaceItemIdentifier("settingsHelp." + topic.rawValue)
        toolTip = "Подробнее: " + topic.title
        setAccessibilityLabel("Справка: " + topic.title)
        setAccessibilityHelp(topic.explanation)
        widthAnchor.constraint(equalToConstant: 22).isActive = true
        heightAnchor.constraint(equalToConstant: 22).isActive = true
    }
    public required init?(coder: NSCoder) { fatalError() }
    public override var acceptsFirstResponder: Bool { true }
    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { closeHelp() }
    }
    public override func cancelOperation(_ sender: Any?) { closeHelp() }
    @objc public func closeHelp() { popover?.performClose(nil) }
    public static func closeAll(in view: NSView) {
        (view as? SettingsHelpButton)?.closeHelp()
        view.subviews.forEach { closeAll(in: $0) }
    }
    @objc private func toggleHelp() {
        if isHelpShown { closeHelp(); return }
        Self.current?.closeHelp()
        let heading = NSTextField(labelWithString: topic.title)
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        let close = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)!, target: self, action: #selector(closeHelp))
        close.isBordered = false
        close.symbolConfiguration = .init(pointSize: 10, weight: .medium)
        close.contentTintColor = .secondaryLabelColor
        close.setAccessibilityLabel("Закрыть подсказку")
        close.toolTip = "Закрыть подсказку"
        close.keyEquivalent = "\u{1b}"
        close.widthAnchor.constraint(equalToConstant: 22).isActive = true
        close.heightAnchor.constraint(equalToConstant: 22).isActive = true
        let titleRow = NSStackView(views: [heading, NSView(), close])
        titleRow.alignment = .centerY
        titleRow.spacing = 8
        let body = NSTextField(wrappingLabelWithString: topic.explanation)
        body.font = .systemFont(ofSize: 13)
        body.textColor = .labelColor
        body.preferredMaxLayoutWidth = 288
        body.setContentCompressionResistancePriority(.required, for: .vertical)
        let content = SettingsHelpContent(views: [titleRow, body])
        content.close = { [weak self] in self?.closeHelp() }
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 6
        content.edgeInsets = NSEdgeInsets(top: 10, left: 16, bottom: 16, right: 16)
        content.widthAnchor.constraint(equalToConstant: 320).isActive = true
        titleRow.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -32).isActive = true
        body.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -32).isActive = true
        let controller = NSViewController()
        controller.view = content
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = controller
        popover.contentSize = content.fittingSize
        self.popover = popover
        Self.current = self
        popover.show(relativeTo: bounds, of: self, preferredEdge: .maxX)
        popover.contentViewController?.view.window?.makeFirstResponder(content)
    }
}
