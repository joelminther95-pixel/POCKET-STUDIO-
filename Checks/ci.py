"""Small, dependency-free selectors and XCTest result checks for the macOS job."""
import json
import re
import sys
from pathlib import Path


def select_xcode(apps):
    candidates = []
    for app in apps:
        match = re.fullmatch(r"Xcode_(26(?:\.\d+)*)\.app", app.name)
        if match:
            candidates.append((tuple(map(int, match[1].split("."))), app))
    if not candidates:
        raise SystemExit("Keine stabile Xcode-26-Installation gefunden.")
    return max(candidates)[1] / "Contents/Developer"


def select_iphone(data):
    devices = []
    for runtime, entries in data["devices"].items():
        version = re.fullmatch(r"com.apple.CoreSimulator.SimRuntime.iOS-(26(?:-\d+)*)", runtime)
        if version:
            for device in entries:
                if device.get("isAvailable") and device["name"].startswith("iPhone"):
                    devices.append((tuple(map(int, version[1].split("-"))), device["name"], device["udid"]))
    if not devices:
        raise SystemExit("Kein verfügbares iPhone mit iOS 26 gefunden.")
    version, name, udid = max(devices)
    print(name, "iOS", ".".join(map(str, version)), file=sys.stderr)
    return udid


def verify(data):
    required = {"testImportAnalysisAndExport", "testProjectPersistence", "testPreviewAndTutorial", "testBuildAndOrientation", "testOriginalAndNativeEdit"}
    nodes = list(data["testNodes"])
    while nodes:
        node = nodes.pop()
        nodes.extend(node.get("children", []))
        if node.get("nodeType") == "Test Case":
            name = node["name"].split("(")[0].split(".")[-1]
            if node.get("result") == "Skipped" and name in {"testPhotoLibraryWrite", "testDeviceCameraMovie"}:
                continue
            if node.get("result") != "Passed":
                raise SystemExit(f"Test nicht bestanden: {name}")
            required.discard(name)
    if required:
        raise SystemExit("Fehlende XCTest-Ergebnisse: " + ", ".join(sorted(required)))


if __name__ == "__main__":
    command = sys.argv[1]
    if command == "xcode":
        print(select_xcode(Path("/Applications").glob("Xcode_*.app")))
    elif command == "iphone":
        print(select_iphone(json.load(sys.stdin)))
    elif command == "verify":
        verify(json.load(sys.stdin))
    else:
        raise SystemExit("Erwartet: xcode, iphone oder verify")
