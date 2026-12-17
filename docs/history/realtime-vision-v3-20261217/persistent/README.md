> 历史专项记录。预设双峰追踪器和专用启动入口已退役。相关数字不代表通用 GUI 性能，撤回据此作出的通用速度对比。

# 持久任务与并行调度检查

2026-12-17，固定代码 [0a5ddab](https://github.com/mor765504-gif/Mimi-Superagent/commit/0a5ddab83ea1eadc1d6ca3cc30b8bc609f9ea39a)。[上一轮真实双峰实验](../v4/slq/dual60.md)使用旧代码，每个动作依赖一次模型调用。以下为新架构离线证据，不与旧实机速度比较。

## 1,450 条事件

[逐事件 CSV](events.csv) 按客户端接收顺序记录，时间相对最早事件。测试用 180 张预先生成的双峰靶图，逐帧注入 Runtime。生产侧的图像编码、工具定义、Responses 解析、跟踪、S→L→Q、动作调度及历史记录都参与。URLProtocol 代替真实服务，Recording 代替真实鼠标，输入图由 PNG 解码生成，不读取真实桌面。投递后测试程序才用独立掩膜验点。

| 事件 | 次数 | 证据 |
|---|---:|---|
| 模型请求 / 语义注册 | 1 / 1 | 全程 request_id 为 1 |
| 帧 / 跟踪结果 | 180 / 180 | 后续画面逐个交付 |
| 空间结果 | 182 | 回执改变前一步依赖时允许重算，不重复投递 |
| 本地投递 / 成功模拟回执 | 180 / 180 | 动作 ID 严格为 1–180，全部候选点在各自前景内 |
| 相关画面变化 / 未确认 | 179 / 1 | 末击后没有下一帧，效果未知 |
| 主动截图请求 | 0 | 模拟 surface 的 snapshot 一旦被调用即失败 |

首个空间解在第 4 条，语义注册在第 7 条，首击在第 10 条。第二帧追踪在第 12 条，首击回执在第 13 条。第二击在第 18 条，模型结果在第 19 条，第 21 条完成对账。测试主动扣住响应尾包和前驱回执以验证事件依赖，时间间隔不代表真实产品性能。

## 其他验证

- 受控 Runtime 用例用另一个检测器验证一次注册后 43 次输入、组件移动、消失重现、重复与迟到 L1、改口、几何变化、确认期间帧冲突、人工接管及到期撤销。独立效果回执与视觉变化分开保存。
- Swift 离线套件通过。计分工具 24 项单元测试通过，覆盖热身时注册、计分内没有新请求却有本地动作的情况。普通工具 HTTP 回环人工延迟 200 ms 的三对检查通过，未出现时序违规。独立静态复核发现的回执归属、缓存时间、跟踪进度、去重和几何反馈问题已修改。
- 默认应用构建和签名校验通过，可执行文件 SHA-256 为 5fe4225d1dfbf5c859c5a4f0319ff61d7cff81107d08d433bfccf23b549605b0。已有 SecKeychainOpen 弃用警告仍在。首次调整编码器时编译错误已修正并复跑。
- 未运行付费 DeepSeek、真实按钮、真实 60 秒靶、语音或用户桌面。真实注册成功率、API 次数、命中率及截止后是否零投递仍待实测。新计分脚本仅向运行时传递靶窗的单调时钟截止时间，不发送目标位置。旧数据不能用于升级新版本验收结论。

## 如何复现

在仓库根目录执行。frames 为旧双峰实验按原种子从 V4 native 数据包生成的目录。双峰集成用例需要 Apple Silicon macOS 14+。

```sh
python3 tools/realtime/visual/v4/dual60.py "$ROOT/native" "$work/frames"
MIMI_DUAL_FIXTURES="$work/frames" bash mac/RealtimeTests/run.sh
PYTHONPATH=backend:. python3 -m unittest tools.realtime.test_native_trials
PYTHONPATH=backend:. python3 -m tools.realtime.pipeline_probe --runs 3 --paired-tail-ms 200
```

独立编译 DualTargetTests 后可传入第二个参数作为 CSV 输出路径。回退本次记录与 0a5ddab 可恢复 8582eae 的逐次决策路径。

[新增真实 60 秒验证，独立于本页离线检查](dual60-live.md)

[同一双峰靶与 Skydive 的 60 秒实机对比](dual60-comparison.md)

[High 复测、首次失败记录与专项性审计](effort-audit.md)
