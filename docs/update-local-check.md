# Локальная проверка обновления

Этот прогон выполняет владелец вне песочницы инструмента. Закройте установленного Хомяка перед запуском тестовой копии: обе используют идентификатор local.pult. Контейнер и связку ключей не удаляйте. Прогон проверяет загрузку помощника через LaunchServices, отсутствие окон Sparkle и переход между бандлами; HomyakChecks этого не заменяет.

В корне рабочего дерева подготовьте ключи и обе сборки. Настоящий публичный ключ в Resources не изменяется. Каталог local игнорируется git. При повторении используйте свежий каталог или сохраните прежние одноразовые ключи.

```bash
export PATH="/Library/Developer/CommandLineTools/usr/bin:$PATH"
export CLANG_MODULE_CACHE_PATH="$PWD/.build/module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/module-cache"
if [ -z "${HOMYAK_SIGN_IDENTITY:-}" ]; then
  if security find-identity -p codesigning | grep -q '"Homyak Local Signing"'; then
    export HOMYAK_SIGN_IDENTITY="Homyak Local Signing"
  elif security find-identity -p codesigning | grep -q '"Pult Local Signing"'; then
    export HOMYAK_SIGN_IDENTITY="Pult Local Signing"
  else
    export HOMYAK_SIGN_IDENTITY=-
  fi
fi
mkdir -p local/update-live/www local/update-live/A local/update-live/B
swift -sdk /Library/Developer/CommandLineTools/SDKs/MacOSX.sdk -target arm64-apple-macosx15.0 scripts/update-crypto.swift generate-test-key local/update-live/key
export HOMYAK_SPARKLE_PUBLIC_KEY_FILE="$PWD/local/update-live/key/public-key.txt"
export HOMYAK_FEED_URL="http://127.0.0.1:8765/appcast.xml"
HOMYAK_APP="$PWD/local/update-live/A/Homyak.app" HOMYAK_WITH_SEED=0 scripts/build.sh
HOMYAK_APP="$PWD/local/update-live/B/Homyak.app" HOMYAK_WITH_SEED=0 scripts/build.sh
/usr/libexec/PlistBuddy -c 'Set :CFBundleVersion 5' local/update-live/B/Homyak.app/Contents/Info.plist
/usr/libexec/PlistBuddy -c 'Set :CFBundleShortVersionString 0.3.2' local/update-live/B/Homyak.app/Contents/Info.plist
codesign --force --options runtime --entitlements Resources/Homyak.entitlements --sign "$HOMYAK_SIGN_IDENTITY" local/update-live/B/Homyak.app
codesign --verify --deep --strict local/update-live/B/Homyak.app
ditto -c -k --norsrc --keepParent local/update-live/B/Homyak.app local/update-live/www/Homyak.zip
SIGNATURE="$(.build/artifacts/sparkle/Sparkle/bin/sign_update --ed-key-file local/update-live/key/private-key.txt -p local/update-live/www/Homyak.zip)"
python3 scripts/release_support.py appcast local/update-live/B/Homyak.app/Contents/Info.plist local/update-live/www/Homyak.zip "$SIGNATURE" docs/releases/0.3.0.md local/update-live/www/appcast.xml
python3 - <<'PY'
from pathlib import Path
import xml.etree.ElementTree as ET
p = Path('local/update-live/www/appcast.xml')
tree = ET.parse(p)
tree.find('./channel/item/enclosure').set('url', 'http://127.0.0.1:8765/Homyak.zip')
tree.write(p, encoding='utf-8', xml_declaration=True)
Path('local/update-live/good-appcast.xml').write_bytes(p.read_bytes())
tree.find('./channel/item/enclosure').set('{http://www.andymatuschak.org/xml-namespaces/sparkle}edSignature', 'A' * 86 + '==')
tree.write(p, encoding='utf-8', xml_declaration=True)
PY
```

Команды выбирают Homyak Local Signing, затем прежний Pult Local Signing, а при отсутствии обоих используют ad-hoc подпись. Явно заданный `HOMYAK_SIGN_IDENTITY` сохраняется для обеих сборок и повторной подписи. Настоящий ключ Resources не меняется. Не публикуйте тестовые сборки.

## Прогон без кликов

У владельца обычно работает установленный Хомяк. Прораб закрывает его на время прогона и дожидается завершения его помощника. Не запускайте установленную и тестовую копии одновременно: у них общий identifier, контейнер и настройки. Убедитесь заранее, что автообновление включено; если оно выключено, отсутствие помощника означает, что прогон пока невозможен. Контейнер и Keychain не удаляйте. Все команды этого раздела выполняет прораб вне песочницы инструмента; исполнителю запрещено управлять приложениями.

В отдельном терминале оставьте сервер работающим:

```bash
python3 -m http.server 8765 --bind 127.0.0.1 --directory local/update-live/www
```

Запустите A без активации окон:

```bash
open -g "$PWD/local/update-live/A/Homyak.app"
```

После запуска именно A помощник должен остаться жив: в журнале появятся `Waiting for update handshake` и `started`. Запускать помощника вручную на этом шаге нельзя: это скрыло бы сбой запуска из песочницы. Если рукопожатия нет, через 10 секунд ожидаются `Update handshake timed out` и `stopped`.

Получите PID именно A для обычного AppleEvent quit. Повторяйте эту команду после каждого запуска A; она отказывает при отсутствии или неоднозначности процесса. UUID помощника больше не передаётся в аргументах: скрипт канала ниже получает его из hello.

```bash
HOMYAK_PID="$(python3 - <<'PY'
from pathlib import Path
import subprocess
app = Path('local/update-live/A/Homyak.app').resolve()
rows = subprocess.check_output(['/bin/ps', '-axo', 'pid=,command='], text=True).splitlines()
def matches(binary):
    found = []
    for row in rows:
        fields = row.strip().split(None, 1)
        if len(fields) == 2 and (fields[1] == str(binary) or fields[1].startswith(str(binary) + ' ')):
            found.append(fields)
    if len(found) != 1:
        raise SystemExit('Ожидался один процесс: ' + str(binary))
    return found[0]
pid, _ = matches(app / 'Contents/MacOS/Pult')
print(pid)
PY
)"
```

Следующая одна команда создаёт и запускает Swift-скрипт канала. Имя и формат соответствуют UpdateMessage.swift: `local.pult.updater.command`, object `UUID:check` или `UUID:install`, userInfo отсутствует. Скрипт принимает первый hello, запоминает его UUID, отправляет команду и слушает только этот сеанс до 90 секунд. Помощник повторяет hello каждые 5 секунд и после рукопожатия. До подтверждения команды скрипт повторяет её по hello, поэтому раннее сообщение до start не теряется. Скрипт не посылает start/cancel и не подменяет рукопожатие Хомяка. В прогоне должен работать ровно один помощник. Последующие вызовы используют сохранённый скрипт. Сейчас лента содержит неверную подпись, поэтому ожидается error, а номер A остаётся 4:

```bash
cat > local/update-live/channel.swift <<'SWIFT' && swift -sdk /Library/Developer/CommandLineTools/SDKs/MacOSX.sdk -target arm64-apple-macosx15.0 local/update-live/channel.swift check error
import Foundation
import Darwin
let args = CommandLine.arguments
guard args.count == 3, ["check", "install"].contains(args[1]),
      ["error", "ready", "installationRequested"].contains(args[2]) else { exit(2) }
let expected = args[2]
let center = DistributedNotificationCenter.default()
var session: UUID?
var acknowledged = false
let observer = center.addObserver(forName: Notification.Name("local.pult.updater.state"), object: nil, queue: .main) { note in
    guard note.userInfo == nil, let value = note.object as? String else { return }
    if value.count == 42, let hello = UUID(uuidString: String(value.prefix(36))), value == hello.uuidString + ":hello" {
        if session == nil { session = hello; print("session=" + hello.uuidString); fflush(stdout) }
        if session == hello && !acknowledged {
            center.postNotificationName(Notification.Name("local.pult.updater.command"), object: hello.uuidString + ":" + args[1], userInfo: nil, deliverImmediately: true)
        }
        return
    }
    guard let session, value.hasPrefix(session.uuidString + ":") else { return }
    let state = String(value.dropFirst(37))
    if state == "checking" || state == "installationRequested" { acknowledged = true }
    if state != "alive" { print(state); fflush(stdout) }
    if state == expected { exit(0) }
    if ["error", "permissionRequired", "installationFailed", "cancellationFailed"].contains(state) { exit(1) }
}
RunLoop.main.run(until: Date().addingTimeInterval(90))
center.removeObserver(observer)
fputs("Timed out waiting for hello or result\n", stderr)
exit(1)
SWIFT
```

Сверьте журнал: error должен соответствовать отказу подписи, а не HTTP/сетевой ошибке. Проверяйте версию напрямую с диска:

```bash
/usr/bin/log show --last 10m --style compact --predicate 'subsystem == "local.pult.updater" OR subsystem == "org.sparkle-project.Sparkle" OR process == "HomyakUpdater" OR process == "Autoupdate"'
/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' local/update-live/A/Homyak.app/Contents/Info.plist
```

Восстановите правильную ленту, запросите проверку и дождитесь ready:

```bash
cp local/update-live/good-appcast.xml local/update-live/www/appcast.xml
swift -sdk /Library/Developer/CommandLineTools/SDKs/MacOSX.sdk -target arm64-apple-macosx15.0 local/update-live/channel.swift check ready
```

После ready отправьте обычный quit A по AppleEvent, адресованный PID. Это не команда quit помощнику. Скрипт ограничивает ожидание ответа 20 секундами. Он не вызывает меню и не делает кликов:

```bash
swift -sdk /Library/Developer/CommandLineTools/SDKs/MacOSX.sdk -target arm64-apple-macosx15.0 - "$HOMYAK_PID" <<'SWIFT'
import AppKit
import Carbon
import Darwin
guard CommandLine.arguments.count == 2, let pid = Int32(CommandLine.arguments[1]) else { exit(2) }
let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEQuitApplication), targetDescriptor: NSAppleEventDescriptor(processIdentifier: pid), returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
do { _ = try event.sendEvent(options: [.waitForReply], timeout: 20) }
catch { fputs("Quit failed: \(error)\n", stderr); exit(1) }
SWIFT
```

Хомяк должен дождаться истории и начатого экспорта (не более 10 секунд), завершиться и остаться закрытым. Sparkle ставит B при выходе. Дождитесь номера 5 (не более 90 секунд) и ухода старого помощника:

```bash
python3 - <<'PY'
from pathlib import Path
import plistlib
import subprocess
import time
app = Path('local/update-live/A/Homyak.app').resolve()
p = app / 'Contents/Info.plist'
binaries = [app / 'Contents/MacOS/Pult', app / 'Contents/Helpers/HomyakUpdater.app/Contents/MacOS/HomyakUpdater']
for attempt in range(90):
    rows = subprocess.check_output(['/bin/ps', '-axo', 'command='], text=True).splitlines()
    running = any(row == str(binary) or row.startswith(str(binary) + ' ') for row in rows for binary in binaries)
    try:
        if plistlib.loads(p.read_bytes())['CFBundleVersion'] == '5' and not running:
            print('PASS: version 5 installed; A and its helper are stopped')
            break
    except (OSError, ValueError):
        pass
    time.sleep(1)
else:
    raise SystemExit('FAIL: version 5 not installed or A/helper still running')
PY
ps -axo pid,ppid,command | /usr/bin/grep -E '[P]ultUpdater|[H]omyakUpdater'
```

Для проверки именно обычного quit не оставляйте Хомяка в простое на две минуты перед отправкой AppleEvent. Если A уже автоматически завершилась и перезапустилась до команды, это другой сценарий; восстановите A и повторите. Команда install нужна отдельно для проверки установочного запроса: после ready выполните следующую команду. Если простой меньше 120 секунд или открыто любое окно, Хомяк должен остаться жив. Если условия выполнены, он ждёт HistoryShutdown, устанавливает B и запускается заново:

```bash
swift -sdk /Library/Developer/CommandLineTools/SDKs/MacOSX.sdk -target arm64-apple-macosx15.0 local/update-live/channel.swift install installationRequested
```

## Отказ финальной замены без кликов

После закрытия тестового Хомяка и ухода помощника восстановите A командой сборки выше (номер снова 4). Оставьте правильную ленту, запустите A, заново получите PID и выполните `check ready`. Только после ready запретите запись в родительский каталог, затем выполните обычный AppleEvent quit командой выше:

```bash
chmod a-w local/update-live/A
```

Ожидается отказ финальной замены в журнале, версия остаётся 4, запрос пароля не появляется. При обычном quit Хомяк остаётся закрытым; ошибка сохраняется помощником и при следующем запуске передаётся состоянием installationFailed для строки настроек. Для проверки автоматического восстановления вместо AppleEvent отправьте `install installationRequested` после 120 секунд простоя: при отказе замены помощник запускает прежнего Хомяка с `--update-failed` и выходит. Новая копия не должна оставлять двух помощников. Сверьте номер, журнал и процессы, затем обязательно верните права:

```bash
/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' local/update-live/A/Homyak.app/Contents/Info.plist
/usr/bin/log show --last 10m --style compact --predicate 'subsystem == "local.pult.updater" OR subsystem == "org.sparkle-project.Sparkle" OR process == "HomyakUpdater" OR process == "Autoupdate"'
ps -axo pid,ppid,command | /usr/bin/grep -E '[P]ultUpdater|[H]omyakUpdater'
chmod u+w local/update-live/A
```

Если замена вопреки chmod удалась, отказ не проверен: нужен реально запрещённый для записи каталог или отказ App Management. Если до ready получено permissionRequired, проверена предварительная проверка прав, а не финальная замена. Ошибки подписи и установки должны быть видны в журнале; содержимое буфера и набранные слова не журналируются.

В конце закройте тестовую копию, дождитесь ухода помощника, остановите HTTP-сервер и запустите установленного Хомяка владельца. Тестовые переменные очистите:

```bash
unset HOMYAK_FEED_URL HOMYAK_SPARKLE_PUBLIC_KEY_FILE HOMYAK_SIGN_IDENTITY
```

## Установочный выход в простое: обязательный отдельный прогон

После обычного quit восстановите A, оставьте правильную ленту. Локальная сборка не меняет регистрацию LaunchAgent установленной копии. Запустите A с временным аргументом defaults, без изменения сохранённых настроек:

```bash
open -g "$PWD/local/update-live/A/Homyak.app" --args -PULTTestAssumeIdle YES
swift -sdk /Library/Developer/CommandLineTools/SDKs/MacOSX.sdk -target arm64-apple-macosx15.0 local/update-live/channel.swift check ready
/usr/bin/log show --last 5m --style compact --predicate 'subsystem == "local.pult" OR subsystem == "local.pult.updater" OR subsystem == "org.sparkle-project.Sparkle"'
/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' local/update-live/A/Homyak.app/Contents/Info.plist
```

Не отправляйте quit: после ready помощник получает install от самого Хомяка. Ожидаются installationRequested, termination reply не позже 15 секунд, замена на номер 5 и запущенный новый Хомяк. После успешного запуска старый помощник выходит; новый проходит hello/start. Открытые окна всё ещё запрещают установочный выход. При запуске без аргумента снова требуется настоящий простой. В обычной сборке даже сохранённый PULTTestAssumeIdle игнорируется.

Для финального отказа восстановите A и сначала дождитесь ready без обхода простоя, как выше. Затем запретите запись в родительский каталог через chmod a-w local/update-live/A и отправьте install после настоящего простоя. Проверьте именно финальную ошибку, а не permissionRequired перед скачиванием. Обязательно верните chmod u+w local/update-live/A. При установочном выходе ожидаются прежняя версия, повторный запуск и installationFailed в настройках.

## Агент входа и восстановление после падения

Эту часть выполняйте на установленной обычной сборке, после закрытия локальных копий. Состояние: launchctl print gui/$(id -u)/local.pult.agent. После выхода пользователя процесс не должен появляться вновь. Команда launchctl kickstart gui/$(id -u)/local.pult.agent запускает его под launchd; только затем проверяйте восстановление после аварийного SIGABRT (kill -ABRT конкретного PID Хомяка). Новый PID ожидается с учётом ThrottleInterval=10. Ручной повторный запуск должен активировать первый экземпляр и завершиться с 0. Флажок выключения сохраняет историю, снимает агент и перезапускает Хомяка вручную; проверьте отсутствие job через launchctl print. Не посылайте сигнал установленной копии до завершения ожидающих записей и экспорта.


## Перерегистрация после обновления и установка командой

На обычной установленной сборке с включённым агентом обновите CFBundleVersion либо plist агента и установите подписанную сборку. При первом запуске до появления интерфейса ожидаются штатный выход, короткий процесс Contents/MacOS/Pult --login-maintenance и один Хомяк под launchd. Первая регистрация новой сборки может получить ограничение запуска со старой подписью; после отказа система сбрасывает запись через ThrottleInterval=10 секунд. Если Хомяк не появился за 15 секунд после maintenance с кодом 0, ожидается ровно один Contents/MacOS/Pult --login-refresh. При его коде 0 помощник ждёт ещё до 10 секунд, затем вызывает LaunchServices; при другом коде или сбое запуска — сразу LaunchServices. Коды maintenance 2 (успех без enabled, включая requiresApproval) и 1 (сбой) также сразу открывают Хомяка. Проверьте launchctl print gui/$(id -u)/local.pult.agent: parent bundle identifier = local.pult, parent bundle version соответствует сборке, PID совпадает с единственным рабочим Хомяком. Для BundleProgram вывод не содержит путь к бандлу, поэтому сверка перед kickstart не срабатывает и этот путь помощника использует LaunchServices. Повторный запуск той же ревизии под агентом не должен перезапускать Хомяка. Явно выключенный флажок запрещает регистрацию. При requiresApproval Хомяк делает одну попытку register и показывает указание для настроек macOS, если разрешение всё ещё нужно.

Откройте редактор шаблона с несохранённым текстом или снимок, измените флажок запуска. До закрытия всех окон Хомяк продолжает работать; строка настроек просит закрыть окна. Закройте окна с сохранением по обычному порядку: затем допускается передача агенту. Проверьте и окно, открытое во время подготовки передачи: оно также откладывает выход.

Для проверки установщика используйте штатную команду README при включённом агенте: журнал должен показывать обычный quit и termination reply до замены, старый PID не должен восстанавливаться во время копирования. После установки запускается новый бандл с --login-installed и восстанавливает регистрацию. Если HOMYAK_DEST указывает на другую копию, а агент зарегистрирован для текущей, ожидается отказ до bootout и удаления. Автоматические fixtures без воздействия на работающего Хомяка: python3 scripts/check_install.py.


## Восстановление после сбоя регистрации

На тестовой установленной копии оборвите обслуживание после unregister, сохранив включённый выбор. Следующий запуск должен сделать одну попытку регистрации даже при свежем loginLaunchAwaitingManagedProcess. При отказе разрешения остаётся строка в настройках; повторов в этом запуске нет. После успешной регистрации без свежего ожидания ручной экземпляр передаёт управление агенту до интерфейса.

Признак loginLaunchAwaitingManagedProcess теперь хранит Date. Значение старше 60 секунд или старый Bool не блокирует bootstrap. Незавершённый loginLaunchPendingChoice включения остаётся после ошибки register и исчезает после успешной регистрации. При явном выключении регистрация не выполняется даже с оставшимся pendingChoice=true.

После обслуживания регистрации проверьте оба исхода: Хомяк появился в первом 15-секундном окне без refresh и LaunchServices; либо понадобился один refresh и второе 10-секундное окно. Если refresh вернул 0, но Хомяк не появился, ожидается ровно один LaunchServices и строка ошибки у ручного экземпляра в 60-секундном окне ожидания агента. Если kickstart принят в пути установки Sparkle, но целевой Хомяк не появился, помощник ждёт до 10 секунд и ровно один раз вызывает LaunchServices. После результата или 10 секунд ожидания ответа LaunchServices помощник выходит. Повторных kickstart и циклов запуска нет. Эти сценарии с подставными службами и часами покрывает HomyakChecks; реальные службы проверяет прораб вне песочницы.
