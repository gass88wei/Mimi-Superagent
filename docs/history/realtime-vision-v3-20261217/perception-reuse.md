# Mimi 的感知延迟与跨轮复用

2026-12-17。复核 [bc09982 实机测试](skydive-bc09982.md)，不改产品，不重跑模型。[逐请求表](cache-bc09982.csv)只含计数与区间，不含图像、输入文本或密钥。范围为靶窗正式计时开始后、截止前启动的 47 次请求（编号 2–48），不含热身。末次请求在截止后才投递，不能当成计分命中。点击和模型请求的分母不同。

## 真实数据

| 请求区间 | 输入 token 合计 | 命中合计 | 加权命中率 | 未命中估算 P50 | 首事件 P50 (ms) | 首动作就绪 P50 (ms) |
|---|---:|---:|---:|---:|---:|---:|
| 全部 | 257899 | 226176 | 87.70% | 655 | 755.64 | 1115.32 |
| 前 10 次 | 23200 | 16128 | 69.52% | 647.5 | 607.56 | 986.46 |
| 后 10 次 | 87309 | 80512 | 92.22% | 690.5 | 812.86 | 1165.51 |

命中率用服务端命中 token 总和除以输入 token 总和。每次未命中估算为两项之差。旧日志没有图像 token 分项。不能将 655 个 token 全部归给图片，也不能把缓存比例当作省下的计算量。各时段的统计量独立计算。

[模型代码](https://github.com/mor765504-gif/Mimi-Superagent/blob/bc09982/mac/Realtime/Model.swift#L822-L931)会在后续轮次移走旧图，把新图附在末条工具输出。已有结果支持大量共同前缀命中，同时保留了尾部变化。首轮热身命中 256，随后两次命中 256 和 512。没有只改变历史布局的对照，无法估算改布局的净收益。[DeepSeek 缓存文档](https://api-docs.deepseek.com/guides/kv_cache/)描述了完整前缀单元匹配。[Responses 兼容表](https://api-docs.deepseek.com/guides/responses_api/)未提供可持续追加输入的对话句柄。两者均未暴露跨帧视觉特征缓存命中量。

47 次全部复用 HTTP/2 连接并命中本地预编码路径。记录的图像编码 P50 为 8.48 ms，上传完成 P50 为 26.76 ms，网络首字节 P50 为 567.73 ms。首事件到动作就绪 P50 为 343.53 ms。[事件解析器](https://github.com/mor765504-gif/Mimi-Superagent/blob/bc09982/mac/Realtime/Model.swift#L221-L249)将推理、工具参数、文字增量或首个完整输出项中率先处理者记为 first_token。它不能区分排队、视觉编码、预填充和推理时间。

推理 token 与动作就绪耗时的 Pearson 相关系数是 0.840。去掉首个计分请求（828 个推理 token，3416 ms）作敏感性检查后为 0.489。保留全部数据作主结果。推理 token 不超过 32 的 24 次请求仍有 1007.61 ms 的动作就绪 P50。这些都是 High 请求，不能当作 Low 对照。前后十次推理 token 中位数分别是 31 和 84.5，无法单独识别历史长度的作用。

## 可复用技术边界

- [GUIFlow 全文表 2、3](https://arxiv.org/html/2610.34959v1)将视觉变化、历史 KV 对齐和已有动作草稿验证串联。OSWorld 上 Qwen3-VL-8B 的 FLOPs 比为 3.49，实测延迟比为 2.51。GUI-Owl-8B 对应 3.32 和 2.55。方案不需要另训模型，需要推理引擎提供中间状态。
- [GUI-KV](https://arxiv.org/abs/2510.00536)的 38.9% 指五图 AgentNetBench 解码 FLOPs，依赖隐藏状态、注意力和键投影。[开源实现](https://github.com/SalesforceAIResearch/GUI-KV)可用于本地研究。Mimi 的单张当前图路径不具备相同输入条件。
- [ShowUI](https://arxiv.org/abs/2411.17465)的 1.4 倍是训练提速。[GUI-Actor](https://github.com/microsoft/GUI-Actor)通过视觉注意力定位，需要模型侧支持。落点量化不能证明采用了该结构。
- [VideoLLM-online](https://github.com/showlab/videollm-online)测流式理解，[GoClick-Base](https://huggingface.co/HongxinLi/GoClick-Base/blob/main/README.md)报告 37.7 ms 首 token。二者均未测本机受控点击耗时。
- [LiveKit](https://docs.livekit.io/agents/multimodality/vision/video/)分别支持从视频抽帧与向兼容实时模型传输。[Screenpipe 源码](https://github.com/screenpipe/screenpipe/blob/main/crates/screenpipe-engine/src/event_driven_capture.rs)展示事件、帧缓存与辅助功能树的组合。可借鉴前端组织，不证明 Skydive 使用了某个具体实现。
- [OpenAI 发布说明](https://openai.com/index/meet-skydive/)确认同模型下推理服务和实时传输共同优化。此次未找到证明 Skydive 每击使用 AX 或跨帧复用视觉 KV 的公开运行时证据。

## 独立实验顺序

1. 先固定模型、High、工具和目标，在脱离桌面的请求回放中交错比较相同图、只变两格、整图变化。每类保持尺寸、格式和历史匹配，记录字节数、命中量、服务首字节、首推理增量、首工具增量、参数首次可完整解析、完整工具项和完成事件。首次可解析只用于时间戳，不执行未确认的参数。相同输入还可能命中完整提示缓存，不能单凭提速断言视觉特征复用。
2. 同一批图分别测短历史、原长历史、固定文本前缀布局。各组区分冷启动与预热，交错顺序，记录服务端输入量、未命中量、时间分布和定位正确性。禁止将删除旧图与更换提示词放在同一个变量内。
3. 复用[无网格靶窗](../../../tools/realtime/visual/grounding.md)，同源图比较原生与 640 长边。保持窗口位置不变，另做移动窗对照。按目标尺寸报告首次命中、纠错、未完成和 P95。另以同图同提示对比结构化工具与最简坐标输出，按相同坐标有效性验收。
4. 如需验证结构化感知，比较同一绘制结果下有无 AX 子元素。先确认 AX 树实际差异和渲染像素相同。GoClick 单独测本机冷启动、热身后完整坐标延迟、命中率及加上规划后的端到端表现。

以上为实验设计。此次仅复算旧数据并查阅资料，未进行新的 API、桌面或模型实验。
