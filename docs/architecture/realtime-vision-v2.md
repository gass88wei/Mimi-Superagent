# Mimi 原生实时视觉 V2

> 本页保留 V2 历史配置。当前原生入口、授权范围和计分规则请看 [实时视觉 V3](realtime-vision-v3.md)。

目标是在同一练习靶上拆分采集、编码、请求、点击与可见反馈的耗时。操作限于绑定的单个 macOS 窗口。PR37 基线固定为 `6cafb73`。下述配置和排程不证明真机提速、模型兼容或发布验收。

## 本机使用

在 Apple Silicon、macOS 14+ 上从仓库根目录运行。应用部署目标为 macOS 12，原生实时入口要求 14+。使用已准备好的 Swift SDK 和 Python 3.11+ 环境。

```sh
work=$(mktemp -d)
sh mac/build.sh "$work"
app="$work/Mimi.app/Contents/MacOS/Mimi"
target="$work/MimiTarget"
swiftc tools/realtime/MimiTarget.swift -o "$target"
open "$work/Mimi.app"
```

如需 WebP，构建前将 `MIMI_WEBP_DIR` 指向本地含兼容 arm64 的 `libwebp.7.dylib` 和 `libsharpyuv.0.dylib` 的目录。构建脚本按需打包，单选 webp 不会安装依赖。

1. 按系统提示允许录屏和辅助功能。在 Mimi 菜单选「实时操作」，选无敏感内容的窗口、画面档位，输入目标。保持目标窗口在其应用最前方。
2. 默认勾选「钥匙串记住 2 小时」。开始时，新密钥会存入当前用户的登录钥匙串。保持勾选并留空可复用，复用不续期。取消勾选后，输入的密钥仅本次使用，已存项仍保留。点「忘记」可删除已存项。
   每次读取都会检查有效期，过期后需重新输入。应用运行期间会安排定时清理。若在应用退出后到期，下次读取时才会删除过期项。
3. 核对画面上传与操作授权后点「开始」。默认最多一次，连续文字模式最多 30 秒、10 次。用户手动输入或从菜单接管时立即停止，剩余动作不再执行，恢复需重新授权。已投递的操作无法撤回。

普通 GUI 默认启用 Chat 工具调用，支持单击、双击、右击、滚动、拖动、移动指针、输入文字和按键。模型可用 `done` 或 `stop` 结束任务。流式响应以 `finish_reason=tool_calls` 结束后才处理动作。

`run_code` 是工具名，不是 API 端点。参数为 `code` 和简短说明 `description`。Mimi 只解析绑定窗口上的顺序调用，例如 `await window.click([120,80]); await window.typeText("示例");`。不支持分支、循环或任意脚本，不使用 `eval`，也未集成完整 PTC 引擎。

接口参考 DeepSeek Harness 固定版本的 [CUA 指引](https://github.com/deepseek-ai/deepseek-harness/blob/d87fa15ef2c744cab21b4684eb7bd3d882c36a39/packages/computer-use/cua/src/guidance.ts)、[PTC 注册表](https://github.com/deepseek-ai/deepseek-harness/blob/d87fa15ef2c744cab21b4684eb7bd3d882c36a39/packages/core/tool-registry-ptc/README.md)和 [DeepSeek 工具调用指南](https://api-docs.deepseek.com/guides/tool_calls/)。

「启动默认」沿用进程环境。快速、均衡、精细分别选 full JPEG 544、full PNG 640、full PNG 原尺寸，自适应选 adaptive PNG 640。档位只覆盖 POLICY、FORMAT、EDGE。

## 参数与观测

进程变量加 `MIMI_RT_` 前缀，矩阵臂省略前缀。选择「启动默认」且未设置环境变量时，实际配置采用下表各项的首值。

| 参数 | 取值 |
|---|---|
| FPS | 120、60、30、adaptive，配置值不代表实测帧率 |
| BUFFER | copy 独立复制、pool 复用自有内存、retain 最多保留一个采集缓冲，忙时走池 |
| POLICY | full、focus、hybrid、temporal、adaptive |
| EDGE / FORMAT | 0 原尺寸或 320–1280 / png、jpeg、webp、gif |
| QUALITY / PREENCODE | 85（1–100）/ 1 开、0 关 |
| API / DETAIL | chat、responses / auto、low、original |
| TOKENS / GRAMMAR / STREAM | 256、128、64、32 / json、compact、short / 1、0 |

首图始终为当前画面，模型坐标按首图像素中心映回源区域。执行前仍校验坐标、窗口绑定和授权。用 request_id 关联异步网络指标与同号 action_id，seq 标识帧。按单调秒分别计算编码至 Base64 完成、request 至 first_token 和 parsed 的差值。预编码可能早于决策，阶段不可直接相加，缺失指标留空。

- L1 为系统点击投递回执（ok/down）。
- L2 为独立练习靶记录的命中。
- L3 为按下后目标区域出现可见变化。运行时默认等待反馈，超时保留未知。画面变化本身不能证明命中。

## 验收

以下命令离线运行。矩阵每轮同种子轮换首臂，2–8 臂、1–10 轮，最多 80 次启动。默认只打印 NOT_RUN 计划。交叉实验接受 1–10 个不同种子，每四个种子平衡一次顺序。

```sh
export PYTHONPATH="$PWD/backend:$PWD"
bash mac/RealtimeTests/run.sh
python3 -m unittest tools.realtime.test_native_trials tools.realtime.test_vision_matrix tools.realtime.test_vision_crossover
python3 -m tools.realtime.vision_matrix --rounds 2 --arm POLICY=full --arm POLICY=full,EDGE=544,FORMAT=jpeg,QUALITY=85
python3 -m tools.realtime.vision_crossover --seeds 11 22 33 44
```

可选的跨进程租约测试使用真实钥匙串、随机 UUID 隔离的测试项和虚拟密钥，通过推进模拟时钟验证过期，无需等待两小时。

```sh
d=$(mktemp -d)
swiftc -module-cache-path "$d/cache" -swift-version 5 -target arm64-apple-macos12 -D MIMI_REALTIME -D MIMI_FRAME_TESTS mac/Realtime/KeyLease.swift mac/RealtimeTests/KeyLeaseTests.swift -o "$d/test"
"$d/test" --keychain-process-test
```

以下命令会实际操作练习靶并产生付费请求。使用新输出目录。仅 native_trials 和 vision_matrix 支持 `--key-lease`，需要有效的本机租约。省略时在交互终端隐藏输入。native_trials 直接执行，矩阵需显式加 `--execute`。原生每次上限 90 秒、240 动作。矩阵遇失败或无独立命中即停，接管后不重试。

```sh
python3 -m tools.realtime.native_trials --app "$app" --target "$target" --out "$work/native" --seeds 11 --key-lease
python3 -m tools.realtime.vision_matrix --arm BUFFER=copy --arm BUFFER=pool --execute --app "$app" --target "$target" --out "$work/matrix" --key-lease
```

冻结的 A/B/C/D 仅用点击协议做基准测试。要在同一练习靶上对照 GUI 工具模式，保持种子和画面配置一致，单独运行以下付费试验。输出独立保存，不计入四臂结果。

```sh
python3 -m tools.realtime.native_trials --app "$app" --target "$target" --out "$work/native-tools" --seeds 11 --key-lease --native-tools
```

| 配对臂 | 设计 |
|---|---|
| A | 原 visual_test.measure + run_live，PNG 640 |
| B | 原生采集与 URLSession，legacy37 提示词兼容，PNG 640，关闭预编码 |
| C | visual_test.measure + Swift RTModel，V2 JPEG 544、质量 85，无点击历史，关闭预编码 |
| D | 原生 V2 JPEG 544、质量 85，无点击历史，开启预编码 |

A/C 各限 160 次迭代。C 先解码基线 PNG。组间同时改变采集、传输或运行时，不能单独归因于编码。B 必须设置 `EDGE=640`，legacy37 严格要求源帧和唯一一张全幅 PNG 均为 640×640 像素。在已准备 visual_test 的交互终端给交叉命令追加 `--execute --app "$app" --target "$target" --out "$work/cross"`，按提示输入。

Files 仅用于 vision_probe 合成图片探测，远端兼容与清理未保证。仅共享脱敏汇总，不提交密钥、截图、目标文本或原始会话记录。

## 回退

接管并退出，按需点「忘记」。清除本次 MIMI_RT_* 配置，选择「启动默认」并重启。取消 MIMI_WEBP_DIR 后在新目录重新构建可移除可选库。复测 PR37 使用独立固定基线，保留 V2 失败记录。
