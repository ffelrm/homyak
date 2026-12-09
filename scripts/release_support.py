import base64
import json
import os
import plistlib
import re
import subprocess
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SPARKLE = "http://www.andymatuschak.org/xml-namespaces/sparkle"


def read_plist(path):
    return plistlib.loads(Path(path).read_bytes())


def check_version(current, previous):
    value = str(read_plist(current)["CFBundleVersion"])
    old = str(read_plist(previous)["CFBundleVersion"])
    if not re.fullmatch(r"[1-9][0-9]*", value) or not re.fullmatch(r"[1-9][0-9]*", old):
        raise ValueError("CFBundleVersion должен быть положительным целым числом")
    if int(value) <= int(old):
        raise ValueError(f"CFBundleVersion {value} не больше последнего выпуска ({old})")


def check_files(app):
    app = Path(app)
    if app.is_symlink():
        raise ValueError("Сборка не должна быть символической ссылкой")
    helper = "Contents/Helpers/HomyakUpdater.app/Contents"
    brath = "Contents/Helpers/Brath.app/Contents"
    prefix = helper + "/Frameworks/Sparkle.framework"
    expected = {f"{prefix}/{key}": value for key, value in json.loads((ROOT / "scripts/sparkle-files.json").read_text()).items()}
    expected.update({key: "directory" for key in ["Contents", "Contents/Library", "Contents/Library/LaunchAgents", "Contents/MacOS", "Contents/Helpers", "Contents/Helpers/HomyakUpdater.app", helper, helper + "/MacOS", helper + "/Frameworks", helper + "/Resources", helper + "/_CodeSignature", prefix, "Contents/_CodeSignature"]})
    expected.update({key: "file" for key in ["Contents/Library/LaunchAgents/local.pult.agent.plist", "Contents/MacOS/Pult", "Contents/Info.plist", "Contents/_CodeSignature/CodeResources", helper + "/MacOS/HomyakUpdater", helper + "/Info.plist", helper + "/_CodeSignature/CodeResources", helper + "/Resources/cancel-appcast.xml"]})
    expected.update({key: "directory" for key in ["Contents/Helpers/Brath.app", brath, brath + "/MacOS", brath + "/_CodeSignature"]})
    expected.update({key: "file" for key in [brath + "/MacOS/Brath", brath + "/Info.plist", brath + "/_CodeSignature/CodeResources"]})
    expected["Contents/Resources"] = "directory"
    expected["Contents/Resources/layout-lexicon-shared.txt"] = "file"
    expected["Contents/Resources/whats-new.txt"] = "file"
    expected["Contents/Resources/ThirdParty"] = "directory"
    expected["Contents/Resources/ThirdParty/LiveKit-Aura-NOTICE.txt"] = "file"
    for resources in ["Contents/Resources", helper + "/Resources"]:
        for language in ["ru", "en"]:
            expected[f"{resources}/{language}.lproj"] = "directory"
            expected[f"{resources}/{language}.lproj/InfoPlist.strings"] = "file"
    actual = {}
    for base, directories, files in os.walk(app):
        for name in directories + files:
            path = Path(base) / name
            actual[str(path.relative_to(app))] = {"link": os.readlink(path)} if path.is_symlink() else ("directory" if path.is_dir() else "file")
    if actual != expected:
        changed = sorted(key for key in actual.keys() | expected.keys() if actual.get(key) != expected.get(key))
        raise ValueError("Лишние, отсутствующие или подменённые файлы в сборке: " + ", ".join(changed))


def github_json(endpoint):
    result = subprocess.run(["gh", "api", endpoint], capture_output=True, text=True, timeout=30, check=True)
    return json.loads(result.stdout)


def latest_version(destination):
    from urllib.parse import quote
    release = github_json("repos/ffelrm/homyak/releases/latest")
    tag = release["tag_name"]
    content = github_json("repos/ffelrm/homyak/contents/Resources/Info.plist?ref=" + quote(tag, safe=""))
    Path(destination).write_bytes(base64.b64decode(content["content"]))
    print("Последний выпуск: " + tag)


def configure_key(plist, key_file):
    key = Path(key_file).read_text().strip()
    if len(base64.b64decode(key, validate=True)) != 32:
        raise ValueError("Неверный публичный ключ Sparkle")
    values = read_plist(plist)
    values["SUPublicEDKey"] = key
    Path(plist).write_bytes(plistlib.dumps(values))


def configure_feed(plist, helper_plist, url):
    from urllib.parse import urlparse
    parsed = urlparse(url)
    if parsed.scheme not in ["http", "https"] or parsed.hostname not in ["127.0.0.1", "localhost", "::1"]:
        raise ValueError("Тестовая лента должна быть локальным HTTP(S)-адресом")
    values = read_plist(plist)
    values["SUFeedURL"] = url
    values["HOMYAKLocalUpdateTesting"] = True
    Path(plist).write_bytes(plistlib.dumps(values))
    helper = read_plist(helper_plist)
    helper["NSAppTransportSecurity"] = {"NSAllowsLocalNetworking": True}
    Path(helper_plist).write_bytes(plistlib.dumps(helper))


def command_output(arguments):
    return subprocess.run(arguments, capture_output=True, check=True, timeout=30).stdout


def check_security(app):
    app = Path(app)
    if read_plist(app / "Contents/Info.plist").get("HOMYAKLocalUpdateTesting"):
        raise ValueError("Тестовый обход простоя запрещён в выпуске")
    agent = app / "Contents/Library/LaunchAgents/local.pult.agent.plist"
    if read_plist(agent) != read_plist(ROOT / "Resources/local.pult.agent.plist"):
        raise ValueError("Неверная конфигурация LaunchAgent")
    main = app / "Contents/MacOS/Pult"
    helper = app / "Contents/Helpers/HomyakUpdater.app"
    binary = helper / "Contents/MacOS/HomyakUpdater"
    brath = app / "Contents/Helpers/Brath.app"
    brath_binary = brath / "Contents/MacOS/Brath"
    brath_info = read_plist(brath / "Contents/Info.plist")
    if brath_info.get("CFBundleIdentifier") != "local.pult.brath" or brath_info.get("CFBundleExecutable") != "Brath":
        raise ValueError("Неверный идентификатор или исполняемый файл Brath")
    brath_rights = plistlib.loads(command_output(["/usr/bin/codesign", "-d", "--entitlements", ":-", str(brath_binary)]))
    if brath_rights != {"com.apple.security.app-sandbox": True}:
        raise ValueError("Brath должен работать в песочнице без дополнительных прав")
    rights = plistlib.loads(command_output(["/usr/bin/codesign", "-d", "--entitlements", ":-", str(main)]))
    if rights != read_plist(ROOT / "Resources/Homyak.entitlements"):
        raise ValueError("Права Хомяка отличаются от исходной песочницы")
    for key in ["com.apple.security.device.microphone", "com.apple.security.device.audio-input"]:
        if rights.get(key) is not True:
            raise ValueError("Нет права на микрофон: " + key)
    description = read_plist(app / "Contents/Info.plist").get("NSMicrophoneUsageDescription")
    if not isinstance(description, str) or not description.strip():
        raise ValueError("Нет описания доступа к микрофону")
    for key in ["com.apple.security.cs.disable-library-validation", "com.apple.security.network.client", "com.apple.security.temporary-exception.mach-lookup.global-name"]:
        if rights.get(key):
            raise ValueError("Запрещённые права Хомяка: " + key)
    for executable in [main, binary, brath_binary]:
        metadata = subprocess.run(["/usr/bin/codesign", "-dv", "--verbose=4", str(executable)], capture_output=True, text=True, check=True, timeout=30).stderr
        flags = re.search(r"\bflags=0x([0-9a-fA-F]+)\b", metadata)
        if flags is None or not int(flags[1], 16) & 0x10000:
            raise ValueError("Отсутствует hardened runtime: " + str(executable))
    libraries = command_output(["/Library/Developer/CommandLineTools/usr/bin/otool", "-L", str(main)]).decode()
    if "Sparkle" in libraries:
        raise ValueError("Хомяк не должен линковаться со Sparkle")
    helper_libraries = command_output(["/Library/Developer/CommandLineTools/usr/bin/otool", "-L", str(binary)]).decode()
    if "@rpath/Sparkle.framework/Versions/B/Sparkle" not in helper_libraries:
        raise ValueError("Помощник не содержит Sparkle")
    if read_plist(helper / "Contents/Info.plist")["CFBundleIdentifier"] != "local.pult.updater":
        raise ValueError("Неверный идентификатор помощника")
    helper_rights = plistlib.loads(command_output(["/usr/bin/codesign", "-d", "--entitlements", ":-", str(binary)]))
    metadata = subprocess.run(["/usr/bin/codesign", "-dv", "--verbose=4", str(binary)], capture_output=True, text=True, check=True, timeout=30).stderr
    expected = {"com.apple.security.cs.disable-library-validation": True} if "TeamIdentifier=not set" in metadata else {}
    if helper_rights != expected:
        raise ValueError("Неверные права помощника")
    symbols = command_output(["/Library/Developer/CommandLineTools/usr/bin/nm", "-u", str(binary)]).decode()
    forbidden = ["NSPasteboard", "AXIsProcessTrusted", "AXUIElement", "CGEventTap", "CGRequest", "CGPreflight", "CGWindowList", "CGDisplayStream", "SCShareableContent", "SCStream", "SecItem", "SecKeychain", "HomyakCore", "ClipboardModule", "ScreenshotModule"]
    for symbol in forbidden:
        if symbol in symbols:
            raise ValueError("Помощник обращается к данным или разрешениям Хомяка: " + symbol)


def signing_entitlements(source, metadata, destination):
    teams = re.findall(r"^TeamIdentifier=(.+)$", Path(metadata).read_text(), re.MULTILINE)
    if len(teams) != 1 or not (teams[0] == "not set" or re.fullmatch(r"[A-Z0-9]{10}", teams[0])):
        raise ValueError("Не удалось определить Team ID подписи Sparkle")
    values = read_plist(source)
    key = "com.apple.security.cs.disable-library-validation"
    values.pop(key, None)
    if teams[0] == "not set":
        values[key] = True
    Path(destination).write_bytes(plistlib.dumps(values))


def check_release_environment(mode):
    if "HOMYAK_FEED_URL" in os.environ:
        raise ValueError("HOMYAK_FEED_URL запрещён при выпуске")
    if mode != "dry":
        for key in ["HOMYAK_SPARKLE_PUBLIC_KEY_FILE", "HOMYAK_SPARKLE_KEY_FILE"]:
            if key in os.environ:
                raise ValueError(f"{key} разрешён только с --dry-run")


def check_release_key(plist, working_key, committed_key):
    key = Path(committed_key).read_text().strip()
    if len(base64.b64decode(key, validate=True)) != 32:
        raise ValueError("Неверный закоммиченный ключ Sparkle")
    if Path(working_key).read_text().strip() != key or read_plist(plist).get("SUPublicEDKey") != key:
        raise ValueError("Публичный ключ сборки не совпадает с закоммиченным ключом Sparkle")


def appcast(plist, archive, signature, notes, output):
    values = read_plist(plist)
    version = values["CFBundleShortVersionString"]
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version):
        raise ValueError("Неверная версия выпуска")
    if len(base64.b64decode(signature, validate=True)) != 64:
        raise ValueError("Неверная подпись Sparkle")
    ET.register_namespace("sparkle", SPARKLE)
    rss = ET.Element("rss", version="2.0")
    channel = ET.SubElement(rss, "channel")
    ET.SubElement(channel, "title").text = "Хомяк"
    item = ET.SubElement(channel, "item")
    ET.SubElement(item, "title").text = "Хомяк " + version
    ET.SubElement(item, "description").text = Path(notes).read_text()
    ET.SubElement(item, f"{{{SPARKLE}}}version").text = str(values["CFBundleVersion"])
    ET.SubElement(item, f"{{{SPARKLE}}}shortVersionString").text = version
    ET.SubElement(item, f"{{{SPARKLE}}}minimumSystemVersion").text = values["LSMinimumSystemVersion"]
    ET.SubElement(item, "enclosure", {
        "url": f"https://github.com/ffelrm/homyak/releases/download/v{version}/Hamster.zip",
        "length": str(Path(archive).stat().st_size), "type": "application/octet-stream",
        f"{{{SPARKLE}}}edSignature": signature,
    })
    ET.indent(rss)
    ET.ElementTree(rss).write(output, encoding="utf-8", xml_declaration=True)


def main():
    commands = {"check-security": check_security, "configure-feed": configure_feed, "check-version": check_version, "check-files": check_files, "latest-version": latest_version,
                "configure-key": configure_key, "appcast": appcast,
                "signing-entitlements": signing_entitlements,
                "check-release-environment": check_release_environment, "check-release-key": check_release_key}
    try:
        commands[sys.argv[1]](*sys.argv[2:])
    except (ValueError, KeyError, OSError, TypeError, subprocess.SubprocessError) as error:
        print(str(error), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
