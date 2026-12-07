# Контекстная помощь в настройках

`SettingsHelpTopic` в `Sources/Homyak/SettingsHelp.swift` содержит 27 тем: заголовок и короткое объяснение. Кнопки привязаны к конкретным подписям или заголовкам во всех четырёх вкладках и редакторе текстового шаблона. Помощь доступна и у выключенного параметра.

`SettingsHelpButton` использует нативные `.helpButton` и transient `NSPopover`: одна подсказка одновременно, закрытие повторным нажатием, Escape, кликом снаружи, сменой вкладки и отсоединением окна. Кнопка имеет отдельные accessibility label/help; при явном закрытии фокус возвращается к ней. Содержимое не меняет настройки и не запускает функции приложения.

Проверки:

```sh
swift build --disable-sandbox --cache-path .build/cache --product HomyakChecks
.build/debug/HomyakChecks --settings-help-checks
```

Проверяются все темы и привязки, accessibility API, отсутствие записи настроек/истории, единственный popover, повторный клик, реальная доставка Escape и смена вкладки. Это не заменяет живую проверку VoiceOver. Дополнительный активный AppKit-прогон через `NSApplication.run` проверил открытие, смену подсказки, Escape, возврат фокуса, штатную очередь событий клика снаружи и отсоединение view; 13 проверок прошли.

Для кадров используется полностью изолированная in-memory fixture без пользовательского буфера, правил, настроек, разрешений или launch agents:

```sh
scripts/render-settings-preview.sh /tmp/homyak-help-light --appearance light --topic typoFix
scripts/render-settings-preview.sh /tmp/homyak-focus-light --appearance light --focus typoFix
```

Режим `--focus` требует реальных `NSApp.isActive`, key window и firstResponder. Host снимает только окно собственной preview.app после проверки PID, bundle path и геометрии, а renderer повторно проверяет фокус. Ошибки и незавершённые кадры не принимаются. Материал popover снимается нативно, без имитации.

Дизайн проверяется синтетическим жюри по skill design-jury; артефакты кругов и исходные кадры сохраняются локально в `research/settings-help-20261207/`. Существующие поля и карточки сохранены в рамках просьбы добавить небольшие подсказки, особенно на вкладке снимков; это не полный редизайн окна.
