#!/usr/bin/env python3
"""Verify companion targets with Command Line Tools. --build also needs full Xcode."""
import argparse
import json
import os
import plistlib
import subprocess
from pathlib import Path


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def plist(path):
    with open(path, "rb") as stream:
        return plistlib.load(stream)


def check_project():
    raw = subprocess.check_output(["plutil", "-convert", "json", "-o", "-",
                                   "HelpMeBeMe.xcodeproj/project.pbxproj"])
    objects = json.loads(raw)["objects"]
    targets = {obj["name"]: obj for obj in objects.values() if obj["isa"] == "PBXNativeTarget"}
    phone, watch = targets["HelpMeBeMe"], targets["HelpMeBeMeWatch"]
    version = plist("Info.plist")

    def files(target, phase):
        return [objects[file]["fileRef"] for key in target["buildPhases"]
                if objects[key]["isa"] == phase for file in objects[key]["files"]]

    def settings(target):
        ids = objects[target["buildConfigurationList"]]["buildConfigurations"]
        return {objects[i]["name"]: objects[i]["buildSettings"] for i in ids}

    for target, sources in [(phone, list(Path("Sources").glob("*.swift"))),
                            (watch, [Path("Sources/WatchPacket.swift"), *Path("Watch").glob("*.swift")])]:
        refs = files(target, "PBXSourcesBuildPhase")
        actual = sorted(Path(objects[key]["path"]).name for key in refs)
        expected = sorted(path.name for path in sources)
        require(actual == expected, f"{target['name']} 源文件清单与目录不一致 {set(actual) ^ set(expected)}")
        for cfg, values in settings(target).items():
            require(values["CURRENT_PROJECT_VERSION"] == version["CFBundleVersion"] and
                    values["MARKETING_VERSION"] == version["CFBundleShortVersionString"],
                    f"{target['name']} {cfg} 与 Mac 版本不一致")
            require(values.get("INFOPLIST_KEY_NSMicrophoneUsageDescription"), "缺少麦克风用途说明")
        print(f"{target['name']} · {len(refs)} 个 Swift 文件")

    require(watch["productReference"] in files(phone, "PBXCopyFilesBuildPhase"), "手机目标未嵌入手表应用")
    require(any(objects[objects[key]["target"]] == watch for key in phone["dependencies"]),
            "手机目标缺少手表依赖")
    for cfg in ("Debug", "Release"):
        ios, wrist = settings(phone)[cfg], settings(watch)[cfg]
        require(ios["SDKROOT"] == "iphoneos" and wrist["SDKROOT"] == "watchos", "检查目标平台设置")
        require(wrist["INFOPLIST_KEY_WKCompanionAppBundleIdentifier"] == ios["PRODUCT_BUNDLE_IDENTIFIER"],
                f"{cfg} 手表配对应用标识不一致")
        require(ios.get("INFOPLIST_KEY_NSHealthShareUsageDescription") and
                ios.get("INFOPLIST_KEY_NSSpeechRecognitionUsageDescription"), "缺少健康或语音识别用途说明")
        require(plist(ios["CODE_SIGN_ENTITLEMENTS"]).get("com.apple.developer.healthkit"), "缺少 HealthKit 权限")
        info = plist(ios["INFOPLIST_FILE"])
        require(info.get("NSLocalNetworkUsageDescription") and "_hmbm-sync._tcp" in info["NSBonjourServices"],
                "检查局域网用途说明与 Bonjour 服务")
    print("工程静态检查通过。尚未编译 iPhone 和 Apple Watch 应用。", flush=True)


def build():
    missing = [sdk for sdk in ("iphoneos", "watchos") if subprocess.run(
        ["xcrun", "--sdk", sdk, "--show-sdk-path"], capture_output=True).returncode]
    require(not missing, "未找到 SDK " + ", ".join(missing) + "。请用 DEVELOPER_DIR 指向含这两个平台的完整 Xcode。")
    derived = Path(".build/AppleDevices").resolve()
    subprocess.run(["xcodebuild", "-project", "HelpMeBeMe.xcodeproj", "-scheme", "HelpMeBeMe",
                    "-configuration", "Debug", "-destination", "generic/platform=iOS",
                    "-derivedDataPath", str(derived), "CODE_SIGNING_ALLOWED=NO", "build"], check=True)
    phone = derived / "Build/Products/Debug-iphoneos/HelpMeBeMe.app"
    watch = phone / "Watch/HelpMeBeMeWatch.app"
    require((phone / "HelpMeBeMe").is_file() and (watch / "HelpMeBeMeWatch").is_file(),
            "未找到手机或手表可执行文件，请检查构建产物和嵌入路径。")
    require(plist(watch / "Info.plist")["WKCompanionAppBundleIdentifier"] ==
            plist(phone / "Info.plist")["CFBundleIdentifier"], "构建产物中的配对标识不一致")
    print("未签名设备构建通过。尚未安装或运行真机测试。")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build", action="store_true", help="同时编译未签名的手机和手表应用")
    args = parser.parse_args()
    os.chdir(Path(__file__).resolve().parent)
    check_project()
    if args.build:
        build()
