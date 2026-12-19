# FIX-ROUND1 — 显示 120Hz/亮度 + 构建门槛：代码级深挖报告

日期：2026-12-20。范围：只读代码分析 + 新增本报告与 `scripts/build-draft.sh` 草案；
未改任何现有源码，未构建，未刷机，未推送。基线 commit `88b34f9`。
背景：Gemini 评估见 `GEMINI-FIX-PLAN.md`（优先构建门槛 + 120Hz/亮度）。
**本报告最重要的修正：Gemini 说的"改 DSI 时序/IOFBModes 宣告 120Hz"在本仓库不成立**——
这里没有 IOFBModes、没有 DSI 时序表、没有面板初始化序列；面板时序完全由仓库外的
UEFI GOP 决定，且代码内实测证据显示面板当前 TE 为 60Hz（见 §1.3）。120Hz 的真正
瓶颈在 UEFI/面板模式，不在 iPadOS 侧参数。

---

## 1. 显示链路现状

### 1.1 链路总览

```
UEFI (仓库外, Renegade edk2) 点亮 S6TUUM3 dual-DSI 面板, GOP framebuffer @0x9c000000
→ XNU: GopFramebuffer/NativeLegacyDisplay 接管 GOP 扫描内存
→ 合成器 swap: dpu-scanout=2 时 DPU 两条 pipe 直取合成器 surface (零拷贝),
否则 GPU copy (fb-gpu=1) / CPU copy 到 GOP 内存
→ vsync=<Hz> 软件定时器给合成器发 vsync 消息 + 宣告刷新属性
→ 亮度: package/BacklightProbe.cpp 经 DSI0/DSI1 command FIFO 发 DCS 命令
```

- 面板：S6TUUM3_AMSA24VU01 WQXGA 2800x1752，`dsi_cmd_mode`（command mode，
靠 TE 脉冲 + autorefresh 更新，不是 video mode 连续扫描），split over DSI0+DSI1
（`package/BacklightCore.h:5-7`，`porting.toml:94`）。
- 本仓库 DTS（`dts/gts7xlwifi.dts`）**没有任何 display/DSI/panel 节点**，只有
splash_region 保留内存（0x9c000000）。面板时序不在 DTS、不在驱动硬编码——
在 UEFI GOP 里（`board.toml` [firmware] 指向仓库外 `../firmware-t970`）。
- 驱动从不初始化面板：`NativeLegacyDisplay::start` 假设"面板已被固件 GOP 点亮"
（`drivers/GopFramebuffer/NativeLegacyDisplay.cpp:546` startVsync+startDirect，
:556-560 announcePoweredByFirmware 注释）。DPU pipe 是**运行时发现**的：
扫描 8 条 SSPP pipe，找 SRC0_ADDR 指向 boot 内存的活 pipe（:310-360），
只改源地址/stride 并 flush CTL（flip():388-396），不碰 INTF 时序、
不碰 DSI 控制器时序（BacklightProbe 只用 DSI command FIFO 发亮度包）。

### 1.2 `vsync=60` 是什么、解析在哪

纯软件节拍器，与面板真实刷新率无绑定关系：

| 位置 | 作用 |
|---|---|
| `board.toml:168`、`docs/menu/unixnu.toml:33,40` | 两处都写 `vsync=60` |
| `NativeLegacyDisplay.cpp:109-111` | `native_legacy_refresh_hz()` 弱符号，`PE_parse_boot_argn("vsync")` |
| `NativeLegacyDisplay.cpp:493-507` startVsync | hz∈[1,240] 才建 IOTimerEventSource，间隔 1e9/hz ns |
| `NativeLegacyDisplay.cpp:482-492` vsyncTick | 定时发 `native_legacy_vsync_notify`（原厂 type-5 消息），无硬件 vblank |
| `NativeLegacyDisplay.cpp:608-613` registerService | **hz>60 才**发布 IOMFBDisplayRefresh；=60 时不发布，render server 用自带 1/60 心跳 |
| `NativeLegacyDisplay.cpp:620-632` getRefreshAttributes | hz>60 时把 min interval 改成 1/hz；max 保持原厂 1/24（即宣告 24..hz 可变），`vsync-fixed=1` 时 max=min 锁死单一速率 |

结论：改 `vsync=120` 只会让合成器以 120Hz 节奏出帧并宣告 24–120Hz，
**面板若仍 60Hz TE，多出的帧只是被 autorefresh 丢弃/撕裂**，不会变 120Hz 显示。
但这条路代码已就绪（上限 240），是 120Hz 实验的"iPadOS 侧开关"，零代码改动。

### 1.3 面板真实刷新率：仓库内实测证据 = 60Hz TE，bootloader 还隔帧

`package/BacklightProbe.cpp:468-489`（v93/v94 真机测量，注释即证据）：

- INTF1（DSI0）`INTF_TEAR_AUTOREFRESH_CONFIG = 0x80000002`：autorefresh 开、
frame count=2，即**每两个 TE 脉冲更新一次**；"the panel's TE runs at 60 Hz"，
所以 bootloader 留下的状态是 **30 次/秒**更新（v93 实测 INTF 帧计数 30.1/s）。
- `t970_dpu_set_refresh()`（:475-489）在每次启动时（`alioth_backlight_probe`
:386-387 ← `package/LegacyDisplayProbe.cpp:969-970`）把该寄存器从
`0x80000002` 改写为 `0x80000001`（每个 TE 更新），且**只改这一个精确值**，
改前/改后记入 `native_t970_dpu[0]/[1]`，BootLog `[dpu]` 行输出（:425-466）。
即当前桌面实际是 **60Hz 面板更新**，与 vsync=60 恰好对齐。
- 注意：只写了 INTF1（DSI0，0x6b800+0x2b4），**INTF2（DSI1）没写**。
dual-DSI split 面板左右半屏各走一条链路；若 INTF2 的 autorefresh 也是
`0x80000002`，右半屏仍是 30Hz——这是现有代码的一个可疑不对称点，
`[dpu]` 日志行同时打印 te1/te2 两组寄存器（:461-465），真机日志可直接核对。
- `t970_dpu_wait_frame()`（:492-507）：GPU copy 前忙等 INTF1 帧计数变化
（250µs×80，上限 20ms），让 1.7ms 的 copy 落在两次面板更新之间防撕裂；
调用点 `drivers/GopFramebuffer/NativeGOPPresenter.cpp:224`。120Hz 下帧间隔
8.33ms，该等待逻辑仍成立，但超时统计口径要重看。

### 1.4 `dpu-scanout=2` 是什么、解析在哪（两处）

直扫（zero-copy）开关，值语义是"≥2 开"，不是档位：

| 位置 | 作用 |
|---|---|
| `board.toml:188`、`docs/menu/unixnu.toml:33`（注意:40 的 copy 条目**没有**此参数） | `dpu-scanout=2` |
| `drivers/ShengUfs/DpuWindow.h:204-214` dpuWindowBuildImpl | 解析 `dpu-scanout`（及 `dpu`）；给 display 的 apps_smmu context bank 装 stage-1 页表窗口（0x10000000 起，4 slot×32MiB），boot scanout 保持 identity 映射可回退；stream id 默认 0x820/0x821 |
| `NativeLegacyDisplay.cpp:310-313` startDirect | mode<2 或 SMMU 窗口未建（native_ufs_dpu_state 高位）则放弃直扫、回退 GPU/CPU copy |
| `NativeLegacyDisplay.cpp:57-64` | 直扫计数器 native_legacy_direct[14]：flips、latch 超 50ms 次数、fence 等待 ≥8ms 次数（注释已按 120Hz 帧预算标注）等 |

与刷新率的关系：直扫 flip 只是改 pipe 源地址 + CTL flush（:388-396），
latch 由面板 autorefresh 节奏决定，latchTimer 以 500µs 轮询 flush 位清零、
50ms 超时（:455-470 附近 latchTick）。120Hz 下 latch 应在 ~8.3ms 内完成，
现有 50ms 超时和计数器足够观测，不需改代码即可验证。

### 1.5 120Hz 需要改哪几处、风险

按依赖顺序（前两项不在本仓库，是硬门槛）：

1. **面板 120Hz 模式**：S6TUUM3 在安卓下支持 120Hz，但需要
面板初始化命令序列（gamma/时序/DSI 时钟）切到 120Hz 模式。当前 UEFI GOP
把面板留在 60Hz TE。本仓库无 UEFI 源码（board.toml [firmware] 指向
`../firmware-t970/tools/build-ipados.sh`），**这一步无法在本仓库完成**，
需要 UEFI 树或在 XNU 侧新写 DSI 面板模式切换（command mode 下发厂商
120Hz 初始化序列 + 改 DSI PHY 时钟 + INTF tear 配置，工作量与风险都大，
且厂商序列不在仓库内，要从安卓内核 dtsi 提取——注意许可/再分发边界）。
2. **TE 是否真能到 120Hz**：在安卓侧把刷新率切 120Hz 后
进 TWRP/UEFI，看 GOP 是否保持 120Hz TE；或读 `[dpu]` 行的 INTF 帧计数
速率（t970_dpu_timing_row 已能算 fps×10）。先证明 TE=120 再谈其余。
3. **`vsync=60` → `vsync=120`**：board.toml:168 与
docs/menu/unixnu.toml:33,40 三处。代码路径已支持（§1.2）。建议同时试
`vsync-fixed=1`（getRefreshAttributes:624-628）锁死 120，避免 render
server 在 24–120 间自适应降帧掩盖问题。命令行现长 880–912 字节，
上限 1023（README:49），加 `vsync-fixed=1`（+14）放得下。
4. **INTF2 autorefresh 对称处理**：t970_dpu_set_refresh 只写
INTF1（BacklightProbe.cpp:475-489）。若日志证实 INTF2 也是 0x80000002，
应同样改写（或先只记录不改，见 §4 第一批改动）。120Hz 下若 TE=120 而
autorefresh count=2，实际仍是 60 更新——这一项在 120Hz 实验前必须核对。
5. **帧预算**：直扫 fence 等待 ≥8ms 计数（native_legacy_direct[13]）、
latch 时长（[4]/[5]）、GPU copy 的 wait_frame 超时（native_t970_dpu[3]）
现成可用；120Hz 下合成+GPU 必须在 8.33ms 内出帧，A650 在 2800x1752
全屏合成能否跟上是未知数，可能表现为"宣告 120、实际 60/掉帧"。

风险：
- 面板模式切换若序列不对，可能黑屏/花屏且无串口日志（靠 BootLog 分区回读）；
必须保留可回退的菜单条目（docs/menu 现有两条 entry 正好一条实验一条回退，
但注意 copy 条目缺 dpu-scanout=2，回退条目行为与主条目不一致，见 §3.3）。
- vsync=120 而面板 60Hz：合成器双倍出帧，GPU/功耗翻倍、撕裂加重，
只能作短时实验，不能当默认。
- 旋转重置 SoC 的已知问题（README Known issues）与显示链路相关，
120Hz 实验期间应锁竖屏，避免变量叠加。

### 1.6 亮度曲线现状

结论：**没有"曲线"可调——iOS 侧给什么 DBV 就写什么 DBV，映射是恒等**；
Gemini 说的"线性值映射背光寄存器查找表"在这里不适用，因为 iOS 侧
IODisplayParameters 的 min/max 直接宣告为面板 DBV 范围。

- 范围：DBV 10（2 nits）..2047（420 nits），默认 1029（≈210 nits），
源自三星 candela_map_table_revA 的 bl_level 0/128/255 三个点
（`package/BacklightCore.h:13-22`）。HBM 高亮表未用（:14）。
- 写入：每次三条 DCS 长写 `68 19 20 00 14` → `51 DBV[7:0] DBV[10:8]` →
`53 20`（BacklightCore.h:9-12，`BacklightProbe.cpp:142-154` writeBrightness），
DSI0/DSI1 逐条发（非硬件广播，:7-9）。面板自带 smooth dimming（53 28）
未启用，驱动自己做 fade。
- iOS 接口：T970Backlight 伪装 AppleARMBacklight，publish IODisplayParameters
{min:10, max:2047, value:当前}（BacklightProbe.cpp:202-214）；
setProperties 收 `brightness` 后**仅 clamp 到 [10,2047] 就直通**
（:303-307），FadePeriod 换算成 ms（上限 5000），fade 以 16ms 定时器
**线性插值 DBV**（:234-248）。
- 因此"曲线"实际由 CoreBrightness 按 min/max 自行决定滑杆→DBV 的映射；
若体感曲线不对（低亮区太跳/高亮区太挤），可调点只有：
(a) 改宣告的 min/max（影响 iOS 映射两端，如 min 抬高避免最低档太暗）；
(b) 在 setProperties 与 writeBrightness 之间加一层 DBV→DBV 单调映射表
（需真机逐档测光或对照安卓 candela 表全表——全表不在仓库，只有三点）；
(c) fade 改非线性步进（纯观感，低风险）。
三者都需真机验证，本轮不建议盲改数值。

---

## 2. 构建流程深挖

### 2.1 从零构建缺什么（按 README Build 节 + 代码核对）

本仓库只是 device repo，**单独不能构建**。完整输入清单：

| # | 缺口 | 证据 | 能否自动化 |
|---|---|---|---|
| 1 | UniXNU 主仓库 checkout（upstream main，测试于 62be7bc），`unixnu.local.toml` 的 device 指向本仓库 | README:41 | 可脚本 clone+写配置；版本 pin 需人工确认（62be7bc 是测试点，非 lock） |
| 2 | host patches 三组共 6 个 patch 打到主仓库/AdrenoMetal/GopFramebuffer 子模块，并**提交+pin 子模块**（`unixnu build kernel` 会把子模块重置到 superproject pin） | README:43-44；docs/host-patches/{unixnu-main×3, adreno-metal-main×2, gop-framebuffer-main×1} | 打 patch 可脚本化（build-draft.sh patches）；commit+pin 需人工（涉及主仓库历史） |
| 3 | UEFI 固件树（Renegade edk2，`../firmware-t970`，GCC5 构建，FD 还要 wrap-raw.py 包装+安卓 selector） | board.toml [firmware]；README:45 UNIXNU_UEFI | **不能**：树不在仓库、无公开获取路径记录；只能作外部输入检查 |
| 4 | 平板固件 14 个文件 → `.cache/firmware/`（GPU 6、Wi-Fi 7、ADSP 1），带 SHA-256 清单 | proprietary-files.txt | 拉取需真机 TWRP adb；**校验可脚本化**（build-draft.sh check 已做） |
| 5 | `package/GpuFirmwareA650.c` 生成（gitignored） | README:34-35；scripts/gen-gpu-firmware-a650.py；build-adreno650.py:58-61 缺失即报错 | 可脚本化（依赖 #4） |
| 6 | GPU userspace addon `.cache/firmware/gpu/gpu.addon`（AdrenoMetal/Turnip 等，仓库外构建）+ Wi-Fi/蓝牙/音频 addon 链（scripts/build-t970-*.py 逐个往 addon 里加） | README:33；build-adreno650.py:98-105；build-t970-wifi-service.py / build-t970-bluetool.py 的 --addon/--trust 链 | 部分：addon 增补脚本在仓库内，但**初始 GPU addon 的来源/构建不在仓库** |
| 7 | owner trust cache（`--trust-cache`，缺失则菜单报 Compromised Data）；board.toml 已 pin 30 个 trust_cache_sha256 变体 | README:47；board.toml:134 | 不能分发（owner 私有）；只能检查存在+哈希比对 |
| 8 | `.cache/firmware/root-policies/`（SHNGROOT 签名策略，VerifiedRoot 用） | board.toml:29；scripts/build-root-policy-archive.py:5-6 | 不能：owner 策略文件，仓库外 |
| 9 | `UNIXNU_UNIQUE_CHIP_ID`（unique_chip_id="required"） | board.toml:229 | 只能检查环境变量 |
| 10 | IPSW 21H461 部件（kernelcache 等，board.toml [ipsw] 给了官方 URL+哈希，fetch 列表） | board.toml [ipsw] | 可脚本化下载+校验（Apple CDN 公开链接） |
| 11 | 工具链：Python（Python.org 构建需 SSL_CERT_FILE）、mtools（从 payload.img 取 kernel.macho）、交叉编译器（主仓库管理） | README:45,48 | CI 可装；本地 check 可探测 |
| 12 | ESP 部署：payload 512MiB、sda37、kernel.macho{,.adt} 拷贝、unixnu.toml 放置、命令行 ≤1023 字节 | README:48-49；board.toml [payload] | 拷贝可脚本化；**刷入/部署到真机不在本轮范围** |

另：`unixnu.lock` 只 pin 了 fetch 源（xnu/edk2/sm8250 等 10 个 commit），
不 pin 主仓库本身；`feeds.toml` 记录 vendored 驱动来源。CI 现状：
`.github/workflows/porting-record.yml` 只有一个上游文档校验 workflow，
**没有任何构建 CI**。

### 2.2 哪些能做成一键脚本 / CI

- **现在就能（纯仓库内）**：输入清单检查+固件哈希校验、命令行长度/两处参数
一致性检查、host patches 应用（幂等跳过已应用）、GpuFirmwareA650.c 生成、
IPSW 下载校验。已落为 `scripts/build-draft.sh`（check/patches/build/payload，
默认 check 只报告不构建；已实测 check 模式输出，见 §3.3）。
- **CI 能做但需私有输入**：完整 kernel/payload 构建依赖 #3/#6/#7/#8 私有件，
公开 CI 无法跑通；现实路径是 self-hosted runner 或本地一键脚本，
CI 只跑 check + 静态校验（patch 可应用性、toml 语法、cmdline 长度）。
**不要**把 trust cache/root policies/固件塞进公开 CI secrets 分发——
那等于再分发 owner 私有件与厂商固件，仓库现有立场是明确不分发
（README:33、proprietary-files.txt 头注、.gitignore 对 GpuFirmwareA650.c）。
- **不能自动化**：UEFI 树获取、GPU addon 初始构建、trust cache 生成
（make-owner-trust-bundle.py 在 UniXNU-fft，不在本仓库）、真机固件拉取。

### 2.3 build.sh 草案

`scripts/build-draft.sh`（本轮新增，未执行完整构建）：
`check`（默认，只报告缺口+哈希+cmdline 检查）/ `patches`（git am 三组
host patches，已应用则跳过，提醒手动 commit+pin 子模块）/ `build`
（check→patches→gen-gpu-firmware→defconfig→build kernel）/ `payload`
（build payload --trust-cache，部署步骤只打印 TODO）。环境变量：
UNIXNU_DIR / UNIXNU_UEFI / TRUST_CACHE / UNIXNU_UNIQUE_CHIP_ID / DRY_RUN=1。
永不刷机、永不上传。

实测（本机，2026-12-20）：`bash -n` 通过；`check` 正确报出全部缺口
（无主仓库、无 UEFI、无 trust cache、无固件等 22 项），并发现 §3.3 的
参数不一致。未跑 build/payload（输入不齐，跑也必然失败）。

---

## 3. 关键发现与不一致

### 3.1 120Hz 的真实瓶颈不在本仓库
面板 TE 当前 60Hz（BacklightProbe.cpp:468-471 实测注释），时序由仓库外
UEFI GOP 决定；本仓库无时序表可改。vsync 参数只是合成器节拍（§1.2）。

### 3.2 INTF2 autorefresh 未处理（疑似右半屏 30Hz）
t970_dpu_set_refresh 只写 INTF1（BacklightProbe.cpp:475-489）。
dual-DSI 面板两条链路各管半屏，INTF2 若同为 0x80000002 则右半屏隔帧。
`[dpu]` 日志已有 te2 寄存器输出，真机日志可证伪/证实——**先看日志再改**。

### 3.3 board.toml 与 docs/menu/unixnu.toml 启动参数不一致
check 脚本实测：menu 条目 912/898 字节，board.toml kernel_args 880 字节；
menu 独有 `cpufreq=4, log-gpu=1, t970-battery=1, t970-qud-resume=1,
t970-qud-retry=1, t970-wifi=4`，board 独有 `armcpu-diagnostics=1,
cpufreq=3, wallpaper-freeze=1`。且 menu 的 copy 条目缺 `dpu-scanout=2`，
menu 参数整体落后于 README 的 main7 状态（wifi 应为 6、无蓝牙/S Pen/
音频/传感器/相机参数）。哪份是真机在用的需作者/真机确认，统一前不要
拿 menu 文件做 120Hz 实验基线。

### 3.4 亮度无曲线层
恒等映射（§1.6）；"调曲线"实际是改宣告范围或新增映射表，都需真机测光数据。

---

## 4. 建议的第一批可提交改动（小而安全）

按"零风险→低风险"排序，每项独立可提交、独立可回退：

1. **文档修正**：README Display 行补一句现状（面板 60Hz TE、autorefresh
修正、120Hz 待 UEFI 面板模式），porting.toml:99 limits 已有
"120 Hz and brightness curve are not tuned"，与之对齐。纯文档。
2. **参数一致性**：确认真机在用参数后，统一 board.toml 与
docs/menu/unixnu.toml（§3.3），copy 条目补 dpu-scanout 或明确标注
为无直扫回退条目。改前需真机/作者确认哪份为准。
3. **build-draft.sh 入库**（本轮草案）：check 模式零副作用，先作为
构建前置检查工具；CI 加一个只跑 check 静态部分（cmdline 长度、
toml 解析、patch 文件存在性）的 job，不碰私有输入。
4. **INTF2 只读记录**：t970_dpu_set_refresh 旁只读记录 INTF2 的
autorefresh 原值进 native_t970_dpu 空位或新计数器（不写寄存器），
下一版日志即可判定 §3.2。只读，风险≈0。证实后再单独提交改写。
5. **vsync 实验条目**（不改默认）：menu 增加第三条实验 entry
`vsync=120 vsync-fixed=1`（其余参数与主条目一致），主条目保持 60。
仅在 §1.5 第 2 步证明 TE 可达 120 后才启用；在此之前只作占位需谨慎，
避免误选导致双倍出帧发热——可先不提交，等 TE 证据。
6. **亮度 fade 非线性（可选）**：fadeStep 线性插值改 ease-out，
纯观感、无硬件风险；但收益小，可与 (4) 同批或延后。

明确**不建议**第一批做：XNU 侧写面板 120Hz 初始化序列、改宣告
min/max 亮度范围、把 vsync 默认改 120、公开 CI 完整构建。

---

## 5. 必须真机验证的事项

以下结论代码分析无法替代，全部需要 SM-T970 真机（本轮未刷机、未验证）：

1. 面板 TE 当前是否确为 60Hz、INTF2 autorefresh 原值（读 `[dpu]` 日志行，
t970_dpu_timing_row 输出 te1/te2 与 fps）。
2. 安卓侧切 120Hz 后 UEFI GOP 是否保持 120Hz TE（决定 120Hz 路线是
"UEFI 改模式"还是"XNU 写面板序列"）。
3. vsync=120(+vsync-fixed=1) 时合成器实际出帧率、直扫 latch 时长、
fence 等待 ≥8ms 计数、撕裂/发热（native_legacy_direct 计数器）。
4. A650 全屏合成在 8.33ms 帧预算内能否跟上 2800x1752。
5. 亮度各档实际 nits（对照 candela 表三点 10/1029/2047），及滑杆体感曲线。
6. board.toml 与 menu 参数哪份是真机在用（§3.3）。
7. build-draft.sh 的 patches/build/payload 模式（需主仓库+UEFI+私有输入齐备
的机器；本轮只验证了 check 模式与语法）。
8. 旋转重置问题在 120Hz 实验期间是否复现（实验时锁竖屏隔离变量）。

---

## 附：本轮产出文件

- `FIX-ROUND1.md`（本报告）
- `scripts/build-draft.sh`（草案框架，check 模式已实测，完整构建未执行）
- 未修改任何现有源码；未推送。
