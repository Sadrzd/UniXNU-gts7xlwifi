# FIX-ROUND2：扬声器/CSPL、传感器、旋转重置、相机、USB3

日期：2026-12-20。第二轮代码级深挖，未推送、未刷机、未改第一轮文件
（`FIX-ROUND1.md`、`scripts/build-draft.sh`、`docs/menu/unixnu.toml` 的 vsync120 实验项、
`package/BacklightProbe.cpp` 的 INTF2 修复均未动）。

本轮实际代码改动只有两处小改（见 §6 diff 摘要），其余五项的真正瓶颈都在
固件提取 / FastRPC / GPU 侧二分 / 真机验证，代码层已基本就位，硬改只会引入风险。

一个贯穿五项的事实：仓库内 `docs/menu/unixnu.toml`（periph15）和 `board.toml`
的 kernel_args 里**都没有** `t970-audio` / `t970-sensors` / `t970-camera` / `t970-usb`
参数——这些参数是真机上 addon/菜单注入的（README 记的 main7 配置：
`t970-adsp=2 t970-audio=32`、`t970-sensors=243`、`t970-camera=513`、`t970-usb=5`）。
所以下面所有"改参数实验"都要改真机菜单或 addon，不是改仓库文件就能生效。

---

## 1. 扬声器音量低 / CSPL

### 现状

- 四颗 CS35L41（I2C 0x40..0x43，GPIO I2C 主机，`package/T970Audio.cpp:15-18`）：
  OTP boot、errata、trim 解包、DSP_A consumer、48 kHz、PLL 都已初始化，
  **明确写了 "No amplifier firmware (CSPL) is loaded"**（:18）。
- 增益压了多少：`AMP_GAIN_PCM` 代码 n = n+0.5 dB。默认 **12 = 12.5 dB**
  （`package/T970Audio.cpp:1583-1588`，audio14 起；combo7 时 6 被评"good, just a bit quiet"），
  三星安卓跑 **17 = 17.5 dB**，但那是在 CSPL 限幅器后面。没有 CSPL 时留 5 dB 余量，
  这就是"比安卓 quieter"的全部原因（README:19、porting.toml:162-165 一致）。
  `t970-audio-gain=N`（0..20，>20 钳到 20）可覆盖，写寄存器在 :393
  （`AMP_GAIN 0x6c04`，bits 9:5）。
- 数字音量路径是通的：HAL 插件 `hal/T970AudioPlugIn.c:180-193` 把 iOS 音量映射成
  -60..0 dB 平方曲线，经共享页 `out_volume_mdb` 给内核，内核写 `AMP_DIG_VOL 0x6000`
  （`package/T970Audio.cpp:1402-1407`）。所以小音量档位细腻度没问题，缺的只是顶格的 5 dB。
- 已有保护替代品：VPBR brownout 保护按安卓 live dump 值开启（:347-350，
  `0x6404=0x02005206`，阈值 2.687 V），boost 开（:373-393 一带），
  400 Hz 高通（:952-955，bit 2048 关）——没有 CSPL 时靠这些兜底。
- `proprietary-files.txt`（16 行）：GPU 6 个、Wi-Fi 7 个、ADSP 1 个，
  **没有 CSPL 条目**，也没有 SLPI 条目（传感器固件同样没登记，见 §2）。

### 缺什么 / 从哪提取

CSPL 是跑在 CS35L41 Halo DSP 上的固件 + 调音数据。安卓侧通常在
`/vendor/firmware/` 下，文件名形如 `cs35l41-dsp1-spk-prot.wmfw` +
`cs35l41-dsp1-spk-prot.bin`（四颗功放可能共用一份、靠左右声道区分，
也可能有 per-amp 的 tuning bin）。**本仓库没有任何证据确认这台 T970 上的
确切文件名**，不能凭惯例写进 proprietary-files.txt（格式要求 SHA-256，
编造哈希会让构建校验误报）。提取步骤（真机 TWRP/adb）：

```sh
adb shell ls /vendor/firmware/ | grep -iE 'cs35|cspl|wmfw|cirrus'
adb shell 'ls /vendor/etc/firmware/ 2>/dev/null | grep -iE "cs35|cspl"'
# 找到后 pull 到 .cache/firmware/audio/，算 sha256，再登记 proprietary-files.txt
```

加载路径也要新写：CS35L41 的 DSP 固件加载走寄存器窗口（DSP1 固件写
`0x38000` 一带的 XM/YM 内存 + `DSP1_CFG`/`MPU` 序列，Linux 侧是
`cs35l41.c` + `wm_adsp` 框架）。本仓库的 amp 初始化（:319-440）目前
完全没碰 DSP 内存窗口，`kErrata` 表里 `{XM_ACCEL_PL0,0}` 等只是清零。
这是一个独立的 bring-up 阶段（类比 audio A1/A2），不是小改。

### 能修的 / 已修

- 已修（文档）：文件头注释还写着旧默认增益 6，与代码默认 12 不符，已改（§6）。
- **不建议**直接把默认增益抬到 17：没有 CSPL 限幅，17.5 dB + 全幅低频内容
  有打坏扬声器的风险，作者留 5 dB 是有意的。真机实验可以阶梯试
  `t970-audio-gain=14` → `15`，听失真/破音并看 `[audio]` 行的
  amp IRQ 状态（`t970_audio_stats[14]` 一带记录了运行中读的 IRQ1_STATUS），
  但这必须真机听测，不能代码层拍板。

### 验证方法

1. 真机提取 CSPL 文件清单（上面命令），确认文件名/大小/哈希后登记。
2. 增益阶梯实验：同一首歌、iOS 音量顶格，gain 12/14/15 对比响度与破音，
   记录 `[audio]` 行 peak/IRQ；出现破音或 amp 保护触发即回退。
3. CSPL loader 写好后：gain 17 + CSPL 与安卓同曲目对比响度。

---

## 2. 传感器假数据

### 现状

- 芯片型号**有确切记录**：LSM6DSO 加速度计/陀螺仪、AK09918 磁力计、
  VEML3328 光感（主+副），`package/T970Sensors.cpp:5-8`（来源：三星内核源码
  LineageOS android_kernel_samsung_sm8250），porting.toml:193 inputs 一致。
  仓库 `dts/` 里没有传感器节点（DTS 不描述它们）。
- **关键纠正 Gemini 的 I2C 轮询方案：芯片不在 APPS I2C/I3C 总线上**
  （:5-6 明说）。它们挂在 SLPI 的 SSC 传感器中枢后面（qcom,ssc@5c00000），
  安卓也只能通过中枢访问。APPS 侧没有任何物理通路能直读 LSM6DSO，
  I2C 轮询方案在此硬件上不成立，不要做。
- 现有实现已经走得很远：SLPI 经 PAS 12 启动（:9-13），GLINK/IPCRTR/QRTR 通，
  QMI sensor service 400 已宣告（README:24，`t970-sensors=243` 真机验证），
  SSC protobuf API 在 `package/T970Ssc.c`，SUID survey 查
  accel/gyro/mag/ambient_light/registry/device_orient/proximity/pressure
  （:400，`askSuid()` :403-412）。
- 卡点确切：SM8250 的 SSC 传感器驱动跑在 "sensorspd" user PD 里，
  安卓用 sscrpcd 经 **FastRPC**（fastrpcglink-apps-dsp，apps SMMU streams
  0x541-0x543）启动它，它还要经 FastRPC 反向调用读 APPS 侧的 registry 和
  JSON 配置（:19-21）。没有这一步，hub 可能不实例化任何物理传感器——
  main7b 实测：accel SUID lookup 被 ack、SSC result 0，然后什么都没有
  （:398-399 注释）。
- 假数据路径：bit 32 synthetic gravity（:26-30、fakeLoop :782-806），
  默认 hold portrait，bit 512 每 8 s 循环四方向，`t970-sensors-fake=1..4` 固定方向。
  HID 侧（加速度计 0x20/0x73、orientation 0x20/0x8a、gyro）已通，
  locationd/backboardd 跟随（README:24）。真实样本一到假数据自动让位
  （fakeLoop 里 `gRealSamples` 检查，:795）。
- SLPI 固件 `slpi.mbn`（slpi.mdt+.bNN squash，:10）同样**没登记在
  proprietary-files.txt**，默认路径 `/private/var/ngpu/firmware/slpi`
  （`t970-sensors-fw=` 可改）。

### 缺什么

FastRPC 客户端 + sensorspd 启动 + registry/JSON 反向文件服务。这是三件套：
1. FastRPC over GLINK（fastrpcglink-apps-dsp 通道已在 GLINK edge 里，:12），
   SMMU streams 0x541-0x543 路由（类比音频 0x1801 的 bypass bank 手法）；
2. sscrpcd 等价物：把 sensorspd PD 拉起来（PD 的 ELF 在 SLPI 固件里还是
   APPS 侧 `/vendor/lib/rfsa/` 需要真机确认）；
3. registry 服务：安卓 `/vendor/etc/sensors/`（或 persist 的 sns registry）
   的 JSON 配置经反向调用喂给 hub。
   替代探路：survey 里有 "registry" SUID（:399），若它存在，配置也许能
   经 QMI 写、绕开 FastRPC——这是现有代码留的探针，值得先看 main7b 之后
   的 `[sensors]` 日志里 registry 有没有出现。

### 能修的 / 已修

代码层没有确切安全的小改可做：FastRPC 是大阶段；假数据路径已完备且
自动让位。本轮只做了与旋转相关的限频开关（§3、§6），对真实数据同样生效。

### 验证方法

1. 看现有 boot log `[sensors]` 行：SUID survey 结果里 registry 是否出现、
   accel 是否只有 ack 无样本（确认卡点仍是 registry/FastRPC）。
2. 真机提取：`ls /vendor/lib/rfsa/adsp/`（sensorspd 位置）、
   `ls /vendor/etc/sensors/`（registry JSON），登记 proprietary-files.txt
   （含 slpi.mbn 本身）。
3. FastRPC 阶段完成后：`t970-sensors=243`（level 3+bit16+bit32+bit64+bit128
   = 3+16+32+64+128=243）下 `t970_accel[0]` 样本计数增长、倾斜平板
   x/y/z 变化、假数据自动停。

---

## 3. 旋转重置

### 现状

- 已知记录：main5 时 fake gravity 8 s 循环在 ~60 s 内把 UI 转起来，
  **第一次 90° 转动就重置了平板**（`package/T970Sensors.cpp:778-780` 注释）。
  README:24/29："rotation currently triggers a GPU-side reset under
  investigation"、"UI rotation can reset the SoC (being bisected)"。
  porting.toml:129：GPU page fault 已不再冻系统（hangcheck 重启 CP、
  Turnip BO 回收补丁），但 "a UI rotation re-layout still resets the SoC
  and is being bisected"。
- 默认锁竖屏的实现：就是 fake gravity 默认 hold portrait
  （fakeLoop :784-785：无 bit 512 且无 `t970-sensors-fake` 时 fixed=1）。
  没有别的锁——真实传感器数据一旦通了，方向会直接跟随。
- 方向判定本身有迟滞：主导轴 >700 mg 且领先另外两轴 >300 mg 才切换
  （orient() :446-449），45° 斜持不会来回翻。每次切换都打
  `[sensors] orientation -> ...` 日志（:456 改版后行号顺延），
  `t970_orient[0..3]` 记录当前方向/切换次数/sink 调用/最后切换 ms，
  BootLog `[sensors hid]` 行会带出（package/BootLog.c:1757-1758）。
- 已有隔离开关：`t970-sensors-fake=1..4` 固定任一方向（测单个方向的
  re-layout 是否重置）、bit 512 循环（复现）、不带 bit 32 则完全无方向源。

### 缺什么

重置在 GPU 侧 re-layout（AdrenoMetal/Turnip 交换链重建一带），
本仓库的传感器代码只是触发源。二分需要真机 + GPU 侧日志
（`[gpu]`/`[direct]` 行、hangcheck 记录），代码层能加的只有
"控制触发节奏"这类二分辅助。

### 能修的 / 已修

已修（§6）：新增 `t970-sensors-orient-hold-ms=N`（默认 0=关，行为不变）：
方向变化限频到每 N ms 至多一次，被抑制的变化打一次日志（不刷屏）、
不锁存（hold 过后样本仍判定该方向则照常发送），开机第一次变化永不抑制。
用途：区分"单次转动就重置"还是"连续 re-layout 叠加才重置"——
设 hold=5000 后若单转仍重置，问题在单次 re-layout 本身；
若不重置了，问题在叠加/竞态。逻辑已用独立小模拟验证
（默认关全通、首变不拦、抑制不重复打日志、hold 后补发）。

### 验证方法

1. 复现基线：`t970-sensors` 带 bit 512（循环）确认重置仍发生，记 boot log
   最后 `[sensors] orientation ->` 与 `[gpu]` 行。
2. 单方向：`t970-sensors-fake=2`（landscape left）开机即横屏，
   看是开机 re-layout 就重置还是运行中转动才重置。
3. 限频二分：bit 512 + `t970-sensors-orient-hold-ms=5000`，
   看 `[sensors] orientation -> ... held` 日志与是否仍重置。
4. 以上都需真机；重置后读 winre 持久日志（BootLog）。

---

## 4. 相机 App 用不上

### 现状

- 硬件链已通到用户态：前摄 S5K4HA RAW10 + 自动曝光连续采集
  （`package/T970Camera.cpp`，C5a bit 256，combo11a 实测 13.1 fps、
  66 帧 0 timeout，docs/camera-notes.md:196-198），
  `T970Camera` IOService + user client（C5b bit 512），
  `tools/t970cam` 命令行取帧工具（C5c）。
- CoreMediaIO 扩展 `tools/t970camerad/t970camerad.m`（560 行）已写完：
  provider/device/stream、1280x720 与 1640x1232 两种格式、CPU debayer
  GRBG→420v、stage bits 回报内核。main5b 真机验证（`t970-camera=513`）：
  两个身份都启动、注册，**mediaserverd 已连接**（d=0x1f），
  但**从未请求过 stream**：FaceTime 黑屏且无摄像头切换
  （docs/camera-notes.md:224-228）。
- 根因确切：CMIO 设备只能是 external camera（AVCaptureDeviceTypeExternal、
  position unspecified），内置前/后摄位置来自 mediaserverd 的默认 H9 ISP 设备；
  系统镜像里没有任何 App 声明 `NSCameraUseExternalDeviceType`
  （camera-notes.md:226-228）。Camera/FaceTime/控制中心只用内置摄像头。
- C6b 探针已在源码里：daemon 内 `-p` 参数跑 AVFoundation 枚举 +
  AVCaptureSession 自采 6 s 并写 BMP（t970camerad.m:14-20），
  用来证明"App 路径"本身通不通。camera-notes 未记录 C6b 真机结果，
  即这一步还没验证（或验证了没记）。
- C7 计划已写明（camera-notes.md:235-238）：重签名 mediaserverd +
  LC_LOAD_DYLIB 注入小 dylib，hook BWFigCaptureDeviceVendor 把
  front+builtInWideAngle 映射到我们的 CMIO 设备（类比蓝牙重签名 bluetoothd
  的既有手法）；备选是模拟 AppleH9CamIn（大得多）。

### 缺什么

1. C6b 真机结果：AVFoundation 能否枚举到 external 设备、session 能否出帧。
   这是 C7 和第三方 App 方案共同的前置证据。
2. 第三方 App 方案缺：一个声明 `NSCameraUseExternalDeviceType` 的
   AVCapture 预览 App + 签名/trust 注入（仓库有 ad hoc 签名 + trust.json
   的既有流程，scripts/build-t970cam.py / build-t970camerad.py 可参照），
   以及它在 iPadOS 17 上的 TCC 相机授权路径。代码量不大，但**没法在
   本机验证**（无 iOS SDK 构建环境证据、无真机），写出来也只是未验证草案，
   本轮不写，避免留一堆不能编译的代码。
3. C7 的 mediaserverd hook 需要先逆向 CMCapture 里
   BWFigCaptureDeviceVendor 的符号/偏移（dyld shared cache），属上游级工作。

### 能修的 / 已修

本轮无代码改动。确切下一步是跑 C6b 探针拿证据，再决定 C7 还是先做
第三方预览 App。

### 验证方法

1. 真机 `t970-camera=513` + camerad addon 带 `-p 25` 启动，
   读 `[t970 camera c5]` 行 p 字段（stage bits：1 started/2 listed/
   4 ours listed/8 input/0x10 running/0x20 first frame/0x40 BMP/0x80 done）
   和 /private/var/log/t970camerad-avf.bmp 是否有画面。
2. C6b 通了之后：第三方 App 或 C7 二选一推进；FaceTime 能选到
   "T970 Front Camera" 即 C7 成功标志。

---

## 5. USB3 只到 HS

### 现状

- QMP USB3/DP combo PHY（0x88e8000）初始化代码完整：
  `drivers/QcomDwc3/QcomDwc3Sm8250.cpp:150-189` superSpeedInit()——
  MAX77705 CCPinStat 判方向、COM TYPEC_CTRL 选 lane、USB3_MODE、
  生成表 kQmpUsb3Init（140 写，scripts/gen-qmp-sm8250-usb3.py 从 Linux 生成）、
  PCS status 轮询。失败码记 `t970_dwc3_stats[32]`（-1 无 MUIC、-2 CC 方向
  无效、-3 映射失败、-4 时钟失败、-5 PCS 未就绪，2=成功），
  PCS 状态 [33]、CC/reverse [34]、LTSSM 状态位图 [36]/当前值 [37]
  （diag 采样 :496-499，需 bit 2）。
- **关键发现：真机在用的 `t970-usb=5` 根本没开 SuperSpeed。**
  位定义（:50-51、package/T970UsbProbe.cpp:3）：bit0=run(1)、
  bit1=SuperSpeed(2)、bit2=sampling(4)、bit3=no SMMU(8)、bit4=invert lane(16)。
  5 = run+sampling，**不含 bit1**。bringUp 里
  `gSuperSpeed = (gOptions & 2) && superSpeedInit()`（:427），
  不带 bit1 就直接走 HS（DCFG 钳 HS :397）。README:17 的
  "USB 3 PHY up but the link trains at high speed" 说的是另一条路径：
  CDC 调试控制台的 `t970-ss=1`（QcomXnuUsbDebug，porting.toml:276，
  PHY 到 step 104 但链路只训到 HS）。DWC3/Apple 栈这条路的 SS
  可能从未在真机上试过（docs/usb-plan.md:383-405 只记了 t970-usb=1/5 的 HS 结果，
  main7 枚举 480 Mb/s）。
- 供电侧已就位：T970UsbProbe.cpp:35-59 给 QMP 轨上电
  （core 1.2 V、vdd 0.912 V），失败自动降 HS。
- 已知风险点（usb-plan.md:266-268）：无 redriver，某一方向 SS 失败时
  看 `samsung,cc_dir` GPIO 65；lane 方向可 bit4 反转实验。

### 缺什么

一次真机实验：`t970-usb=7`（run+SuperSpeed+sampling）+ USB3 线连 Mac，
看 stats[32] 是否为 2、LTSSM 位图 [36] 走到哪些状态、Mac 侧枚举速率。
若 PCS 就绪（[32]=2）但链路仍 HS，再试 `t970-usb=23`（+invert lane）
排除方向选反；若 [32]=-5（PCS 未就绪）则查 QMP 表/时钟/供电。
代码层没有确切可改的 bug——初始化序列与 Linux qmp_combo 对齐，
没证据前改表是瞎猜。

### 能修的 / 已修

本轮无代码改动（菜单文件是第一轮的，不动；且真机参数不在仓库菜单里）。
实验参数组合已明确：7 → 不行再 23。

### 验证方法

1. `t970-usb=7 t970-qud-retry=1` 开机，USB3 线连 Mac，
   读 `[dwc3]`/`[dwc3 d]` 行：opt、stats[32..34]、ltssm、seen 位图；
   Mac 系统信息看枚举速率（480 Mb/s vs 5 Gb/s）。
2. 两个插头方向各试一次（CC1/CC2）；一方向通一方向不通指向 lane 选择。
3. `t970-usb=23` 复测排除方向反转。

---

## 6. 本轮代码改动 diff 摘要

| 文件 | 改动 | 安全性 |
|---|---|---|
| `package/T970Sensors.cpp` | 新增 `t970-sensors-orient-hold-ms=N`（默认 0=关）：orient() 方向变化限频，被抑制变化打一次日志、不锁存、首变不拦；文件头注释同步 | 默认行为与改前逐字一致；仅显式设参时生效；逻辑独立模拟验证通过 |
| `porting.toml` | sensors area findings 追加一条 orient-hold 记录（仓库 AGENTS.md 要求代码改动同步 porting record） | 纯记录；toml 解析验证通过 |
| `package/T970Audio.cpp` | 文件头注释默认增益 6→12，与代码（:1584）一致，注明 CSPL 余量 | 纯注释 |

未改：第一轮全部文件、增益默认值、传感器假数据逻辑、相机/USB 代码。
未做：推送、刷机、完整构建（无主仓库 checkout/UEFI/trust cache，见第一轮报告）。

## 7. 五项下一步（按性价比）

1. **USB3**：真机改参数 `t970-usb=7` 一次实验，零代码，可能直接通 SS。
2. **相机**：跑 C6b 探针（`-p 25`）拿 AVFoundation 出帧证据，决定 C7/第三方 App。
3. **旋转**：fake 循环复现 + 单方向 + orient-hold 三组真机二分，定位 GPU 侧。
4. **扬声器**：真机提取 CSPL 文件清单登记；增益 14/15 阶梯听测（可选）。
5. **传感器**：真机提取 sensorspd/registry 清单；FastRPC 三件套是独立大阶段，
   先看 registry SUID 是否出现再决定路线。
