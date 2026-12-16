# 七种形状的落点对照 · 2026-12-17

[代码 fbcc3bc](https://github.com/mor765504-gif/Mimi-Superagent/commit/fbcc3bc35fd99b6fafbdd8f4f87d004e0e86e097) · [Mimi 坐标](mimi.csv) · [Skydive 落点](skydive.csv) · [离线交互图](shape-comparison.html)

每类六张，每张只有一个亮蓝目标。绘制画布边长 64、96、128 各两张，位置、方向和出现次序由固定种子生成。长矩形等形状只占画布的一部分。640×640 PNG 解码后的像素与对应 BGRA 输入逐张一致。两组都要求点击亮蓝区域内部并避开孔洞。

| 形状 | Mimi None | Skydive | 包围框中心 | 像素质心 | 最大边距 | Skydive 达到格点最大边距 |
|---|---:|---:|---:|---:|---:|---:|
| 正方形 | 6 | 6 | 6 | 6 | 6 | 6 |
| 长矩形 | 6 | 6 | 6 | 6 | 6 | 5 |
| L 形 | 6 | 6 | 0 | 0 | 6 | 2 |
| 圆环 | 3 | 6 | 0 | 0 | 6 | 2 |
| 月牙 | 6 | 6 | 0 | 6 | 6 | 3 |
| 非对称多边形 | 6 | 6 | 6 | 6 | 6 | 3 |
| 带孔按钮 | 6 | 6 | 0 | 0 | 6 | 0 |
| 合计 | 39 | 42 | 18 | 24 | 42 | 21 |

## 如何解读

Mimi 使用真实 DeepSeek Flash Responses、通用窗口工具和每图独立请求，42 次推理用量均为零，每次返回一个 click。按坐标判定，未向桌面发事件。第 6、12、29 张落入圆环内孔。Skydive 在前台连续操作真实 AppKit 靶窗，记录到 42 次窗口内按下，未记录额外的未计分输入。每击都换图，计分与是否命中无关。靶窗看不到窗外点击。两组观察范围、提示文本和状态不同。None 只适用于 Mimi。

Mimi 请求到动作就绪 P50 为 593.38 ms。Skydive 第一张包含启动输入时间，保留原值，另报第 2–42 张显示到按下 P50 为 592.79 ms。这两个区间不能直接比较。

所有 Skydive 坐标均符合旧实验的窗口内格点 13/9 + k × 47/18，84 个轴坐标中最大残差 0.000055 pt 以内。没有重新拟合参数。AppKit 浮点落点向下取整到覆盖的像素。距离变换使用最近背景像素中心的欧氏距离，非解析连续边界距离。三种几何方法直接获得真实目标掩膜，不能用来估计通用模型的目标识别能力。

- 先限制到格点，再找最大边距像素，命中该最优集合 21/42。实际边距除以格点最大边距的中位数约 98.8%。
- 先找所有最大边距像素，再将各像素中心投影到最近格点，实际落点属于候选集合 21/42。两种判断共同成立 18 次。
- 六个带孔按钮全部命中，六次都没有取得格点最大边距。结果不支持固定采用其中任何一条精确规则。无法区分内部语义模型、坐标回归、注意力机制或本地修正。不能据此证明自回归生成已被移除。

## 复现

使用 Pillow、NumPy 和 SciPy。密钥仅通过标准输入传入。付费调用加 --live，默认只检查输入。Skydive 需单独运行。靶窗使用预先生成的相同图像，数字 1 仅占用原有参数位置。路径使用绝对路径。

```sh
python3 tools/realtime/visual/shapes.py --render "$frames"
swiftc tools/realtime/MimiTarget.swift -o "$target"
swiftc -swift-version 5 -target arm64-apple-macosx14.0 -D MIMI_REALTIME -D MIMI_FRAME_TESTS mac/Realtime/{ToolCalls,Surface,Ingress,Model}.swift mac/RealtimeTests/ShapeProbe.swift -o "$probe"
"$probe" "$frames"
"$target" 1 --shapes "$frames" > "$boardlog"
python3 tools/realtime/visual/shapes.py --score "$boardlog" "$boardcsv"
python3 tools/realtime/visual/shapes.py --score "$probelog" "$probecsv"
```
