# Выпуск

Выпуск — архив `Hamster.zip` и подписанная запись о нём в `appcast.xml` на странице [Releases](https://github.com/ffelrm/homyak/releases). Команда установки из README качает `releases/latest/download/Hamster.zip`, то есть всегда последний выпуск. Если имя архива меняется, `install.sh` сначала учится брать оба имени: новое, а при 404 — прежнее (сейчас `Hamster.zip`, затем `Homyak.zip`), берёт из архива приложение с любым из двух имён и ставит его как `Hamster.app`. Такой `main` уходит на GitHub раньше выпуска с новым архивом: команда установки работает и до публикации, и после. В обратном порядке в промежутке она получает 404.

Подпись идёт на Mac владельца: сертификат не покидает его связку ключей, в GitHub не хранятся никакие секреты. Общий лексикон отпечатков `Contents/Resources/layout-lexicon-shared.txt` обязателен в каждой сборке и входит в точный список файлов выпуска. В любой выпуск не попадает личный словарь сокращений `local/layout-seed.txt` и лексикон `local/layout-lexicon.txt`: сценарий выпуска останавливается, если в сборке есть любой файл, кроме программы, `Info.plist`, общего лексикона, plist агента, локализаций имени, подписи, бандла HomyakUpdater с пустой лентой отмены и точного списка файлов Sparkle 2.10.1 из `scripts/sparkle-files.json`. Любой лишний файл ресурсов, включая `Contents/Resources/layout-lexicon-personal.txt`, и лишний файл внутри фреймворка также останавливают выпуск.

## Ключ обновлений — один раз

После `swift package resolve` владелец один раз запускает:

```bash
.build/artifacts/sparkle/Sparkle/bin/generate_keys
.build/artifacts/sparkle/Sparkle/bin/generate_keys -p > Resources/sparkle-public-ed-key.txt
```

`generate_keys` создаёт закрытый ключ EdDSA в связке ключей владельца; его не добавляют в репозиторий. Публичный ключ в `Resources/sparkle-public-ed-key.txt` добавляют в git. Сборка переносит его в `SUPublicEDKey` и останавливается, если файл отсутствует или ключ неверного размера. Без закрытого ключа выпуск невозможен. Сделайте защищённую резервную копию закрытого ключа средствами `generate_keys -x`; потеря ключа лишит установленные копии возможности принимать следующие обновления. Не меняйте ключ между выпусками без процедуры ротации Sparkle.

Настоящий выпуск использует `sign_update` со связкой ключей. Переменные `HOMYAK_SPARKLE_PUBLIC_KEY_FILE` и `HOMYAK_SPARKLE_KEY_FILE` запрещены вне `--dry-run`, даже если заданы пустыми. Перед упаковкой сценарий сверяет `SUPublicEDKey` приложения и рабочий файл ключа с `Resources/sparkle-public-ed-key.txt` из `HEAD`. Подпись архива дополнительно проверяется этим публичным ключом; несовпадение останавливает выпуск.

Для локальной проверки без связки ключей:

```bash
swift scripts/update-crypto.swift generate-test-key local/sparkle-test
HOMYAK_SPARKLE_PUBLIC_KEY_FILE="$PWD/local/sparkle-test/public-key.txt" \
HOMYAK_SPARKLE_KEY_FILE="$PWD/local/sparkle-test/private-key.txt" scripts/release.sh --dry-run
```

Одноразовые ключи находятся в игнорируемом `local/`; такую сборку не публикуют. `HOMYAK_SPARKLE_PUBLIC_KEY_FILE` нужен только для проверки — настоящие выпуски используют канонический публичный ключ.

## Бета: своя подпись

```bash
scripts/release.sh --local
gh release create v<версия> build/release/Hamster.zip build/release/appcast.xml --title "Хомяк <версия>, бета без подписи Apple" --notes-file <заметки>
```

Сборку подписывает сертификат «Homyak Local Signing» из связки ключей этого Mac; если его нет, используется существующий «Pult Local Signing», чтобы сохранить разрешения. Основной Хомяк всегда сохраняет hardened runtime и library validation. Только HomyakUpdater получает `com.apple.security.cs.disable-library-validation` при подписи без Team ID. Team ID определяется по фактически подписанному фреймворку; для Developer ID исключение отсутствует. Помощник без песочницы не получает разрешения Хомяка и не линкует модули истории. Основной процесс остаётся в песочнице без сети. Сценарий выпуска проверяет эти права, ссылки бинарей и список запрещённых API помощника.

Осознанные ограничения беты:
- поставить без предупреждения можно только командой из README; скачанный браузером архив macOS не запустит, пока человек не нажмёт «Всё равно открыть» в «Конфиденциальности и безопасности»;
- после каждого обновления macOS один раз спрашивает пароль к связке ключей для истории;
- выпускать бету можно только с Mac, где лежит сертификат: с новым сертификатом людям придётся заново выдать разрешения.

## С подписью Apple

Сборку подписывает сертификат Apple «Developer ID Application», затем её проверяет Apple (нотаризация). После этого macOS открывает Хомяка без предупреждений, как бы его ни скачали.

Один раз:

1. Участие в [Apple Developer Program](https://developer.apple.com/programs/enroll/) на имя владельца репозитория.
2. Сертификат «Developer ID Application» в связке ключей этого Mac: [developer.apple.com → Certificates → +](https://developer.apple.com/account/resources/certificates/add), тип Developer ID Application, файл запроса — из «Связки ключей» («Ассистент сертификации» → «Запросить сертификат у бюро сертификации» → «Сохранить на диске»). Скачанный сертификат открыть двойным щелчком.
3. Пароль приложения на [account.apple.com](https://account.apple.com) → «Вход и безопасность» → «Пароли приложений», затем один раз в Терминале:

   ```bash
   xcrun notarytool store-credentials homyak-notary --apple-id <Apple ID> --team-id <Team ID>
   ```

   Команда спросит пароль приложения и сохранит его в связке ключей. Team ID — на [developer.apple.com/account](https://developer.apple.com/account) в разделе Membership.

Каждый выпуск:

```bash
scripts/release.sh
gh release create v<версия> build/release/Hamster.zip build/release/appcast.xml --title "Хомяк <версия>" --notes-file <заметки>
```

Первая установка выпуска с подписью Apple поверх беты один раз попросит заново выдать разрешения: сертификат другой.

## Перед любым выпуском

- Поднять `CFBundleShortVersionString` и целочисленный `CFBundleVersion` в `Resources/Info.plist`, добавить заметки `docs/releases/<версия>.md` (или указать `HOMYAK_RELEASE_NOTES_FILE`) и запись версии в начало `Resources/whats-new.txt`, закоммитить. Запись в `whats-new.txt` — для окна «Что нового»: строка «<версия> <ГГГГ-ММ-ДД>», под ней по строке на изменение, без внутренних подробностей; проверки сверяют её версию с `Info.plist`. Сценарий получает последний выпуск с GitHub через `gh api`, читает `Info.plist` по его тегу и требует строго большего номера сборки. Недоступность GitHub останавливает выпуск.
- Запустить `scripts/release.sh --local` для беты или `scripts/release.sh` для Apple. Сценарий собирает без личного словаря, проверяет список файлов и вложенные подписи, при необходимости нотариализует, подписывает итоговый архив и создаёт `appcast.xml` с номером сборки, версией, размером, EdDSA-подписью и заметками.
- Выполнить напечатанную команду `gh release create` с обоими файлами. Лента всегда доступна по `releases/latest/download/appcast.xml`, а её архив — по `releases/download/v<версия>/Hamster.zip`.
- `scripts/release.sh --dry-run` собирает то же своей подписью без проверок дерева и тега, чтобы посмотреть, что попадёт в архив.

## Осознанные ограничения

- Сборка только для Apple Silicon.
- Версии 0.1.0 и 0.2.0 не содержат автообновления: их пользователи один раз ставят 0.3.0 командой установки. Следующие версии приходят автоматически.
- Переход A → B, отказ неверной подписи и отмену во время подготовки следует проверить на машине владельца перед публикацией. Локальные проверки политики и криптографии не заменяют этот прогон. Инструкции: [локальная проверка](update-local-check.md).
- `HOMYAK_FEED_URL` запрещён в любом режиме release.sh; это только переключатель локальной проверки build.sh.
- Идентификатор `local.pult` не меняется: от него зависит папка песочницы, и смена стёрла бы у текущих пользователей историю и настройки.

В бандл также входит Contents/Library/LaunchAgents/local.pult.agent.plist. check-files проверяет его наличие, check-security — точное содержимое и отсутствие HOMYAKLocalUpdateTesting. Перед выпуском выполните установочный путь в modal run loop по [локальной инструкции](update-local-check.md), затем отдельно проверьте регистрацию агента, повторный вход, падение и успешный выход на установленной копии. Версию меняет ответственный за выпуск.

## Видимое имя и совместимость

Программа называется «Хомяк», по-английски — Hamster. Сборки и архивы называются
`Hamster.app` и `Hamster.zip`, помощник — `HomyakUpdater.app`; модули, типы и таргеты SwiftPM
используют `Homyak`. Репозиторий и лента находятся в `ffelrm/homyak`.
Идентификаторы `local.pult`, `local.pult.updater` и `local.pult.agent`, а также
исполняемый файл основного приложения `Contents/MacOS/Pult` сохраняются.
Служба Keychain `local.pult`, учётная запись `history-key`, база
`Application Support/Pult/clipboard.sqlite`, ключи настроек и каналы уведомлений
не переименовываются. Запись ключа истории получает подпись «Хомяк»; поиск ключа
продолжает использовать службу и учётную запись.

Оба бандла содержат нелокализованные `CFBundleDisplayName` и `CFBundleName` со значением
`Hamster`, совпадающим с именем файла `Hamster.app`, `LSHasLocalizedDisplayName` и локализации:
`ru.lproj/InfoPlist.strings` — «Хомяк», `en.lproj/InfoPlist.strings` — «Hamster». Язык по умолчанию — `ru`.
Механизм описан в документации Apple:
[Display Names](https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPFileSystem/Articles/DisplayNames.html),
[локализация Info.plist](https://developer.apple.com/library/archive/documentation/General/Reference/InfoPlistKeyReference/Articles/AboutInformationPropertyListFiles.html).
Finder и Spotlight показывают локализованное имя, только если имя файла совпадает
с нелокализованным `CFBundleDisplayName`; поэтому файл называется `Hamster.app`. 08.12.2026
поиск по «хомяк» не находил установленную `Pult.app`: Spotlight видел её как «Pult.app».
Команда установки ставит `Hamster.app`, а прежние `Pult.app` и `Homyak.app` с
идентификатором `local.pult` в той же папке удаляет, чтобы на Маке не было двух копий:
с двумя копиями macOS один раз заблокировала запуск агента входа (Launch Constraint
Violation). Чужую `Hamster.app` (другой идентификатор, без `Info.plist`, файл или ссылка)
установка не трогает и останавливается, не завершая работающего Хомяка. Автообновление заменяет приложение на месте и имя файла не меняет: у
установок до 0.3.14 файл остаётся `Pult.app` или `Homyak.app`, пока их не обновят
командой установки, — осознанно, чтобы не переименовывать работающую программу.
Сборка и выпуск кладут приложение в `build/app.noindex/`: Spotlight не индексирует
папки с суффиксом `.noindex`, и копия из папки проекта не появляется в поиске рядом с
установленной. 08.12.2026 по «homyak» нашлась старая сборка 0.3.11 из `build/` вместо
установленной; метка `.metadata_never_index` в папке сборки поиск не отключила.
Sparkle находит установленное приложение по идентификатору бандла. Значение в
plist само по себе не подтверждает отображение в Finder, Spotlight и
«Объектах входа»; это проверяет ответственный за выпуск на установленной копии.

После сборки проверить:

```bash
python3 scripts/check_display_names.py build/app.noindex/Hamster.app
defaults read "$PWD/build/app.noindex/Hamster.app/Contents/Info.plist"
mdls -name kMDItemDisplayName -name kMDItemAlternateNames ~/Applications/Hamster.app
```

Проверка строк просматривает строковые литералы производственных Swift-файлов
и ресурсы. Исключения перечислены в `scripts/check_display_names.py`: внутренние
строки `local.pult*`, путь базы и импорта, очередь Brath, путь к основному
исполняемому файлу, файл блокировки процесса, путь plist агента и имя службы
`gui/<uid>/local.pult.agent`. В plist агента исключены только `Label` и
`BundleProgram`, причём их значения проверяются на точное совпадение.
Тестовые фикстуры `HomyakChecks` также сохраняют строки совместимости, но
используют новые пути сборки и помощника. Сборка запускает проверку имён
автоматически; список допустимых файлов выпуска учитывает обе локализации.
