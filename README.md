# 焦点稳定 FocusSteady（iOS）

照着 DulaTrackPro AI X 的思路做的 iPhone/iPad 原生 App：**划框标出主体 → 自动全程跟随 → 消除抖动 → 批量导出 → 前后对比**。

纯原生实现，只用系统框架（Vision / AVFoundation / Core Image / Photos），没有第三方依赖，也没有订阅和内购。

## 功能

| 能力 | 状态 |
| --- | --- |
| 相册批量导入视频（一次最多 20 条） | 已完成 |
| 首帧划框标出跟随主体，或自动识别人物/人脸 | 已完成 |
| Vision 时序跟踪，目标全程锁定 | 已完成 |
| 全局运动估计 + 轨迹平滑 + 裁切重投影防抖 | 已完成 |
| 主体跟随模式：窗口贴着主体走，主体始终在画面中 | 已完成 |
| 批量队列：多条视频顺序处理，逐条显示进度 | 已完成 |
| 前后对比：左原始 / 右成品，同步播放 | 已完成 |
| 处理完自动存入相册，保留原分辨率 | 已完成 |

## 处理原理

分两遍扫描，和桌面级稳定器的思路一致：

**第一遍（分析，约占总耗时 45%）**
1. 把帧缩到 640 宽，用 Vision 的 `VNTranslationalImageRegistrationRequest` 得到相邻帧的平移量；
2. 用灰度平均差对位移方向和幅度做校验 + ±1 像素细化，避免"位移方向理解反了导致抖动被放大"；
3. 若标记了主体，用 `VNTrackObjectRequest` 逐帧跟踪，记录主体中心；
4. 累积位移得到内容轨迹 `P`，做居中滑动平均得到平滑轨迹 `S`。

**第二遍（渲染，约占总耗时 55%）**
1. 按原分辨率重新解码（合成时已经把旋转方向摆正，全程不用再处理横竖）；
2. 防抖模式下，裁切窗口偏移 = `P - S`：窗口沿平滑轨迹走，高频抖动被抵消，偏移量天然有界；
3. 跟随模式下，窗口中心 = 平滑后的主体位置，主体被锁在画面中部；
4. 按偏移量反推所需放大倍数（纯防抖最大 1.35×，跟随最大 1.8×），并把窗口夹紧在画面内，保证**不出现黑边**；
5. Core Image 重投影 + 裁切，AVAssetWriter 按原分辨率写 H.264（码率按分辨率动态计算），音频原样透传。

## 构建：拿到 IPA

本机是 Windows，没有 Xcode 工具链，所以走 GitHub 的 macOS runner 出**未签名 IPA**。

仓库：https://github.com/linyonghui528-prog/FocusSteadyiOS

- 推到 `main` 会自动触发构建，产物在 Actions 的 Artifacts（`FocusSteady-unsigned-ipa`）；
- 构建成功后，工作流还会把 IPA 推到 `ipa-artifact` 分支，不登录也能取；
- 构建失败时，错误日志会被推到 `ci-logs` 分支的 `ci-log/errors.txt`。

产物是 **未签名 IPA**，不能直接双击安装，需要自己签名：

- 用 Sideloadly / ESign / AltStore 等工具，登录自己的 Apple ID 签名后侧载；
- 免费开发者账号签名有效期 7 天，过期需重签；付费账号 1 年；
- 首次运行需要在「设置 → 通用 → VPN与设备管理」里信任开发者证书。

如果有 Mac，也可以直接用 Xcode 打开 `FocusSteady.xcodeproj`，选自己的 Team 真机运行。

## 已知限制（照着原软件做，但没做到同等的部分）

1. **只做平移式防抖**，没有估计旋转/滚转。手持大幅度甩镜头时，画面会有轻微"转"的残留抖动；原软件的"地面真值引擎"应当是带旋转模型的。
2. **没有卷帘快门校正**，快速摇镜时果冻效应会保留。
3. **跟随模式的正居中是折中的**：主体越靠画面边缘，需要的裁切越多。为了不吃掉太多画质，放大倍数封顶 1.8×，超出部分只做到"尽可能靠近中心"，不会硬把主体怼到正中。原软件在这块给用户的观感更好。
4. **没有实时预览处理中的画面**，只有进度条；对比是在处理完之后做的。
5. **处理速度取决于机型**：4K 素材在 A15 上大约是 1:3~1:5 的时长比（1 分钟视频约 3~5 分钟），1080p 明显更快。
6. **音频不做处理**，只透传；没有降噪、没有音量归一。

## 目录结构

```
focussteady-ios/
├── .github/workflows/build-unsigned-ipa.yml   # macOS runner 出未签名 IPA
├── FocusSteady.xcodeproj/                     # 工程 + 共享 scheme
├── FocusSteady/
│   ├── FocusSteadyApp.swift                   # 入口
│   ├── AppModel.swift                         # 队列、导入、串行调度
│   ├── VideoJob.swift                         # 单条任务模型
│   ├── ContentView.swift                      # 主界面
│   ├── JobRowView.swift                       # 队列行
│   ├── SubjectMarkView.swift                  # 首帧划框 / 自动识别
│   ├── CompareView.swift                      # 前后对比
│   ├── CompositionFactory.swift               # 方向归一化 + 合成/读取输出
│   ├── MotionEstimator.swift                  # 全局运动估计（含方向校验）
│   ├── GrayFrame.swift                        # 灰度校验用的小图
│   ├── SubjectTracker.swift                   # Vision 主体跟踪
│   ├── FocusPlanner.swift                     # 轨迹平滑 + 裁切方案
│   ├── FocusEngine.swift                      # 两遍扫描主流程
│   ├── PhotoLibrarySaver.swift                # 存相册
│   └── Info.plist
└── scripts/build_unsigned_ipa.sh              # 归档 + 打未签名 IPA
```

## 下一步可以加的

- 旋转/滚转估计（换成单应性配准，把旋转分量也纳入平滑）
- 处理中的逐帧预览
- 导出参数（分辨率、码率、帧率）可选
- 转角/推拉等复杂运镜的"自适应构图"增益曲线
