# LensLock 调研报告

> 记录为 LensLock（系统相机 `com.apple.camera` 的 custom firmware 插件）做运行时调研得到的结论与实现决策。
> 设备：iPhone 15 Pro（`iPhone16,1`，iOS 17.3.1，roothide）。调研方式：`icli probe` 加载框架后用
> `_methodDescription()` 导出类信息，转储文件在 `~/Library/Caches/ll_*.txt`（不在项目里）。

## 1. 转储文件索引（Caches）

| 文件 | 内容 |
| --- | --- |
| `ll_all.txt` | `CUCaptureController`、`CAMViewfinderViewController`、`CAMCaptureCapabilities`、`CAMUserPreferences`、`CAMCaptureGraphConfiguration`、`CAMModeAndDeviceCommand`、`CAMCaptureCommandContext`、`CAMCaptureEngineDevice` |
| `ll_dump.txt` | `CAMFullscreenViewfinder` |
| `ll_pv.txt` | `CAMPreviewViewController`、`CAMViewfinderView`、`CAMTopBar` |
| `ll_ui.txt` | `CEKBadgeTextView`、`CEKBadgeView`、`CAMInstructionLabel`、`CAMZoomButtonPlatter`、`CAMZoomButton`、`CAMBadgeTray` |
| `ll_zoom.txt` | `CAMZoomControl`、`CAMFocusLockBadge`、`CAMControlDrawer` |
| `ll_avdev.txt` | `AVCaptureDevice`、`AVCaptureFigVideoDevice`（AVFoundation） |

查缓存的方法：`shell_run` 执行 `bash -c "cd /rootfs/var/mobile/Library/Caches && sed 's/\\n/\n/g' ll_xxx.txt | sed -n '/^in CLASS:/,/^in NEXT:/p'"`。
`_methodDescription` 包含整条继承链，只读目标类自己的那一段。

## 2. 镜头锁定（已实现，`Sources/LensControl.m`）

- 镜头切换由 `AVCaptureFigVideoDevice` 根据回退列表与切换行为决定。锁定时把回退列表置空，并把切换行为改成
  `Restricted` 且无条件（枚举值 2 / 0），倍率成为唯一决定因素：`<1x` 超广角、`1x~3x` 主摄、`≥3x` 长焦。
- Hook 点：`setFallbackPrimaryConstituentDevices:`、`_setFallbackPrimaryConstituentDevices:`、
  `setPrimaryConstituentDeviceSwitchingBehavior:restrictedSwitchingBehaviorConditions:`（设备）；
  `setPrimaryConstituentDeviceSwitchingBehaviorForRecording:…`、`startRecordingToOutputFileURL:recordingDelegate:`（`AVCaptureMovieFileOutput`，录像期间生效）。
- 解锁时恢复相机请求的设置，但去掉超广角回退 → 自动微距永久关闭；
  `CAMViewfinderViewController _shouldShowAutoMacroButtonForGraphConfiguration:` 返回 NO，
  `CAMAutoMacroButton` 的 `setHidden:`/`setAlpha:`/`layoutSubviews` 让小花按钮彻底不可见。
- 解锁→锁定时对 `videoZoomFactor` 做 ±0.0002 的微调，绕过相等判断，让 3x 处的主摄裁切立即切回真长焦。
- 会话恢复：`UIApplicationWillEnterForegroundNotification` / `DidEnterBackground` 与
  `CAMViewfinderViewController _handleApplicationWillEnterForeground:` 都重新锁定（含锁屏相机）。

## 3. 倍率条上推手势

### 3.1 相关类与成员

`CAMZoomControl`（`UIControl` 子类，倍率条）：

- 触摸跟踪：`beginTrackingWithTouch:withEvent:`、`continueTrackingWithTouch:withEvent:`、
  `endTrackingWithTouch:withEvent:`、`cancelTrackingWithEvent:`（自己处理点按、长按与拖动，不是靠 action）。
- 转盘：`isShowingZoomDial`、`_setZoomDialEnabled:animationDuration:`、`_zoomDialVisibilityTimer`。
- 外观：`_buttonPlatter`（胶囊底盘）、`_zoomButton`、`_dialClippingView`、`_buttonMaskView`、
  `orientation`、`setOrientation:animated:`、`layoutSubviews`。
- 自带 `hitTest:withEvent:` 与 `gestureRecognizerShouldBegin:`（只影响挂在它自己身上的识别器）。
- `_isEligibleForSwipeDownToDismiss`、`_isEligibleForZoomFactorLabelTaps`：系统自己的手势判定。

`CAMViewfinderViewController` 持有系统滑动手势：

- `_swipeUpGestureRecognizer`（UISwipe，上滑开控制抽屉）、`_swipeDownGestureRecognizer`、
  `_cameraRollSwipeUpGestureRecognizer`（UIPan，底部上滑进相册）、`_previousModeGestureRecognizer` / `_nextModeGestureRecognizer`（左右切模式）、
  `_zoomPinchGestureRecognizer`、`modeSelectorGestureRecognizer`（UILongPress）。
- 创建入口：`_createVerticalSwipeGestureRecognizersIfNecessary`、`_createCommonGestureRecognizersIfNecessary`。
- 这些识别器没有显式 delegate（控制器自己不实现任何 `gestureRecognizer:*` delegate 方法），
  UIKit 会回退到识别器所在视图的 `gestureRecognizerShouldBegin:`。

`CAMFullscreenViewfinder`（抽屉状态）：`isControlDrawerExpanded`、`_isControlDrawerPresentedModally`、
`controlDrawer`（`CAMControlDrawer`，`expandedControl` 非空即有展开控件）、`setZoomControlVisible:animated:`、
`zoomControl`、`badgeTray`、`_badgeFontStyle`、`orientation`。

录像状态：`CAMViewfinderViewController isRecording`。

### 3.2 决策

- 不新增手势识别器，直接 Hook `CAMZoomControl` 的四个跟踪方法：
  触摸落下记为「待定」；手指在**竖屏坐标系**（父视图坐标）向上移动超过 4pt 且偏离竖直 ≤30° 时接管；
  横向或向下则原样交给系统（保留点按切倍率、长按/横拖开转盘）。
- 阻尼 0.4、上限 16pt；录像中阻尼 0.08 且不切换；转盘已打开或抽屉打开时不启用。
- 跨 28pt 门槛：锁图标用 `-[UIImageView setSymbolImage:withContentTransition:]` +
  `[NSSymbolReplaceContentTransition replaceDownUpTransition]` 做 replace 过渡并轻触觉；退回再切回再震。
- 松手：`usingSpringWithDamping:0.72`、0.35s 回位；过门槛则 `LLSetLensLocked(!locked, YES)` 并弹胶囊提示。
- 拦截系统上滑：在两个「创建手势」方法之后，给 `_swipeUpGestureRecognizer`、`_swipeDownGestureRecognizer`、
  `_cameraRollSwipeUpGestureRecognizer` 装一个代理 `LLSwipeVeto`，只实现 `gestureRecognizer:shouldReceiveTouch:`，
  其余经 `forwardingTargetForSelector:` 转给原 delegate；当上推可用且触摸起点落在倍率条范围内时返回 NO。
- 常驻小锁：一个 `UIImageView`（`lock.fill`，白，60%），插在倍率条**下方层级**（`insertSubview:belowSubview:`），
  位置由 `_buttonPlatter`（或 `_zoomButton`）`convertRect:toView:` 得到的胶囊矩形决定，底部距胶囊顶 9pt；
  推动时图标随条上移并从条后浮出（透明 + 0.6x 缩放 → 完整）；解锁时切到 `lock.open.fill` 再淡出。
- 横持时图标与提示按 `CAMZoomControl.orientation` 旋转（`LLRotationForOrientation`）。
- 胶囊提示：复用 `CAMFocusLockBadge` 类新建实例，从系统徽章复制 `_fillColor`、`_contentColor`、
  `_textAttributes`、`_textInsets`，放在 `CAMFullscreenViewfinder` 顶部居中（徽章托盘下方），
  0.2s 淡入、停 1.0s、0.3s 淡出。

### 3.3 待设备验证

- 触摸落下时系统是否立刻显示转盘（若是，`isShowingZoomDial` 会在接管前变 YES，需要改为只在按下时判断）。
- `_swipeUpGestureRecognizer` 挂在哪个视图上、代理安装后是否仍然生效。
- `orientation` 枚举值与旋转映射（1 竖屏 / 2 倒置 / 3 左横 / 4 右横）是否与倍率数字一致。

## 4. 最近对焦提示

### 4.1 调研结论

- AVFoundation（`ll_avdev.txt`）没有任何「被摄物距离」的公开或私有 API。与对焦相关的只有：
  `lensPosition`（0.0 = 该镜头最近对焦位置，1.0 = 无穷远）、`isAdjustingFocus`、`focusMode`、
  `isFocusedAtMacro`、`autoFocusRangeRestriction`、`minimumFocusDistance`（私有，`long`，单位 mm）。
- 因此「超广角 20mm、广角 200mm、长焦 600mm」按各镜头的**最近对焦距离**理解：被摄物近于该距离时镜头无法合焦，
  自动对焦会把镜头停在最近端，即 `activePrimaryConstituentDevice.lensPosition ≈ 0.0`。
- 判定：`lensPosition ≤ 0.03` 且 `isAdjustingFocus == NO` 持续 0.6s；录像中抑制。每 0.25s 在主线程轮询一次。
- 调试通知：`/debug.near` 把镜头位置设为 0.0，`/debug.far` 设为 0.8，`/debug.reset` 恢复自动对焦；
  `/debug.hint.on|off|auto` 强制/关闭/自动切换提示。

### 4.2 徽章复用

- `CAMViewfinderViewController`：`_focusAndExposureLockBadge`（`CAMFocusLockBadge`）、
  `_updateFocusAndExposureLockBadgeAnimated:`、`_focusAndExposureLockBadgeTypeForCurrentState`、
  `_shouldHideFocusAndExposureLockBadgeForGraphConfiguration:`。
- `CAMFocusLockBadge`：`CEKBadgeTextView` 子类，`focusLockType`、`_updateText`；
  `CEKBadgeTextView`：`_text`/`_setText:`、`_textAttributes`、`_textInsets`、`fontStyle`、`contentSizeCategory`、
  类方法 `_textAttributesForContentSize:fontStyle:`、`_defaultTextInsets`；`CEKBadgeView`：
  `_fillColor`、`_contentColor`、`_fillCornerRadius`、`drawRect:`、`sizeThatFits:`。
- 徽章由 `CAMBadgeTray` 统一排版：`visibleBadges`（位掩码）、`setVisibleBadges:`/`setVisibleBadges:animated:`、
  `_badgeMap`（类型位 → 徽章）、`focusLockBadge`、`badgeViewDidChangeIntrinsicContentSize:`。
- 决策：Hook `_updateFocusAndExposureLockBadgeAnimated:`，先让系统按自己的状态渲染；若系统此刻不显示徽章
  （类型为 0）而处于最近对焦状态，则从 `_badgeMap` 里找出该徽章对应的位（值等于徽章实例的键），
  通过 `setVisibleBadges:animated:` 把位补上，并把文本换成提示；Hook `CAMFocusLockBadge _updateText`
  在覆盖期间固定输出提示文本，系统任何重绘都不会把它改回「AE/AF 锁定」。
  Hook `CAMBadgeTray setVisibleBadges(:animated:)`，覆盖期间把位重新或进去，防止其他徽章更新时把它挤掉。
- 找不到位（徽章尚未创建）时退化为直接 `hidden = NO`、`alpha = 1` 显示在托盘位置。

## 5. 构建 / 调试约定

- 构建：`apelin_project_build`（Debug 定义 `APELIN_CONFIGURATION_DEBUG`，注册 Darwin 通知调试入口）。
- 日志：`os_log` 子系统 `wiki.qaq.lenslock`，类别 `tweak`；`apelin_log_read` 读取。
- 查看状态：`notify_post -n wiki.qaq.lenslock/debug.state`；切换锁定：`…/debug.toggle`。
- `Symbols` 框架弱链接（iOS 17 才有），所有符号过渡调用包在 `@available(iOS 17.0, *)` 内。
