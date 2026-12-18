#!/usr/bin/env bash
# 在已启动的模拟器里安装 APK 并跑 Maestro flows。
# 由 .github/workflows/maestro.yml 的 android-emulator-runner 调用，
# 本地连着模拟器/真机时也可直接跑：bash scripts/run-maestro.sh normal
#
# suite:
#   normal         flows 01-06 + 08 + 09（浅色、默认字号）
#   dark-largefont flow 07（预设系统深色 + font_scale 1.3 后截图各页）
set -u

SUITE="${1:-normal}"
APP_ID="${APP_ID:-dev.qwitch.app}"
APK_PATH="${APK_PATH:-app.apk}"

mkdir -p screenshots maestro-debug

echo "== Waiting for device =="
adb wait-for-device
adb shell getprop ro.build.version.release || true

echo "== Installing APK ($APK_PATH) =="
# -g: 安装时授予全部运行时权限，包括 Android 13+ 的 POST_NOTIFICATIONS，
# 避免启动网关时弹通知权限系统弹窗挡住后续断言（flow 里仍有可选弹窗处理兜底）。
if ! adb install -r -g "$APK_PATH"; then
  echo "::error::adb install failed (check APK arch is x86_64 and signature matches any preinstalled build)"
  adb logcat -d -t 500 > logcat.txt 2>/dev/null || true
  exit 1
fi
# 双保险：显式再 grant 一次通知权限（已授予时无副作用）
adb shell pm grant "$APP_ID" android.permission.POST_NOTIFICATIONS || true

echo "== Pinning app locale to zh-CN =="
# Qwitch 界面语言默认跟随系统；模拟器默认 en-US 会让全部中文文案断言失效。
# Android 13+ 的 per-app locale 是最稳的钉法；system_locales 作为补充。
# Run #3 已证实 WebView i18n 不吃 per-app locale（英文引导页）；flows 已改为
# 首启点「简」切中文，此处钉语言仅作无害兜底。
adb shell cmd locale set-app-locales "$APP_ID" --locales zh-CN || true
adb shell settings put system system_locales zh-CN || true

if [ "$SUITE" = "dark-largefont" ]; then
  echo "== Preset: dark mode + font_scale 1.3 =="
  # Qwitch 主题默认「跟随系统」，系统深色即应用深色；clearState 后仍是该默认。
  adb shell cmd uimode night yes || true
  adb shell settings put system font_scale 1.3 || true
else
  echo "== Preset: light mode + font_scale 1.0 =="
  adb shell cmd uimode night no || true
  adb shell settings put system font_scale 1.0 || true
fi

# 关动画，减少截图时机抖动（workflow 的 disable-animations 已做一遍，这里兜底）
adb shell settings put global window_animation_scale 0 || true
adb shell settings put global transition_animation_scale 0 || true
adb shell settings put global animator_duration_scale 0 || true

adb logcat -c || true

case "$SUITE" in
  normal)
    FLOWS=(
      flows/01-launch.yaml
      flows/02-nav.yaml
      flows/03-gateway.yaml
      flows/04-interface.yaml
      flows/05-copy.yaml
      flows/06-import-fake-token.yaml
      flows/08-back.yaml
      flows/09-settings-backup-update.yaml
    )
    ;;
  dark-largefont)
    FLOWS=(flows/07-dark-largefont.yaml)
    ;;
  *)
    echo "::error::Unknown suite: $SUITE (expected normal | dark-largefont)"
    exit 2
    ;;
esac

echo "== Running Maestro suite '$SUITE': ${FLOWS[*]} =="
# 单 flow 隔离：每条 flow 独立 maestro 进程 + 240s 硬超时。
# Run #7 教训：单进程连跑时 driver 在跳过引导后失联，后续 flow 全
# Unable to clear state 并拖满 job 45 分钟。隔离后单条死亡只丢一条，
# 下一条以新 driver 继续；JUnit 分文件保存并汇总退出码。
RC=0
: > maestro-summary.txt
for flow in "${FLOWS[@]}"; do
  name="$(basename "$flow" .yaml)"
  echo "== Flow $name =="
  timeout 240 maestro test --format junit --output "maestro-report-$name.xml" "$flow"
  frc=$?
  echo "$name rc=$frc" >> maestro-summary.txt
  if [ "$frc" -ne 0 ]; then RC=1; fi
  # driver 失联后给模拟器喘息并清掉残留 driver 进程
  adb shell am force-stop "$APP_ID" || true
  sleep 2
done
cp "maestro-report-$(basename "${FLOWS[0]}" .yaml).xml" maestro-report.xml 2>/dev/null || true
cat maestro-summary.txt

echo "== Collecting debug output (maestro exit code: $RC) =="
# Maestro 的逐步截图/层级快照默认落在 ~/.maestro/tests/<时间戳>/
if [ -d "$HOME/.maestro/tests" ]; then
  cp -r "$HOME/.maestro/tests/." maestro-debug/ 2>/dev/null || true
fi
adb shell dumpsys activity top > maestro-debug/activity-top.txt 2>/dev/null || true
# logcat 尾部：崩溃/WebView 报错现场
adb logcat -d -t 3000 > logcat.txt 2>/dev/null || true
ls -la screenshots/ maestro-debug/ 2>/dev/null || true

exit "$RC"
