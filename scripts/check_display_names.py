import plistlib
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OLD_NAME = re.compile(r"[Пп]ульт|[Pp]ult")
INTERNAL_LITERALS = {
    "Sources/BrathProtocol/BrathEvent.swift": {r"local.pult.brath.\(rawValue)"},
    "Sources/BrathProtocol/BrathEventSender.swift": {"Pult Brath events"},
    "Sources/ClipboardModule/ClipStore.swift": {"Pult"},
    "Sources/ClipboardModule/CopyLessImporter.swift": {"Screenshots/.pult-import"},
    "Sources/Homyak/main.swift": {"Pult/process.lock"},
    "Sources/HomyakCore/LoginLaunchController.swift": {"Contents/Library/LaunchAgents/local.pult.agent.plist"},
    "Sources/HomyakUpdateProtocol/LaunchAgentRestart.swift": {r"gui/\(getuid())/local.pult.agent", "Contents/MacOS/Pult"},
    "Sources/HomyakUpdater/main.swift": {"Contents/MacOS/Pult"},
}
SWIFT_TOKEN = re.compile(r'//[^\n]*|/\*.*?\*/|"(?:\\.|[^"\\])*"', re.DOTALL)


def require(condition, message):
    if not condition:
        raise ValueError(message)


def check_sources():
    for path in sorted((ROOT / "Sources").rglob("*.swift")):
        if "HomyakChecks" in path.parts:
            continue
        relative = str(path.relative_to(ROOT))
        for token in SWIFT_TOKEN.finditer(path.read_text()):
            if not token.group().startswith('"'):
                continue
            value = token.group()[1:-1]
            if not OLD_NAME.search(value):
                continue
            internal = re.fullmatch(r"local\.pult[\w.-]*", value)
            require(internal or value in INTERNAL_LITERALS.get(relative, set()),
                    f"Old visible name in {relative}: {value}")
    for path in sorted((ROOT / "Resources").rglob("*")):
        if path.suffix == ".plist":
            values = plistlib.loads(path.read_bytes())
            executable = {"HomyakUpdater-Info.plist": "HomyakUpdater", "Brath-Info.plist": "Brath"}.get(path.name, "Pult")
            for key, value in values.items():
                if path.name == "local.pult.agent.plist" and key in {"Label", "BundleProgram"}:
                    expected = {"Label": "local.pult.agent", "BundleProgram": "Contents/MacOS/Pult"}
                    require(value == expected[key], f"Changed LaunchAgent identity in {path}: {key}")
                elif key == "CFBundleExecutable":
                    require(value == executable, f"Changed executable in {path}")
                elif key == "CFBundleIdentifier":
                    identifier = {"HomyakUpdater": "local.pult.updater", "Brath": "local.pult.brath"}.get(executable, "local.pult")
                    require(value == identifier, f"Changed bundle ID in {path}")
                elif key == "SUFeedURL":
                    require(value == "https://github.com/ffelrm/homyak/releases/latest/download/appcast.xml",
                            f"Changed update feed in {path}")
                elif isinstance(value, str):
                    require(not OLD_NAME.search(value),
                            f"Old visible name in {path}: {key}")
        elif path.suffix in {".strings", ".xml"}:
            require(not OLD_NAME.search(path.read_text()), f"Old visible name in {path}")


def check_bundle(app):
    for bundle, identifier, executable in [
        (app, "local.pult", "Pult"),
        (app / "Contents/Helpers/HomyakUpdater.app", "local.pult.updater", "HomyakUpdater"),
    ]:
        info = plistlib.loads((bundle / "Contents/Info.plist").read_bytes())
        require(info["CFBundleDisplayName"] == "Hamster", f"Wrong display name in {bundle}")
        require(info["CFBundleName"] == "Hamster", f"Wrong short name in {bundle}")
        require(info["CFBundleIdentifier"] == identifier, f"Changed bundle ID in {bundle}")
        require(info["CFBundleExecutable"] == executable, f"Changed executable in {bundle}")
        require(info["LSHasLocalizedDisplayName"] is True, f"Missing localized name flag in {bundle}")
        require(info["CFBundleDevelopmentRegion"] == "ru", f"Wrong fallback language in {bundle}")
        for language in ["ru", "en"]:
            relative = Path(language + ".lproj/InfoPlist.strings")
            require((bundle / "Contents/Resources" / relative).read_bytes() ==
                    (ROOT / "Resources" / relative).read_bytes(), f"Missing or stale names in {bundle}")


if __name__ == "__main__":
    try:
        check_sources()
        if sys.argv[1:] != ["--sources-only"]:
            check_bundle(Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / "build/app.noindex/Hamster.app")
    except (ValueError, KeyError, OSError) as error:
        print(error, file=sys.stderr)
        sys.exit(1)
    print("Source visible names OK" if sys.argv[1:] == ["--sources-only"] else
          "Visible names and bundle identities OK")
