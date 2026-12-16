# Mimi ASR WebSocket v1

一条连接传输一句话。客户端在 Mac 本机向 SSH 转发端口发送单声道 PCM。GPU 进程常驻加载 v5-live-A-2000，先合入 J13 第 2 轮，再应用第 2000 步编码器参数和普通话、粤语相关的残差头。启动时校验基础权重、父权重、增量与适配器的 SHA-256。不会读写训练进程，也不会下载替代模型。

## 启动和关闭

将本目录的 `v5_server.py` 放入 GPU 实例的独立推理目录。F63 现有目录为 `/root/autodl-tmp/asr-infer`。下列示例使用该机的 Python 3.12 独立环境、PyTorch 2.8.0+cu128、Transformers 5.27.0、NumPy、SciPy、SoundFile、soxr 和 aiohttp 3.14.5。不要在另一个进程已经占用端口时重复启动。

```sh
cd /root/autodl-tmp/asr-infer
env/bin/python -uB v5_server.py --root /root/autodl-tmp --port 18766
```

数据根目录需要保留四条相对路径，分别为 `Mimi5090/model/`、`joint04/trials/J13-b-73/epoch2.pt`、`v5_live_run/p0_v5_j13_asr_only_out/step-000000002000-*.pt` 和 `runtime_v5/runtime/jev/s04/`，确切文件名见服务代码。模型和代码目录须来自受信任的本地副本。

在 Mac 上通过已授权的 SSH 登录建立转发。服务不含公网认证层，只绑定环回地址，依赖 SSH 和本机访问控制，不要开放外网端口。不要将登录信息放入源码或 URL。

```sh
ssh -NT -o ExitOnForwardFailure=yes -o ServerAliveInterval=25 \
  -L 127.0.0.1:18766:127.0.0.1:18766 -p "$SSH_PORT" "$SSH_TARGET"
```

在另一个终端执行 `curl --noproxy '*' -fsS http://127.0.0.1:18766/health`。应看到 `mimi-asr/1`、`v5-live-A-2000`、`prefix_redecode` 及占用状态。停止前台进程用 Ctrl+C。关闭隧道或模型服务不会停止云实例计费。实例重启后需重新启动进程和隧道。

## 协议与限制

1. 后端客户端连接 `ws://127.0.0.1:18766/v1/asr`，首条文本帧发送 `{"op":"start","format":"f32le","rate":48000,"language":"zh"}`。服务返回 `ready`，标明协议、模型和语种。带浏览器 Origin 的连接被拒绝，网页应通过 Mac Harness 使用。
2. 发送小端 Float32 单声道二进制帧，推荐每次 20–100 ms，单帧小于 64 KiB，固定采样率 8000–192000 Hz。服务连续重采样至 16 kHz。每段最长 30 秒，握手和空闲超时分别为 5 秒和 10 秒。
3. 约 600 ms 后开始对累计音频重新解码，此后每增加约 400 ms 再识别。忙时只保留最新待处理前缀。每个 `partial` 是当前完整假设，可能修订、重复或在繁简体之间变化，应用层应替换旧文本。模型没有跨块复用原生编码状态，长句开销会增加。
4. 发送 `{"op":"end"}` 刷新重采样器，读取唯一的 `final`。也可发送 `{"op":"cancel"}` 弃用本轮。短句可能直接返回定稿。识别帧包括递增的 `seq`、`text`、覆盖音频长度 `audio_ms` 和服务端等待加解码耗时 `decode_ms`。只有收到定稿才可以执行指令。
5. 同时允许一条语音连接，繁忙返回 HTTP 503。非法音频或超时关闭码为 1008。断线应放弃当前轮次，已在 GPU 运行的解码可能仍需完成。服务不记录音频、转写或访问日志。

## 独立客户端示例

使用安装了 aiohttp 和 NumPy 的 Python 环境，在命令行将单声道 PCM16 WAV 路径传给下面的脚本。它只收发语音，不调用 DeepSeek 或桌面。

```python
import asyncio
import sys
import wave

import aiohttp
import numpy as np


async def main():
    async with aiohttp.ClientSession() as client, client.ws_connect(
        "ws://127.0.0.1:18766/v1/asr"
    ) as ws:
        with wave.open(sys.argv[1], "rb") as source:
            rate = source.getframerate()
            if source.getnchannels() != 1 or source.getsampwidth() != 2:
                raise ValueError("expected mono PCM16")
            await ws.send_json(dict(op="start", format="f32le", rate=rate, language="zh"))
            print(await ws.receive_json())

            async def send():
                while data := source.readframes(rate // 20):
                    pcm = np.frombuffer(data, "<i2").astype("<f4") / 32768
                    await asyncio.sleep(len(pcm) / rate)
                    await ws.send_bytes(pcm.tobytes())
                await ws.send_json({"op": "end"})

            async with asyncio.TaskGroup() as tasks:
                tasks.create_task(send())
                while True:
                    event = await ws.receive_json(timeout=20)
                    print(event)
                    if event["type"] == "final":
                        break


asyncio.run(main())
```
