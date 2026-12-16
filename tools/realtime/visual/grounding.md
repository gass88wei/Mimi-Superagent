# 跨分辨率定位对照

保留 16×16 原基准。新模式不用网格线、行列提示或坐标吸附。每轮一个蓝色方块，热身 32 pt。之后每四个目标随机排列 4、8、16、32 pt，位置在窗口内部随机取整点。每次命中才推进，错误不重置计时。固定窗和移动窗分别使用独立于目标的窗口位置随机数流，同种子下目标相同。移动发生在两次目标之间。Mimi 只收到目标窗口图像，原点、答案和尺寸由靶窗单独记录。

## 历史校准

当前主屏读数为 3008×1692 pt，后备像素宽度 6016。旧记录没有逐轮保存显示器几何。假定当时使用相同主屏且 640 pt 窗口居中，窗口左上角为 (1184,526)。两轮 Skydive 的 68 和 98 个有效点击，各自都符合相同的屏幕坐标格点。分别检验 136 和 196 个轴坐标，最大残差均约 0.000445 pt，与 CSV 保留三位小数一致。

拟合限定屏幕左上角为零点，横纵等距，候选宽度为整数，步长至少 1 pt。取最大误差不超过 0.001 pt 的最粗匹配，若没有则仅给出最小残差候选。共同步长 47/18 pt 对应 1152×648。更细的整数倍格点也能符合旧样本。坐标编码、控制器缩放和模型图像尺寸可能不同，无法从落点倒推出视觉编码成本。

在仓库根目录运行以下离线命令可复算旧数据。

```sh
python3 -m tools.realtime.visual.grounding tools/realtime/visual/1217.csv --legacy-screen 3008 1692
python3 -m tools.realtime.visual.grounding docs/history/realtime-vision-v3-20261217/skydive-bc09982.csv --legacy-screen 3008 1692
```

## 实机对照方法

在同一台 Mac 按不同逻辑分辨率分别运行，记录实测屏宽和缩放。先比较固定窗和移动窗，再单独改变显示模式。若宽度为 2560 pt，固定 1152 列预测步长 2.2222 pt，固定物理点间隔预测仍为 2.6111 pt。检查所有点击，包括错误点击。原点移动后若仅屏幕绝对坐标保持格点，更支持屏幕级量化。工具输出两种预测的最大残差和自由拟合结果。只有足够多的不同落点才有解释价值。

```sh
swiftc tools/realtime/MimiTarget.swift -o "$target"
"$target" --check-layout
# Skydive 单独启动靶窗，仅将点击要求发给 Skydive
"$target" "$seed" --moving > "$out/sky-board.jsonl"
# Mimi 真实请求会消耗 API 用量，app 为 Mimi 可执行文件的绝对路径
PYTHONPATH=backend:. python3 -m tools.realtime.native_trials --app "$app" --target "$target" \
  --out "$out/mimi" --seeds "$seed" --grounding moving --key-lease
PYTHONPATH=backend:. python3 -m tools.realtime.visual.grounding "$out/mimi/round-1/board.jsonl"
PYTHONPATH=backend:. python3 -m tools.realtime.visual.grounding "$out/sky-board.jsonl"
```

固定窗分别改为 `--fixed` 和 `--grounding fixed`。使用新的输出目录。Mimi 默认原生采集，另跑 `--vision-edge 640` 时只改变编码长边，用 runtime 中的 image_width、image_height 确认。Skydive 的内部输入大小未受控。原基准不加新参数。每轮热身后计分 60 秒，按尺寸报告可见数、首击命中、实际尝试、点击数、完成数、未完成、首次中心误差中位数和命中耗时中位数。未跑满的轮次不出完整成绩。靶外点击不可观测。移动窗测单窗口坐标映射，不测后台隔离。

## 验证范围

本次完成 Mac 构建和签名校验、靶窗编译、400 个离线布局检查、22 个原生计分回归、合成首击错误与未完成场景及两轮旧数据拟合。未切换系统分辨率，未发起新的模型调用，尚无新模式实机成绩。撤销本次提交即可移除新增模式。
