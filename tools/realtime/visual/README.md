# 同机视觉点击测试 · 2026-12-17

本次使用同一台 Mac 上的原生 AppKit 靶窗。预先给出点击要求，不算语音、输入指令和初始化时间。两边各用一个命中热身，下一格首次出现在系统捕获的窗口帧时开始 60 秒计分。两轮分开执行，同一随机序列，见 [逐格记录](1217.csv)。只向秘秘模型提供测试窗口图像，位置编号和种子均不放入提示词。未更改模型参数。

| 60 秒 | 有效命中 | 靶窗内误点 | 平均 ms | P50 ms | P95 ms |
| --- | ---: | ---: | ---: | ---: | ---: |
| Mimi · 官方 deepseek-flash API + 本机 CUA | 35 | 0 | 1660.4 | 1550.7 | 2532.9 |
| 本机 Skydive · 当前配置 | 68 | 0 | 849.3 | 756.1 | 1392.0 |

两边各有 1 个窗口结束时未完成的目标，保留在 CSV 中，不计入命中均值。已命中的前 35 个位置完全相同，Skydive 在该子集平均 880.6 ms。其余 33 个位置仅 Skydive 完成。不能由单轮或方块命中率推断真实任务成功率。

- **起止点**　SCStream 按单窗口收帧，使用命中新方块中心颜色的第一帧的 SCStreamFrameInfo.displayTime，换算到 mach 主机时钟。终点是同一 Mac 的靶视图进入 mouseDown 回调时记录的 CACurrentMediaTime。测量包含画面获取、模型往返、执行和事件投递，不包含下一次刷新。不测物理显示器发光时间。两轮均值按命中的逐格耗时直接计算。P50 取统计中位数，P95 用最近秩。误点不重置计时器，靶窗外事件不可观测。
- **环境**　640×640 pt 无边框窗口，Retina 2×，16×16 网格，每格 40 pt。种子 5197396089148017326。相邻方块不重复。Mac 端使用 Mimi-Superagent ff3a454 的视觉请求和原生执行组件，加此测试适配。Cua Driver 0.62.1 使用 mcp --direct，单格单动作，1280×1280 原始截图缩放为 640×640，点击前重拍校验。只允许在当前测试进程的指定窗口内提交 click。未启用语音、通用任务循环、额外确认或原练习靶的模拟驱动。DeepSeek 服务端精确权重版本未知。Skydive 用当前配置接收一次连续点击的文字指令，未验证其速度档位。Skydive 先跑，秘秘后跑。两者的观察范围、网络和驱动实现不同。
- **光效**　Mimi 测试中 V4.5 Sweep 05 在旁边的独立窗口显示，靶窗回调记录按下时间后才触发。相邻实际落点连线属于可视化，未测指针连续轨迹或渲染帧率。Skydive 轮使用系统原有指针。原生窗口上方覆盖光效会被驱动判为遮挡，故使用并排窗口。
- **分段**　Mimi 的 35 次命中，从新格首帧至发起截图平均 298.7 ms（等待上次驱动调用返回），截图与准备 156.2 ms，模型请求至完整动作 840.7 ms，重新截图及校验 142.1 ms，调度至靶窗收到按下 222.8 ms。时间均含各段软件开销。模型段含网络，不能视为纯推理耗时。第 36 格有一次截止线附近的操作，未在计时窗口内命中。
- **范围**　第一次试运行在热身后遇到 Metal 零时间戳，整轮弃用。最终两次均使用上面的系统帧时钟。校准点按、热身和失败尝试都没有混入正式成绩。未测试冷启动、真实业务应用或端到端语音。参考 [OpenAI 官方演示](https://openai.com/index/meet-skydive/) 的视觉事件口径和网格。该视频的 276 ms 和 178 ms 来自其他环境，不参与本机比值。系统盘外的模型、访问凭证、私人桌面截图均未纳入此记录。

## 复跑

在仓库根目录使用已安装 tools/realtime/requirements.txt 的 Python 3.12 和 macOS 工具链。先执行下列命令。只使用受控测试窗口。请勿在录制过程中手动点击或并行操作其他应用。

```sh
export PYTHONPATH="$PWD/backend:$PWD"
OUT="$(mktemp -d /tmp/mimi-visual.XXXXXX)"
swiftc -O tools/realtime/MimiTarget.swift -o "$OUT/MimiTarget"
SEED="$(python -c 'import secrets; print(secrets.randbits(63))')"
echo "$OUT $SEED"
"$OUT/MimiTarget" "$SEED" > "$OUT/sky-board.jsonl"
```

启动 Skydive 文字会话，要求仅用鼠标连续点击网格中蓝色方块的中心，直到 60 秒结束，方块消失立即停止。手动停止会话，确认靶窗日志以 complete 结束。关闭任何遮挡靶格的窗口。若 165 秒内未完成，或按 Esc 退出，不能计分。

下一轮在另一终端配置相同的 PYTHONPATH 和 OUT，运行 `python -m tools.realtime.visual_test --serve --out "$OUT"` 并在隐藏提示中输入密钥。等本地套接字就绪后在原终端执行下列命令。模型请求按使用量计费。光效旁窗要求主屏有足够宽度。若驱动未被授权，先用原生系统流程处理权限。

```sh
python -m tools.realtime.visual_test --target "$OUT/MimiTarget" --seed "$SEED" --out "$OUT" --overlay
python -m tools.realtime.visual_test --summary "$OUT/sky-board.jsonl"
python -m tools.realtime.visual_test --summary "$OUT/mimi-board.jsonl"
python tools/realtime/visual/export_replay.py "$OUT/1217-replay.html"
```

最后一条命令导出本次固定日期的离线双栏回放。原始时间已转为相对毫秒，坐标为左上角起算的窗口点，行列从 1 开始。最后一格位置按同一种子重建。演示模板需要导出后打开。
