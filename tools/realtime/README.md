# Mimi 实时操作实验

[原生单窗口点击与 V2 配对评测](../../docs/architecture/realtime-vision-v2.md)

这个入口单独运行，沿用 Mimi 的请求构造、麦克风采集、CUA 适配器、接管状态和 V4.5 光标动画。主 Agent、发布版语音开关和 VIP5 训练保持原样。关闭实验进程即可退出。

[播放 Mimi 光标轨迹演示](Mimi-Pointer-V45.mp4)（10.25 秒）。前 4.5 秒为原速，随后以 3 倍放大、0.4 倍速回放。画面用 V4.5 Sweep 05 原版渲染器和模拟移动、点击事件生成。目标虚线为演示标记。视频编码为 60 fps，实机帧率尚未测量。

从本地打开 [回放页](replay.html) 可切换原速、[两倍移速](Mimi-Pointer-V45-2x.mp4)、[每秒五次点击](Mimi-Pointer-V45-5cps.mp4) 和慢放。高速档按每次移动 100 ms、停留 100 ms 合成，用于观察密集轨迹，不代表模型调用吞吐量。

## 在本机运行

从仓库根目录使用 Python 3.11 或 3.12。默认只在本机生成练习靶，不访问模型，也不操作真实桌面。

```sh
python3.12 -m venv .local/realtime-env
source .local/realtime-env/bin/activate
python -m pip install -r tools/realtime/requirements.txt
export PYTHONPATH="$PWD/backend:$PWD"
python -m tools.realtime
```

打开 [实验台](http://127.0.0.1:18764/)，点击“执行一次”。页面内按 Esc 接管，恢复后须重新下指令。一次只接收一个浏览器会话。默认决策器直接使用靶心坐标，固定等待 160 ms，忽略指令内容，仅用于验证事件路径。切勿将命中率或耗时当成模型成绩。

## 切换到真实组件

- **文字与视觉**　在启动进程的环境里提供 `DEEPSEEK_API_KEY`，执行 `python -m tools.realtime --deepseek`。先用练习靶测请求和坐标。使用官方 `deepseek-flash` 别名，服务端具体快照未知。复用 `ProviderRoute` 与 `build_wire_request`，用会话级异步 HTTP 客户端处理可取消的 SSE，不修改同步 `stream_turn`。每次只接受一条完整且通过校验的 JSON 行，或以 stop 正常结束的单个对象。
- **VIP5**　使用 [Mimi-Live 固定源码](https://github.com/mor765504-gif/Mimi-Live/tree/da1a691e88b1bb84a2e93c284f475d9539ddff95)。按其 pyproject 安装推理依赖并将源码根目录加入 PYTHONPATH。无需启动训练。设置下列路径变量后运行。仅使用可信、已写完的本地训练快照，其优化器和 NumPy 状态需要完整反序列化。模型清单、配置摘要及可训练参数必须匹配。
- **原生 Mac**　加上 `--window PID WINDOW_ID`，只在指定的测试窗口内操作。沿用 NativeGuiRuntime 和 Mimi 私有 runtime/bin 下的 CUA Driver，可用 HERMES_CUA_DRIVER_CMD 指定已有安装。需要系统授予该驱动辅助功能和屏幕录制权限。浏览器会展示窗口截图，文字和图像会随请求发往 DeepSeek，包括尚未定稿的转写。仅在本人控制的电脑上使用，勿转发本地端口。选择无敏感内容的测试窗口，核对 Retina 坐标后再确认。每次点击、滚动或输入都需单独确认，超时 30 秒。Esc 只在实验页有焦点时生效，不能撤销已发给系统的输入。

```sh
export PYTHONPATH="$VIP5_SOURCE:$PYTHONPATH"
python -m tools.realtime --deepseek --vip5 "$CONFIG" "$ASSETS" "$CHECKPOINT" --device cpu
```

每次语音最多 30 秒，可手动结束或通过简单的能量阈值断句。单声道 Float32 PCM 按真实采样率重采样。CTC 临时转写保持 180 ms 后允许预推理，修订即取消；只有定稿匹配才可执行。口头停止词依赖识别，优先用接管按钮。页面按 250 ms 间隔轮询并过滤重复画面，每次决策和执行前另取帧。目标变化时丢弃动作，窗口尺寸变化时重新连接。每轮最多六次决策。动态窗口可能耗尽重试。当前用单窗口截图，不包含 Selkies 视频推流、全桌面导航或系统全局热键。

## 配对评测

用同一句“点击蓝色圆点”比较文字、录音。音频用最长 30 秒的单声道 PCM16 WAV，按录音节奏回放。命中数与请求轮数分开统计。出错、接管或未全部命中时返回非零。每轮可能因识别修订产生多个付费请求。

```sh
python -m tools.realtime --bench 10
python -m tools.realtime --deepseek --bench 10
python -m tools.realtime --deepseek --bench 10 --vip5 "$CONFIG" "$ASSETS" "$CHECKPOINT" --wav "$COMMAND_WAV"
```

JSON 输出逐轮结果与最近秩 P50、P95。首字和动作就绪从发起请求算起，语音首字和定稿从首块 PCM 算起。画面反馈包含执行后的 80 ms 等待和重新采集。整轮时间包含音频回放和反馈。各阶段可重叠。未观察到的指标留空。日志不含原始截图、音频或转写。命中判据只适用于练习靶，原生模式下模型报告完成仍需实际核对。

```sh
python -m unittest tools.realtime.test_realtime
node --test tools/realtime/pcm.test.mjs
```

无 VIP5 源码或 torch 时跳过流式状态测试。该测试使用小型合成网络验证实际状态类，未加载训练权重。HTTP 测试使用模拟响应，窗口测试使用替身驱动。

## F63 远程 V5 语音服务

本实验支持 [v5-live-A-2000 的独立 WebSocket 接口](V5-ASR.md)。先建立 SSH 转发，再从仓库根目录启动。用 `--asr-port` 代替 `--vip5`。默认语言是普通话，`--asr-language` 可选 zh、yue、en、ja 或 ko。

```sh
export PYTHONPATH="$PWD/backend:$PWD"
python -m tools.realtime --asr-port 18766
python -m tools.realtime --asr-port 18766 --bench 5 --wav "$COMMAND_WAV"
```

不带 `--deepseek` 时，语音来自远端真实模型，点击仍是本地固定练习靶。命中率无法说明识别正确率。添加 `--deepseek` 时中间结果也会触发预推理，定稿前禁止执行。语音定稿耗时从首块 PCM 开始统计，结束后等待时间从 Harness 处理结束标记开始统计，均含网络等待。
