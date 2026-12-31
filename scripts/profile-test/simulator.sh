set -euo pipefail
out="$RUNNER_TEMP/preview"
mkdir -p "$out"
xcrun simctl list runtimes | tee "$out/runtimes.txt"
runtime=$(xcrun simctl list runtimes -j | python3 -c 'import sys,json; print(sorted([i["identifier"] for i in json.load(sys.stdin)["runtimes"] if i["isAvailable"] and ".iOS-" in i["identifier"] and int(i["version"].split(".")[0])>=17])[0])')
id=$(xcrun simctl create "YeeCheck" com.apple.CoreSimulator.SimDeviceType.iPhone-15-Pro-Max "$runtime")
trap 'xcrun simctl shutdown "$id" || true; xcrun simctl delete "$id" || true' EXIT
defaults write com.apple.iphonesimulator ConnectHardwareKeyboard -bool false
xcrun simctl boot "$id"
app="$RUNNER_TEMP/Preview.app"
mkdir -p "$app"
WK_EXPORT="$app" python3 scripts/profile-test/ios-screens.py
python3 - "$app" <<'PYTHON'
from pathlib import Path
import sys
src=Path("src-tauri/plugins/account-session/ios/Sources/AccountWebViewController.swift").read_text()
script=src.split('let museKeyboardScript = #"""')[1].split('"""#')[0]
# Use a file-only fixture in an isolated simulator test app.
Path(sys.argv[1],"muse.js").write_text(script.replace("location.protocol !== 'https:' || !['www.muse.ai','muse.ai'].includes(location.hostname)", "location.protocol !== 'file:'"))
PYTHON
cp -R public/logos "$app/logos"
xcrun --sdk iphonesimulator swiftc -parse-as-library -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" -target "$(uname -m)-apple-ios17.0-simulator" scripts/profile-test/Preview.swift -o "$app/Preview"
python3 - "$app" <<'PY'
import plistlib,sys
with open(sys.argv[1]+'/Info.plist','wb') as f:plistlib.dump(dict(CFBundleIdentifier='local.yee.preview',CFBundleName='Preview',CFBundleExecutable='Preview',CFBundlePackageType='APPL',CFBundleVersion='1',CFBundleShortVersionString='1.0',MinimumOSVersion='17.0',UIDeviceFamily=[1],UILaunchScreen={}),f)
PY
codesign --force --sign - "$app"
xcrun simctl bootstatus "$id" -b
xcrun simctl install "$id" "$app"
# A newly booted simulator may report ready before SpringBoard accepts launches.
sleep 20
for wait in 10 20 30; do
  xcrun simctl launch "$id" local.yee.preview && break
  sleep "$wait"
done
dir="$(xcrun simctl get_app_container "$id" local.yee.preview data)/Documents"
for i in {1..170}; do if [[ "$i" == 50 && ! -e "$dir/dot.png" ]]; then xcrun simctl launch --terminate-running-process "$id" local.yee.preview || true; fi; if [[ -f "$dir/done" || -f "$dir/error" ]]; then break; fi; sleep 1; done
cp -R "$dir/." "$out/"
ls -l "$out"
cat "$out"/*focus.txt
test -f "$dir/done"
