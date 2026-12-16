# Mimi 实时视觉 V3

从 [V2](realtime-vision-v2.md) 的「实时操作」进入，保留单窗口模式。也可选择一整块显示器，确认后允许上传该显示器上的可见内容及跨应用操作。每次只绑定一块屏，显示器断开或几何变化会停止。画面排除 Mimi 本进程，坐标以左上角为原点，映射回 Quartz 全局点。桌面键盘操作要求焦点窗口位于该显示器内，快捷键沿用原有白名单。界面默认一次，连续模式 30 秒最多 10 次。用户输入、手动接管或密钥过期会停止会话，已投递动作无法撤回。

## 三个组件

1. 视觉输入沿用 SCStream、帧槽、缓冲池与后台编码。只发送最新完整画面，长边上限 1280，档位可缩小。没有截图工具。屏幕变化不向正在进行的 HTTP 请求注入新帧。
2. [Responses 适配器](https://api-docs.deepseek.com/guides/responses_api/) 固定请求 deepseek-flash、High、SSE、8192 输出预算，使用普通 function 工具。1214 是目标版本，别名无法锁定或证明服务端权重。并行工具由服务端启用。按顺序保留最近八轮已完成的输出项和逐调用回执，最新图像附在最后一个 function_call_output。旧图不重传。推理内容只在会话内存中延续，遥测只含用量和时序。缓存由服务端管理。旧 Chat 和 PR37 对照仅保留兼容路径。
3. 动作调度器在 output_item.done 解析完整调用，按序投递。动作间等前一个系统投递回执，画面、动画和 SSE 独立推进。需要看结果时模型应结束当前轮，下一轮使用已到达的新画面，若暂无变化最多等 350 ms。无可见变化不能证明动作失败。损坏或截断的响应不重放，已发出的动作仍有实际效果。语音临时文本允许预推理，定稿前不投递。改口取消旧请求和待发动作，连续语音在每次定稿后重新连接本机 ASR，连接间有收音空隙。

桌面叠层使用原有 pointer-beam.js 和 sweep05-v45.js，收到投递回执才渲染。窗口模式仍用原有侧面板。L1 投递、L2 靶场命中、L3 视觉变化需分别判断。

## 同模型对照

使用 V2 文档中的构建步骤。离线检查运行 bash mac/RealtimeTests/run.sh 和 PYTHONPATH=backend:. python3 -m unittest tools.realtime.test_native_trials tools.realtime.test_vision_matrix tools.realtime.test_vision_crossover。

以下命令消耗真实 API 用量，要求有效钥匙串租约、录屏和辅助功能授权。两组只操作同一个 MimiTarget 练习窗口，按相同种子轮换 AB、BA，异常停止后不自动重试。

```sh
PYTHONPATH=backend:. python3 -m tools.realtime.native_trials --app "$app" --target "$target" \
  --out "$work/high" --seeds 11 22 --compare-high --key-lease
```

A 按需截图并等 response.completed 后交付工具，B 持续采集并逐完整项交付。按独立靶记录统计含未完成任务的准确率、每目标出现至命中耗时、帧显示至按下耗时、动作间隔。用同帧同意图重复请求的 reasoning_tokens 估计可直接观测的重复开销，另报每次成功的推理用量。缺失用量保留未知，不推算金额。60 秒固定靶场不能代表任意跨应用任务。回退时撤销 V3 提交，恢复 V2 的窗口模式，无模型或密钥迁移。
