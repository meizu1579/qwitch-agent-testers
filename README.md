# qwitch-agent-testers

Qwitch Android（`dev.qwitch.app`，Tauri WebView）的 Maestro UI 自动化测试仓库。
在 GitHub Actions 的 Android 模拟器上安装测试 APK，跑一遍新用户主路径并逐页截图，
用于发现布局截断、文案/状态不一致、返回键误退等问题。

**本仓库不含 Qwitch 源码、不含任何真实 token / 秘钥 / 签名密钥。**
测试只用明显假值（如 `fake-token-for-test-000`），不登录真实账号，
不开启局域网访问，截图中秘钥始终是掩码状态。

## 如何触发

- **手动**：Actions → *Maestro Android UI Tests* → Run workflow。
  可选输入 `apk_url` 覆盖默认 APK 地址。
- **自动**：push 到 `main` 且改动 `flows/`、`scripts/` 或 workflow 本身时触发。

默认 APK 地址是 workflow 里的占位变量 `APK_URL`
（`https://github.com/meizu1579/qwitch-agent-testers/releases/download/test-apk/Qwitch-0.12.0-x86_64-debug-test.apk`）。
正式启用前需把 x86_64 测试 APK 上传到本仓库 Release 的 `test-apk` tag，
或每次手动触发时填 `apk_url`。

每次运行产出两个 job（matrix）：

| job | 内容 | 前置预设 |
| --- | --- | --- |
| `normal` | flows 01–06 + 08 | 浅色、默认字号 |
| `dark-largefont` | flow 07 | `cmd uimode night yes` + `font_scale 1.3` |

07 单独成 job 是因为深色/大字体是系统级设置，`clearState` 清不掉；
混在常规套件里改完再还原会污染后续截图。

环境：`ubuntu-latest` + `reactivecircus/android-emulator-runner`
（API 34、x86_64、google_apis、pixel_6），Maestro CLI 固定版本
（workflow 里 `MAESTRO_VERSION`，官方 curl 安装脚本）。
安装 APK 时用 `adb install -g` 并显式 grant `POST_NOTIFICATIONS`，
避免 Android 13+ 通知权限弹窗挡住网关启停断言；应用语言用
`cmd locale set-app-locales` 钉为 zh-CN，否则模拟器默认英文界面会让中文断言全灭。

失败也上传 artifact（保留 14 天）：`screenshots/` 逐步截图、
`maestro-debug/`（Maestro 逐步层级快照 + activity dump）、
`maestro-report.xml`（JUnit 报告）、`logcat.txt`（尾部 3000 行）。

## Flows 清单

每个 flow 独立可跑（`launchApp clearState: true`，首启引导用「跳过引导」可选跳过），
`appId: dev.qwitch.app`。文案均取自前端 zh-CN 词典，未凭空编写。

| flow | 覆盖 | 关键断言 |
| --- | --- | --- |
| `01-launch` | 首启引导 → 主界面 → 空状态 | 引导标题/跳过入口；网关总览、网关已关闭、六页导航；「尚未导入任何 AI 工具账号」 |
| `02-nav` | 六页导航逐页截图 | 每页标题（API 资产管理 / Agent 接入与号池调度 / 网关路由观测与决策链路 / 操作审计日志 / 系统设置与客户端环境）；设置分区「常规与外观」；回账号页可逆 |
| `03-gateway` | 网关启动 → 停止 | 网关运行中/已关闭状态词；本机地址 `http://127.0.0.1:8187/v1` 完整可见；启停按钮互换 |
| `04-interface` | 接口切换三档 | OpenAI/Responses 地址带 `/v1`，Anthropic 为根地址且无 `/v1`；三件套标签与秘钥说明文案 |
| `05-copy` | 复制反馈、秘钥显示/隐藏、重新生成确认框（取消） | 点复制后「已复制」；显示↔隐藏切换；重新生成警告文案 |
| `06-import-fake-token` | 导入弹窗 + 假 token | 三种导入方式与「手机上不可用」说明；空提交被「请粘贴有效的 Token 或 JSON 凭据」拦下；假 token 提交报错且弹窗保留、不崩溃 |
| `07-dark-largefont` | 深色 + 1.3 倍字体逐页截图 | 每页标题仍可达；布局靠截图核查截断/重叠 |
| `08-back` | 返回键 | 导入弹窗按返回关弹窗回主界面（硬断言）；设置页按返回截图留证；重拉起后状态一致 |

本地跑（需自备模拟器/真机 + 已装 Maestro）：

```bash
adb install -r -g app.apk
bash scripts/run-maestro.sh normal          # 或 dark-largefont
# 单跑一个 flow：
maestro test flows/03-gateway.yaml
```

## 脆弱点说明

- **WebView 文本定位**：Qwitch 是 Tauri WebView，Maestro 靠 Android 无障碍树
  里的 DOM 文本定位。文本节点拆分方式、aria-label 是否暴露都可能随前端改版变化；
  文案改名会直接让对应 flow 失败——这是有意的回归信号，改文案时同步改 flow。
- **同名文本**：「启动/关闭」在网关总览卡与底部浮动状态条各一份，
  「复制」在本机地址与秘钥行各一份，用 `index` 按 DOM 顺序区分（功能等价或
  前提为局域网访问关闭）；导航的 `API`/`Agent` 与页面内容同名，
  用 `below` 相对定位钉在网关状态条下方。坐标兜底（六等分列中心、y≈95%）
  写在 `02-nav.yaml` 注释里，未作为默认路径。
- **纯图标按钮**：「重新生成」只有 aria-label，`05-copy` 里整段是可选校验
  （`runFlow when visible`），不作硬门禁。
- **短暂反馈**：「已复制」只显示约 1.6 秒，断言紧跟点击、截图在断言之后；
  模拟器卡顿可能错过窗口误报，重跑一次再下结论。
- **语言钉扎**：中文断言依赖 per-app locale 生效；若 01 截图是英文界面，
  说明 WebView 语言没跟上，需改走应用内语言设置后再跑。
- **导入默认项**：默认工具/导入方式随插件启用状态变化，06 显式点「凭据粘贴」；
  若默认工具不支持粘贴会失败，属真实可用性问题。假 token 提交可能触发上游
  网络校验，报错耗时不定（等待 30 秒）；若任意 token 都被当有效导入，flow 失败即发现。
- **返回键语义未定义**：前端无显式 Android 返回处理，08 对设置页只截图留证
  不硬断言，实际行为以首跑截图为准，再决定是否钉成基线。
- **网关探活**：网关监听模拟器自身 `127.0.0.1:8187`，runner 主机 curl 不到，
  启停只做 UI 状态断言，不做主机侧 HTTP 探活。
- **截图时机**：已关系统动画并用 `extendedWaitUntil` 等文案出现，
  但 WebView 首帧/字体加载仍可能让截图偶发空白，artifact 里的
  Maestro 层级快照可区分是真空白还是截图时机问题。

## 安全声明

- 不含 Qwitch 源码、签名密钥、真实账号凭据或全局秘钥。
- flow 中唯一凭据形态字符串是假 token `fake-token-for-test-000`。
- 不进入 OAuth 登录、不开启局域网访问；秘钥「显示」后不截图，
  artifact 中只有掩码。下载的 APK 与运行产物已在 `.gitignore` 中排除。
