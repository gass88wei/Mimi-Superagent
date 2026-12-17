# 统一持久任务逐项核对

产品和测试源码固定为 [30ca9bd](https://github.com/mor765504-gif/Mimi-Superagent/commit/30ca9bd5766c2a95def2a441ab8377fe3be9503d)。2026-12-17，Apple Silicon，macOS 27.2，Swift 6.4.2。起点为 f736d98。对应[运行时说明](../../../architecture/realtime-vision-v3.md)。

**产品端到端验收为 NOT_RUN。** 本轮没有把自然语言交给真实 DeepSeek，没有发出真实桌面输入，没有操作用户钥匙串。下表中 PASS 只指执行过的离线断言。不得用固定回复证明自然语言理解、泛化能力或真实延迟。旧蓝格、双峰和多色任务的数字不转移到本版本。

| 原设计章节 | 接入位置 | 已核对的事实 | 仍未证明或未覆盖 |
|---|---|---|---|
| 1 系统拓扑 | [Product](../../../../mac/Realtime/Product.swift)、[Runtime](../../../../mac/Realtime/Runtime.swift) | 产品把编码、模型、目标工厂和物理执行接入同一任务。离线串接生产 Runtime 到记录型执行端 | 真实模型、屏幕和输入的组合 |
| 2 任务所有权 | [TaskContext](../../../../mac/Realtime/TaskContext.swift) | 任务持有计划、版本、绑定器、依赖、回执和历史。改口、晚回执及几何失效有测试 | 任务只在会话内存持续存在 |
| 3 持续感知 | [Surface](../../../../mac/Realtime/Surface.swift)、RTFrameSlot | 帧槽合并、窗口顺序变化及来源校验。持续输入来自 SCStream，测试以帧夹具替代 | 真机高负载下的掉帧、短暂消失与重现 |
| 4 持续编码 | [Ingress](../../../../mac/Realtime/Ingress.swift)、PersistentVisionState | 当前及前帧、变化行、编码缓存和求解复用。后台编码及复用有测试 | 无服务端 KV 或持续推理证明。仍通过独立请求发送图像 |
| 5 语义 | [Intent](../../../../mac/Realtime/Intent.swift)、[Model](../../../../mac/Realtime/Model.swift) | 同一工具协议可表达谓词、触发、依赖、消失和完成策略。产品默认 Flash None | 真实服务能否接收新 schema 并根据自然语言选对条件，尤其否定和歧义指令 |
| 6 识别与追踪 | [RegionBinding](../../../../mac/Realtime/RegionBinding.swift)、TargetRegistry | 生产代码实际处理合成 BGRA。测试改变位置、颜色、轮廓、拓扑、内部纹理、目标数。无靶场接口 | 规则限于可表达的特征。动画和抗锯齿可能改变替换键，无可见间隔的相同对象不能保证区分 |
| 7 S、L、Q | [SpatialSolver](../../../../mac/Realtime/SpatialSolver.swift) | 标签区分两个等价分量，含同心嵌套用例。带孔形状落点位于前景。Q 使用采集像素和实际窗口映射 | 双区域评分外推未验证。普通坐标、AX 和模板仍走各自空间映射 |
| 8 计划与依赖 | [ToolCalls](../../../../mac/Realtime/ToolCalls.swift)、[HighLoop](../../../../mac/Realtime/HighLoop.swift) | 独立根、汇合、拒环、拒绝不可达后继；延迟回执和观察的两种顺序。显式交付边与观察条件分离 | 持续触发只支持单击。键盘、滚动、拖动为普通工具，未纳入声明式持续节点 |
| 9 物理执行与动画 | Surface、[Optical](../../../../mac/Realtime/Optical.swift) | 记录型投递、拒绝、接管、回执重排与动画资源打包 | 实际 CGEvent、焦点、后台应用接受性和 V4.5 可见效果 |
| 10 反馈及完成 | HighLoop.completeStep、Runtime.stop、confirmEffect | 成功回执、局部变化、独立效果及终态分开。无关变化不满足 expected，遮挡不视为消失 | 产品没有通用 L2 真值来源。检查通过只表示条件在采样时成立 |
| 11 调用条件 | HighLoop.launch、[SessionAudit](../../../../mac/Realtime/SessionAudit.swift) | 模拟规则一次请求三次投递，多个匹配时不点击并发起复核。启动原因与传输结果分开 | 真实模型可能选择普通工具而逐次请求；启动数不等于服务端接收数 |
| 12 七条路径 | RTLatestWork、RTActionQueue、RTIngress、异步模型流 | 回环对照验证前驱被挂起时后继能到达。每个工作槽保留活动和最近等待计算 | 无七路实机时间线；主线程仍做部分帧比较和执行前校验，不承诺完全无阻塞 |
| 13 源码职责 | 上述源码及 [Controls](../../../../mac/Realtime/Controls.swift)、[Voice](../../../../mac/Realtime/Voice.swift) | 文本和语音衔接同一意图版本；控制面和音频协议离线检查 | 真实 ASR 和系统隐私授权未测 |
| 14 工程选择 | [KeyLease](../../../../mac/Realtime/KeyLease.swift)、产品入口和构建脚本 | 一个语义模型，无后训练、第二视觉模型、靶场特殊识别或动作次数上限。密钥保留策略与单次读取在内存存储验证 | 服务端权重标识、真实登录钥匙串跨版本行为和系统提示次数未知 |

## 固定版本执行结果

[命令、退出状态、测试输出和四条回环统计](offline.txt)

| 检查 | 状态 | 实际观察 |
|---|---|---|
| Swift 离线套件 | PASS | 全部子套件退出成功。模拟规则流共 1 个语义请求，记录 3 次动作。 |
| Python 离线回归 | PASS | 56 项，0 跳过。 |
| 本机 HTTP 回环，2 对 | PASS | 4 次后继均在前驱回执与完成前发出。显式独立组 2 次提前投递，顺序组 0 次。配置为历史 High 夹具，只验证调度。 |
| macOS 构建与签名校验 | PASS | 本地临时签名，SecKeychainOpen 存在弃用警告。 |
| 自然语言到真实模型再到实际输入 | NOT_RUN | 没有真实 API 调用，不能报告延迟、成功率或真实请求节省量。 |
| 用户登录钥匙串、系统权限与真机动画 | NOT_RUN | 未接触用户密钥，没有真实桌面测试。 |

## 证据解释

[PipelineTests.ruleFlow](../../../../mac/RealtimeTests/PipelineTests.swift)用 URLProtocol 提供预先写好的模型工具回复，输入为合成像素，输出为 RecordedSurface，不读取测试靶窗。检查在 SSE 尾包和回执等待期间不重复操作，尾包前可继续执行，尾包后保留计划。该用例只证明给定正确条件时的执行能力。另一个历史用例的 43 次本地投递使用预设适配器，不能替代这项检查。

[PersistentCases](../../../../mac/RealtimeTests/PersistentCases.swift)检查改口、接管、拒绝与过期确认。模型和输入在该组都被替换。[KeyLeaseTests](../../../../mac/RealtimeTests/KeyLeaseTests.swift)使用模拟时钟和内存存储，覆盖单读、两小时时限、旧计时器、新记录、策略转换、清除和失败重试。未启动需要真实钥匙串的测试模式。

独立静态复查提出了遮挡误判、无关变化释放依赖、拒绝竞态、短暂消失、外观键冲突、嵌套区域及不可达依赖风险。此次修改对这些路径增加约束。源时间、窗口版本和迟到回执仍需实机复核。首次回环对照 FAIL，探针的诊断行占用了握手 stdout。修复为 stderr，保留原始同步断言。先前实机出现的 invalid_stream 未在本次真实服务上复现，不能宣布修复。

## 后续真实验收标准

冻结产品和任务集后，以自然语言输入，禁止注入规则、模型回复或目标信息。区分新外观、相同外观平移、空帧再现、多个候选、遮挡、改口和结束。保存脱敏请求原因、传输、动作 ID 和独立评分，逐次对齐。报告每个任务是否自主选用了规则、何时调用模型、是否误触发、是否正常完成。无记录的指标保持未知。任何业务失败、误点、超出范围或异常退出均单独保留。通过该组仍不能替代真实跨应用任务评估。

回退可在功能分支上反向还原产品提交。回退前用户可以在控制面明确忘记长期保存项。回退代码不能撤回外部输入或替用户改写已保留的凭据。
