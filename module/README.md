# 锁屏手势·原生版（KernelSU 模块）

纯 KernelSU 原生实现「锁屏界面双击空白处息屏」，**不依赖 LSPosed / Xposed**。
原理：root 守护进程直接监听触摸屏 evdev 事件，识别双击手势后向电源键设备注入 `KEY_POWER` 熄屏。

## 为什么需要它（官方机制 vs 第三方主题）

- 官方：设置 → 锁屏 →「锁屏双击亮屏与息屏」（`Settings.System: gesture_wakeup`）。SystemUI 在
  `NotificationPanelViewController$TouchHandler` → `KeyguardPanelViewInjector.onTouchEvent` →
  `DoubleTapHelper`（400ms 内第二击、位置偏差小于 doubleTapSlop）→ `onDoubleTap()` →
  `PowerManager.goToSleep()`。官方说明明确写了「仅在经典和无界主题的锁屏下生效」。
- 第三方主题（MAML，如「补全计划one」）：锁屏由 `AwesomeLockScreen` / `AwesomeLockScreenView`
  （`MamlView.onTouchEvent` → `ScreenElementRoot.onTouch`）渲染并消费触摸事件，事件到不了
  NotificationShade 的官方 TouchHandler；MAML 的锁屏外部命令（`LockScreenRoot.onCommand`）里也没有息屏命令，
  主题作者无法自行实现。所以第三方主题锁屏双击息屏失效。
- 本模块在输入层实现与官方等价的判定，对所有主题生效；并读取 `gesture_wakeup`，在系统设置里关掉该开关时自动不生效。

## 功能

- 锁屏界面双击空白处 → 熄屏
- 跟随系统设置「锁屏双击亮屏与息屏」（`gesture_wakeup`）：系统里关掉，本模块也自动不生效
- 顶部 / 底部防误触边距（默认 12dp / 24dp）
- 屏下指纹区域排除（自动探测 `gxzw_touch` 窗口区域，也可手动指定）
- 图案 / 密码 / PIN 输入界面（bouncer）不触发
- 「双击亮屏」的触摸唤醒自动忽略，不会出现刚点亮又被熄灭
- 仅亮屏且停在锁屏（`isKeyguardShowing=true`、未被遮挡）时生效
- 单实例守护进程，异常退出自动拉起，日志自动瘦身

## 安装

1. 把 `lsg-native-v1.0.0.zip` 放到手机
2. KernelSU / KernelSU Next / SukiSU 管理器 → 模块 → 从本地安装 → 选择 zip
3. 重启手机

> 设备需已 root（KernelSU 系）。已在 小米 17 / HyperOS 4.0（Android 17）实测通过。

## 使用

- **开关**：模块页点「执行」按钮，一键开启/关闭并显示状态（读取 `action.sh`）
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
| DOUBLE_TAP_MS | 400 | 两次点击按下的最大间隔（ms），与官方 DoubleTapHelper 一致 |
| TAP_MAX_MS | 260 | 单次点击最长按住时间（ms），超过算长按 |
| POS_TOL_DP | 40 | 两次点击位置偏差上限（dp） |
| MOVE_TOL_DP | 12 | 单次点击内允许抖动（dp） |
| UDFPS_EXCLUDE | 1 | 是否排除屏下指纹区域 |
| UDFPS_REGION | 空 | 手动指定指纹圆 `"cx,cy,r"`（屏幕像素），空则自动探测 |
| TOUCH_DEV / POWER_DEV | 空 | 手动指定设备节点，空则自动探测 |
| WAKE_IGNORE_MS | 800 | 触摸唤醒后的忽略窗口（ms） |
| DEBUG | 0 | 1 时日志记录每次点击判定细节，排查用 |

## 日志

`/data/adb/lsg_native/daemon.log`

## 卸载

KernelSU 管理器里移除模块并重启；残留配置可删 `rm -rf /data/adb/lsg_native`。

## 注意

- 与 LSPosed 版「锁屏手势」功能重叠，**建议二选一**：同时开启不会出错（息屏后本模块会因非 Awake 自动跳过），但没必要。
- 本模块通过触摸屏节点注入测试与真实触摸验证；不同机型/内核的触摸屏事件格式可能不同，若日志显示 `touchscreen not found` 可在配置里手动指定 `TOUCH_DEV` / `POWER_DEV`。
- 纯 root 方案无法像 Xposed 那样拦截触摸事件本身，双击空白处时系统仍会收到这两次点击（锁屏空白处点击一般无副作用）。
