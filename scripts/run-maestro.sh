#!/usr/bin/env bash
# 在已启动的模拟器里安装 APK 并跑 Maestro flows。
# 由 .github/workflows/maestro.yml 的 android-emulator-runner 调用，
# 本地连着模拟器/真机时也可直接跑：bash scripts/run-maestro.sh normal
#
# suite:
#   normal         flows 01-06 + 08 + 09 + 10（浅色、默认字号）
#   dark-largefont flow 07（预设系统深色 + font_scale 1.3 后截图各页）
set -u

SUITE="${1:-normal}"
APP_ID="${APP_ID:-dev.qwitch.app}"
APK_PATH="${APK_PATH:-app.apk}"

RESULTS_DIR="${RESULTS_DIR:-results/$SUITE}"
mkdir -p screenshots maestro-debug "$RESULTS_DIR/screenshots" "$RESULTS_DIR/maestro-debug"

# --- Run #10 教训：driver 挂死后 timeout 240 杀不掉、后续 flow 连接阶段全挂；
# dark job 还撞 Pixel Launcher ANR。以下三件套：等 launcher 就绪、关 ANR、
# flow 间强杀 driver 残留。---
wait_launcher() {
  for _ in $(seq 1 30); do
    [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ] && break
    sleep 2
  done
  adb shell input keyevent 82 >/dev/null 2>&1 || true  # 解锁/唤醒
  for _ in $(seq 1 15); do
    adb shell dumpsys window windows 2>/dev/null | grep -qi "launcher" && break
    sleep 2
  done
}
dismiss_anr() {
  # uiautomator dump 找 ANR 弹窗 Wait/等待 按钮坐标并点击；无弹窗则无操作
  timeout -k 5 20 adb shell uiautomator dump /sdcard/window_dump.xml >/dev/null 2>&1 || return 0
  local bounds
  bounds=$(timeout -k 5 15 adb shell cat /sdcard/window_dump.xml 2>/dev/null | tr '>' '\n' | grep -iE 'text="(Wait|等待)"' | grep -oE 'bounds="\[[0-9]+,[0-9]+\]\[[0-9]+,[0-9]+\]"' | head -1)
  if [ -n "$bounds" ]; then
    echo "== ANR dialog detected, tapping Wait ($bounds) =="
    local nums x1 y1 x2 y2
    nums=$(echo "$bounds" | grep -oE '[0-9]+')
    x1=$(echo "$nums" | sed -n 1p); y1=$(echo "$nums" | sed -n 2p)
    x2=$(echo "$nums" | sed -n 3p); y2=$(echo "$nums" | sed -n 4p)
    timeout -k 5 15 adb shell input tap $(( (x1+x2)/2 )) $(( (y1+y2)/2 )) || true
    sleep 3
  fi
}
cleanup_driver() {
  # 强杀 host 侧 maestro/java 残留 + 设备侧 driver 包，重启 uiautomator 通道。
  # 禁用 pkill -f maestro：会匹配本脚本自身（bash scripts/run-maestro.sh）
  # 及父 shell，导致自杀。只杀 cmdline 精确为 maestro CLI/java driver 的进程，
  # 并排除自身 $$ 与全部祖先进程。
  local pid cmd anc skip
  for pid in $(pgrep -f 'maestro' 2>/dev/null); do
    skip=0
    anc="$$"
    while [ -n "$anc" ] && [ "$anc" -gt 1 ] 2>/dev/null; do
      [ "$pid" = "$anc" ] && { skip=1; break; }
      anc=$(ps -o ppid= -p "$anc" 2>/dev/null | tr -d ' ')
    done
    [ "$skip" = 1 ] && continue
    cmd=$(cat "/proc/$pid/cmdline" 2>/dev/null | tr '\0' ' ')
    case "$cmd" in
      *run-maestro.sh*) continue ;;
      *java*maestro*|*maestro-cli*|*/maestro\ test\ *|*maestro\ test\ --*)
        echo "== Killing residual maestro process $pid: $cmd =="
        kill -9 "$pid" 2>/dev/null || true
        ;;
    esac
  done
  timeout -k 5 15 adb shell am force-stop dev.mobile.maestro 2>/dev/null || true
  timeout -k 5 15 adb shell am force-stop dev.mobile.maestro.test 2>/dev/null || true
  timeout -k 5 15 adb shell am force-stop "$APP_ID" 2>/dev/null || true
  timeout -k 5 15 adb shell cmd appops set dev.mobile.maestro RUN_IN_BACKGROUND allow 2>/dev/null || true
}
sync_results() {
  # 每条 flow 后即时同步 JUnit/截图/debug/summary 到 results 目录，
  # 后续 flow 挂死或 job 被取消时已完成部分不丢。
  mkdir -p "$RESULTS_DIR/screenshots" "$RESULTS_DIR/maestro-debug"
  cp maestro-report-*.xml maestro-summary.txt "$RESULTS_DIR/" 2>/dev/null || true
  cp -r screenshots/. "$RESULTS_DIR/screenshots/" 2>/dev/null || true
  if [ -d "$HOME/.maestro/tests" ]; then
    cp -r "$HOME/.maestro/tests/." maestro-debug/ 2>/dev/null || true
    cp -r "$HOME/.maestro/tests/." "$RESULTS_DIR/maestro-debug/" 2>/dev/null || true
  fi
  timeout -k 5 20 adb logcat -d -t 3000 > "$RESULTS_DIR/logcat.txt" 2>/dev/null || true
  cp "$RESULTS_DIR/logcat.txt" logcat.txt 2>/dev/null || true
}

app_foreground() {
  # 校验 App 是否在前台：mCurrentFocus / topResumedActivity 含包名
  timeout -k 5 15 adb shell dumpsys window windows 2>/dev/null | grep -E "mCurrentFocus|mFocusedApp" | grep -q "$APP_ID" && return 0
  timeout -k 5 15 adb shell dumpsys activity activities 2>/dev/null | grep -E "topResumedActivity|mResumedActivity" | grep -q "$APP_ID"
}
launch_app_foreground() {
  # Run #16：normal seed 三张截图全是 Launcher ANR，App 未到前台，
  # 坐标点击全打在桌面。启动后处理 ANR 并校验前台，失败重试最多 3 次。
  local attempt i
  for attempt in 1 2 3; do
    dismiss_anr
    timeout -k 5 30 adb shell monkey -p "$APP_ID" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
    for i in $(seq 1 15); do
      sleep 2
      if app_foreground; then
        echo "== App foreground OK (attempt $attempt) =="
        return 0
      fi
      # ANR 弹窗可能在启动后才弹，挡住前台切换
      [ "$i" = 5 ] || [ "$i" = 10 ] && dismiss_anr
    done
    echo "::warning::App not foreground after attempt $attempt, retrying"
    timeout -k 5 15 adb shell am force-stop "$APP_ID" 2>/dev/null || true
    sleep 2
  done
  echo "::warning::App never reached foreground after 3 attempts (seed taps may miss)"
  return 1
}
screencap_retry() {
  # Run #16 dark seed-main 为空文件：截图失败重试一次
  local out="$1"
  timeout -k 5 20 adb exec-out screencap -p > "$out" 2>/dev/null || true
  if [ ! -s "$out" ]; then
    sleep 2
    timeout -k 5 20 adb exec-out screencap -p > "$out" 2>/dev/null || true
  fi
}

dump_ui() {
  # uiautomator dump 到本地文件 $1；成功且非空返回 0。引导页 hierarchy
  # 可正常返回（Maestro 首断言曾通过），主界面可能挂——调用方须容忍超时。
  timeout -k 5 25 adb shell uiautomator dump /sdcard/seed_dump.xml >/dev/null 2>&1 || return 1
  timeout -k 5 15 adb shell cat /sdcard/seed_dump.xml > "$1" 2>/dev/null || return 1
  [ -s "$1" ]
}
tap_text_center() {
  # 在 dump 文件 $2 中找 text="$1" 节点 bounds 并点中心；找不到返回 1。
  # Run #18：固定坐标 (13%,95.5%/94.5%) 两点均未命中跳过按钮热区，
  # 改按真实 bounds 点击，坐标只作兜底扫点。
  local text="$1" file="$2" bounds nums x1 y1 x2 y2
  bounds=$(tr '>' '\n' < "$file" | grep -F "text=\"$text\"" | grep -oE 'bounds="\[[0-9]+,[0-9]+\]\[[0-9]+,[0-9]+\]"' | head -1)
  [ -n "$bounds" ] || return 1
  nums=$(echo "$bounds" | grep -oE '[0-9]+')
  x1=$(echo "$nums" | sed -n 1p); y1=$(echo "$nums" | sed -n 2p)
  x2=$(echo "$nums" | sed -n 3p); y2=$(echo "$nums" | sed -n 4p)
  echo "== Tapping '$text' center $(( (x1+x2)/2 )),$(( (y1+y2)/2 )) bounds=$bounds =="
  timeout -k 5 15 adb shell input tap $(( (x1+x2)/2 )) $(( (y1+y2)/2 ))
}
seed_onboarding_done() {
  # Run #14 根因：Maestro tapOn（含坐标 point）走 hierarchyBasedTap，
  # 跳过引导进主界面后 viewHierarchy 永不返回，flow/失败截图/清理全挂。
  # 改脚本层 adb 预置：pm clear 后首启切中文，再跳过引导
  # （localStorage qwitch.locale=zh-CN / qwitch.onboarding.completed.v1=1，
  # 见源码 i18n/index.ts、onboardingPresets.ts），标记持久化，
  # flows 不再 clearState、直达主界面。
  # Run #18：切中文坐标点击生效，但跳过固定坐标两点均未命中。
  # 改：uiautomator dump 定位「跳过引导」bounds 点中心（主路），
  # 失败再多坐标扫点（x 8/11/14% × y 93–97.5%），每点后 dump 校验
  # 已离开引导页（无「跳过引导」）/ 已进主界面（含「网关总览」）。
  echo "== Seeding onboarding-done + zh-CN via adb =="
  dismiss_anr
  timeout -k 5 30 adb shell pm clear "$APP_ID" >/dev/null 2>&1 || true
  launch_app_foreground || true
  sleep 10  # WebView 首屏渲染
  local size w h
  size=$(timeout -k 5 15 adb shell wm size 2>/dev/null | grep -oE '[0-9]+x[0-9]+' | tail -1)
  w=${size%x*}; h=${size#*x}
  [ -n "$w" ] && [ -n "$h" ] || { w=1080; h=2400; }
  echo "== Seed screen ${w}x${h} =="
  screencap_retry screenshots/00-seed-onboarding-first.png
  dismiss_anr
  # 切中文：dump 定位「简」优先，坐标 (78%,7.5%) 兜底（Run #18 已证生效）
  if dump_ui "$RESULTS_DIR/seed-onboarding-hierarchy.xml"; then
    tap_text_center "简" "$RESULTS_DIR/seed-onboarding-hierarchy.xml" || \
      timeout -k 5 15 adb shell input tap $(( w*78/100 )) $(( h*75/1000 )) || true
  else
    timeout -k 5 15 adb shell input tap $(( w*78/100 )) $(( h*75/1000 )) || true
  fi
  sleep 3
  screencap_retry screenshots/00-seed-onboarding-zh.png
  local attempt=0 seeded=0 xy x y
  # 主路：dump 定位跳过按钮；兜底：多坐标扫点
  for xy in "dump" "8 935" "11 935" "14 935" "8 955" "11 955" "14 955" "8 975" "11 975" "14 975" "11 920"; do
    attempt=$((attempt+1))
    dismiss_anr
    if [ "$xy" = "dump" ]; then
      dump_ui "$RESULTS_DIR/seed-onboarding-hierarchy.xml" || continue
      # 已不在引导页（上次点击其实生效）直接判成功
      if ! grep -q "跳过引导" "$RESULTS_DIR/seed-onboarding-hierarchy.xml"; then seeded=1; break; fi
      tap_text_center "跳过引导" "$RESULTS_DIR/seed-onboarding-hierarchy.xml" || continue
    else
      x=${xy% *}; y=${xy#* }
      echo "== Seed skip sweep tap x=${x}% y=${y}/1000 (attempt $attempt) =="
      timeout -k 5 15 adb shell input tap $(( w*x/100 )) $(( h*y/1000 )) || true
    fi
    sleep 6
    screencap_retry "screenshots/00-seed-main-attempt${attempt}.png"
    if dump_ui "$RESULTS_DIR/seed-main-hierarchy.xml"; then
      cp "$RESULTS_DIR/seed-main-hierarchy.xml" screenshots/seed-main-hierarchy.xml 2>/dev/null || true
      if grep -q "网关总览" "$RESULTS_DIR/seed-main-hierarchy.xml"; then
        echo "== Seed OK: main hierarchy contains 网关总览 (attempt $attempt) =="
        seeded=1; break
      fi
      if ! grep -q "跳过引导" "$RESULTS_DIR/seed-main-hierarchy.xml"; then
        echo "== Seed OK: left onboarding page (attempt $attempt, no 网关总览 in dump yet) =="
        seeded=1; break
      fi
      echo "::warning::Seed attempt $attempt still on onboarding, continuing"
    else
      # dump 超时多半已进主界面（hierarchy 在主界面挂，Run #14）：
      # 以截图留证并判成功，避免继续扫点误触主界面控件
      echo "::warning::Seed dump timed out after attempt $attempt (likely on main UI), stopping sweep"
      seeded=1; break
    fi
  done
  screencap_retry screenshots/00-seed-main.png
  [ "$seeded" = 1 ] || echo "::error::Seed failed: never left onboarding after $attempt attempts"
  timeout -k 5 15 adb shell am force-stop "$APP_ID" 2>/dev/null || true
  # pm clear 重置了运行时权限，补回通知权限免弹窗挡断言
  timeout -k 5 15 adb shell pm grant "$APP_ID" android.permission.POST_NOTIFICATIONS 2>/dev/null || true
  sync_results
}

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
wait_launcher
dismiss_anr
seed_onboarding_done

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
      flows/10-collapse-back.yaml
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
  timeout -k 10 180 maestro test --format junit --output "maestro-report-$name.xml" "$flow"
  frc=$?
  echo "$name rc=$frc" >> maestro-summary.txt
  if [ "$frc" -ne 0 ]; then RC=1; fi
  # maestro 被硬超时强杀时不写 JUnit：补占位失败报告，证据链不断
  if [ ! -s "maestro-report-$name.xml" ]; then
    printf '<testsuites><testsuite name="%s" tests="1" failures="1"><testcase name="%s"><failure message="maestro rc=%s (timeout/killed, no JUnit produced)"/></testcase></testsuite></testsuites>\n' "$name" "$name" "$frc" > "maestro-report-$name.xml"
  fi
  # 即时同步本条结果（在 cleanup 之前），防后续挂死丢已完成 flow 的证据
  cp "maestro-report-$name.xml" maestro-report.xml 2>/dev/null || true
  sync_results  # 内含 adb 已逐条 timeout 包裹
  # driver 失联后强杀残留（host java + 设备 driver 包）并关可能出现的 ANR，
  # 下一条 flow 以全新 driver 连接（Run #10：不清理则连接阶段全挂死）
  # 清理段同样硬超时：Run #14 单 flow job 跑满 45 分钟即清理段挂起所致
  cleanup_driver  # 内含 adb 已逐条 timeout 包裹
dismiss_anr
  sleep 2
done
cp "maestro-report-$(basename "${FLOWS[0]}" .yaml).xml" maestro-report.xml 2>/dev/null || true
cat maestro-summary.txt

echo "== Collecting debug output (maestro exit code: $RC) =="
# Maestro 的逐步截图/层级快照默认落在 ~/.maestro/tests/<时间戳>/
if [ -d "$HOME/.maestro/tests" ]; then
  cp -r "$HOME/.maestro/tests/." maestro-debug/ 2>/dev/null || true
fi
timeout -k 5 20 adb shell dumpsys activity top > maestro-debug/activity-top.txt 2>/dev/null || true
# logcat 尾部：崩溃/WebView 报错现场
timeout -k 5 20 adb logcat -d -t 3000 > logcat.txt 2>/dev/null || true
sync_results
ls -la screenshots/ maestro-debug/ "$RESULTS_DIR/" 2>/dev/null || true

exit "$RC"
