# 60 秒双峰实机计分 · 2026-12-17

使用 [5ed94c4](https://github.com/mor765504-gif/Mimi-Superagent/commit/5ed94c4d66d7d4faf49a3467819774177eb1c7e1) 的靶窗与 [721987c](https://github.com/mor765504-gif/Mimi-Superagent/commit/721987c6d3f413b16e37314ed9f7aacb0ca3e294) 编译的同版应用，后一个靶窗修正提交未改应用源码。主屏 3008×1692 pt，靶窗 640×640 pt，原点 (1184,526)。本次以 1280×1280 原生窗口帧运行。热身一次，从下一图首次可见计 60 秒。[逐击记录](dual60.csv) · [固定序列](dual60-order.csv)

## 实测路径

- 仅在绑定 MimiTarget 的 dual60 入口启用。DeepSeek Flash Responses 显式 none，模型每轮只决定是否发出无坐标的 click_blue_target()，也可返回 done。客户端收到完整调用才允许投递。
- [DualTarget.swift](../../../../../mac/Realtime/DualTarget.swift) 在请求期间处理同一实时帧。按亮蓝色分离唯一连通目标，去除外部背景并识别孔洞。以主轴初始化双中心迭代，估计两侧中心。把图像掩膜、估计的中心、孔洞和上一成功投递位置交给 [S→L→Q](../../../../../mac/Realtime/SpatialSolver.swift)。Q 采用 1152 列。模型与执行器均不读取靶窗的真值、序列或评分结果。求解失败没有全局坐标回退。
- 独立靶窗使用 V4 native 中 180 个双峰 B/D 试次，剔除 D 的前序锚点。固定种子 5197396089148017326，重排使相邻前景不重叠。只有命中才换图。靶窗负责计时及判分。抽取亮蓝目标和两侧的逻辑是此练习的专用适配，日常桌面未启用。
- 首次启动因热身编号 0 对应文件 1 的偏移错误，在首帧前退出，未启动模型。修复后用实机靶窗单独确认首帧，随后完成本轮。应用构建、签名、180 张掩膜离线落点检查、22 项 Python 计分回归均通过。

## 结果与边界

- 计分内 47 次有效点击、0 次误点、1 个未完成目标。47/47 均获得靶窗命中和可见变化。延迟均值 1232.92 ms，P50 1155.90 ms，P95 1831.63 ms。模型端从请求发出到完整动作就绪的 P50 为 1118.46 ms。该区间包含传输、服务和客户端解析。
- 47 次计分点击均携带双侧评分、历史和投影坐标。按输入时间匹配实际按下与 L1，动作编号唯一。实际坐标与 Q 输出的最大欧氏距离小于 0.000062 pt。提取与求解合计 P50 2.21 ms，与网络请求重叠。每次选中的侧与得分较大侧一致。
- 共 49 次 HTTP 200，推理 token 均为零。含热身及最后一次越过截止点的投递。第 49 次提交发生在截止后约 164 ms，系统按下在截止后约 191 ms，靶窗未计分。未实现评分截止与输入截止的原子联动。进程均已退出。
- 请求 48 次在计分内启动。后继提前推理尝试为 0，实际网络重叠没有观察到。每击仍需服务端一次判断。计分通过，跨轮并发未验证。
- 以旧 V4 同编号靶图的生成轴做事后分区对照，24 张 B 和 23 张 D 中共 30/47 次与此前 Skydive 选在同一侧。图形历史、前序落点不同，此数值不能作为新盲测。旧 16×16 网格 98 次成绩不能直接比较。

## 复现

在仓库根目录用 V4 数据包的 native 目录生成序列。Python 环境需包含 NumPy、SciPy、Pillow 和实时操作测试依赖。传给计分脚本的 app 与 target 都是可执行文件绝对路径。下列最后一条命令使用真实 API 和鼠标，须在授权练习时运行，密钥由现有有效租约提供，也可省略 --key-lease 交互输入。

```sh
python3 tools/realtime/visual/v4/dual60.py "$ROOT/native" "$work/frames"
swiftc -O tools/realtime/MimiTarget.swift -o "$work/MimiTarget"
sh mac/build.sh "$work/build"
PYTHONPATH=backend:. python3 -m tools.realtime.native_trials --app "$work/build/Mimi.app/Contents/MacOS/Mimi" --target "$work/MimiTarget" --dual60 "$work/frames" --effort none --seeds 5197396089148017326 --out "$work/results" --key-lease
```

应用 SHA-256 为 c925865ef8cbe31f1ef8431e28249d44bd6c3a5ab1705434d21e5e8e2f1cd487。靶窗 SHA-256 为 8b68e46e0b93a39847739690d9ab60ee7f3a1ea0b6085205ed8f109d7df219f5。
