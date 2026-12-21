# 锁屏手势·原生版（lsg_native）

[![Release](https://img.shields.io/github/v/release/QQ1135424526/lsg_native?style=flat-square&label=release)](https://github.com/QQ1135424526/lsg_native/releases/latest)


纯 KernelSU 原生实现的「锁屏空白处双击息屏」，**不依赖 LSPosed / Xposed**，让第三方 MAML 主题（如「补全计划one」）也拥有与官方经典 / 无界锁屏一致的双击息屏体验。

## 背景：官方机制 vs 第三方主题

HyperOS 的「设置 → 锁屏 → 锁屏双击亮屏与息屏」（`Settings.System: gesture_wakeup`）只对经典 / 无界锁屏生效：

- 官方链路：`NotificationPanelViewController$TouchHandler` → `KeyguardPanelViewInjector.onTouchEvent` → `DoubleTapHelper`（400ms 内第二击、位置偏差小于 doubleTapSlop）→ `onDoubleTap()` → `PowerManager.goToSleep()`。
- 第三方 MAML 主题：锁屏由 `AwesomeLockScreenView`（`MamlView.onTouchEvent` → `ScreenElementRoot.onTouch`）渲染并消费触摸，事件到不了官方 `TouchHandler`；MAML 的外部命令里也没有息屏命令，主题作者无法自行实现。

本模块在**输入层**（evdev）做与官方等价的判定：守护进程监听触摸屏事件，识别双击后向电源键设备注入 `KEY_POWER` 完成息屏，因此对任意主题生效，并跟随系统 `gesture_wakeup` 开关。

## 功能

- 锁屏界面双击空白处 → 熄屏
- 跟随系统设置「锁屏双击亮屏与息屏」（`gesture_wakeup`）：系统里关掉，本模块自动不生效
- 顶部 / 底部防误触边距（默认 12dp / 24dp）
- 屏下指纹区域排除（自动探测 `gxzw_touch` 窗口区域，也可手动指定）
- 图案 / 密码 / PIN 输入界面（bouncer）不触发
- 「双击亮屏」的触摸唤醒自动忽略，不会刚点亮又被熄灭
- 仅亮屏且停在锁屏（`isKeyguardShowing=true`、未被遮挡）时生效
- 单实例守护进程、异常退出自动拉起、日志自动瘦身
- 双击间隔默认 400ms，与官方 `DoubleTapHelper` 一致

## 兼容性

- 需要 KernelSU / KernelSU Next / SukiSU / ReSukiSU 等 KSU 系 root 管理器
- 已实测：小米 17（25113PN0EC）/ HyperOS 4.0（Android 17），触摸屏 `/dev/input/event7`、电源键 `/dev/input/event2`
- 触摸屏 / 电源键设备节点自动探测；其它机型如未识别可在配置里手动指定 `TOUCH_DEV` / `POWER_DEV`

## 耗电

守护进程是**纯事件驱动**的：`getevent` 阻塞在触摸屏的 `read()`、shell 阻塞在 FIFO 的 `read()`，没有触摸时两个进程都在内核里睡眠，不轮询、不占定时器、不持唤醒锁。真机实测：

| 指标 | 实测结果 |
| --- | --- |
| 守护进程累计 CPU | 启动约 8 分钟总计 30ms（约 0.006%） |
| getevent 子进程累计 CPU | 0 ticks |
| 静置 20 秒前后 | CPU 与上下文切换增量均为 0 |
| wakelock | 无 |
| 网络 | 无 |

结论：**耗电基本可以忽略不计**；相反，双击息屏让屏幕更早熄灭，实际更省电。

## 安装

1. 前往 [GitHub Releases](https://github.com/QQ1135424526/lsg_native/releases/latest) 下载最新版 `lsg_native-<versionCode>-<version>.zip`（也可点页面顶部 Release 徽章直达）
2. KernelSU 系管理器 → 模块 → 从本地安装 → 选择 zip
3. 重启手机

## 使用

- **开关**：模块页点「执行」按钮，一键开启 / 关闭并显示状态（`action.sh`）
- **命令行**（`su` 后）：

```sh
CTL=/data/adb/modules/lsg_native/bin/lsg-ctl.sh
sh $CTL status                  # 查看状态
sh $CTL on / off                # 开启 / 关闭
sh $CTL restart                 # 重启守护进程
sh $CTL log 30                  # 查看最近 30 行日志
sh $CTL set TOP_DP=16 BOTTOM_DP=32 DOUBLE_TAP_MS=400   # 改参数并自动重启
```

## 配置

配置文件：`/data/adb/lsg_native/config.conf`（模块卸载后保留，可手动删除）

| 配置项 | 默认 | 说明 |
| --- | --- | --- |
| ENABLED | 1 | 总开关 |
| TOP_DP / BOTTOM_DP | 12 / 24 | 顶部、底部防误触边距（dp） |
| DOUBLE_TAP_MS | 400 | 两次点击按下的最大间隔（ms），与官方一致 |
| TAP_MAX_MS | 260 | 单次点击最长按住时间（ms），超过算长按 |
| POS_TOL_DP | 40 | 两次点击位置偏差上限（dp） |
| MOVE_TOL_DP | 12 | 单次点击内允许抖动（dp） |
| UDFPS_EXCLUDE | 1 | 是否排除屏下指纹区域 |
| UDFPS_REGION | 空 | 手动指定指纹圆 `"cx,cy,r"`（屏幕像素），空则自动探测 |
| TOUCH_DEV / POWER_DEV | 空 | 手动指定设备节点，空则自动探测 |
| WAKE_IGNORE_MS | 800 | 触摸唤醒后的忽略窗口（ms） |
| DEBUG | 0 | 1 时日志记录每次点击判定细节，排查用 |

日志：`/data/adb/lsg_native/daemon.log`

## 仓库结构

```text
.
├── module/                  # 模块内容（发布时打成 zip 根目录）
│   ├── module.prop
│   ├── customize.sh
│   ├── service.sh
│   ├── action.sh
│   ├── config.default
│   └── bin/{lsg_daemon.sh,lsg-ctl.sh}
├── module.yaml              # KernelSU Modules 元数据
├── assets/icon.png
├── .github/workflows/release.yml
├── LICENSE
└── README.md
```

## 发布新版本

1. 修改 `module/module.prop` 的 `version` 与 `versionCode`（必须递增）
2. 提交并推送 tag：

```sh
git tag v1.0.2
git push origin v1.0.2
```

3. GitHub Actions（`KernelSU-Modules/tools/actions/module-release`）会自动校验、打包并发布不可变 Release，KernelSU Modules 仓库随后自动收录新版本。

## 注意

- 与 LSPosed 版「锁屏手势」功能重叠，建议二选一（同时开启不会出错，本模块会因非 Awake 自动跳过）。
- 纯 root 方案无法像 Xposed 那样拦截触摸事件本身，双击空白处时系统仍会收到这两次点击（锁屏空白处点击一般无副作用）。
- 本项目为社区第三方模块，与小米 / HyperOS 官方无关。

## License

[MIT](LICENSE) © 2026 萬里qin
