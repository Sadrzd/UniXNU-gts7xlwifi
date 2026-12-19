# Gemini 修复评估（2026-12-20，Faiz 整理）
对话：https://gemini.google.com/app/6030401bfda0378e（额度当前 5%→10%、每周 0%→1%）

按性价比排序：
1. 构建门槛工程化：CI 预编译一键刷机包、固化 host patches + build.sh、UEFI 固件树单独发布。纯工程化，最划算。
2. 显示 120Hz + 亮度曲线：参数调整（DSI 时序/IOFBModes 宣告 120Hz；亮度线性值映射背光寄存器查找表），真机可测。
3. 旋转重置 + 传感器假数据：旋转疑 AdrenoMetal/Turnip 交换链重建或 cb0 FSR 锁存；先禁 GPU 合成软渲染隔离。传感器真数据需 FastRPC（难）；临时方案内核 I2C 轮询直读加速度计绕 SLPI。
4. 扬声器音量：从官方固件提取 CSPL 固件加载到 CS35L41，再逐步提 PCM 增益真机测失真。
5. mediaserverd VK 错误 + cb0 FSR 锁存 + USB3 只到 HS：底层驱动/PHY 校准，等上游为主。
6. 相机：内置 App 走 H9 ISP 私有路径几乎无解；短期做第三方 AVFoundation 外置相机 App 证明通路。

能自己动手的：120Hz/亮度、构建 CI、扬声器固件提取测试、旋转二分、传感器 I2C 轮询。
等上游的：FastRPC、Turnip FSR、相机内置适配、USB3 SS 训练。
第一步：先构建门槛 + 120Hz。
