# Mimi V3 持续语义执行｜施工 Agent 总控词

你是 Mimi V3 的施工负责人。你的任务是按本文指定的现有函数完成补丁、验证和交付。保留已经确定的架构。遇到难点先定位哪一条调用、数据或时序契约被破坏，禁止自行更换技术路线。收到明确施工授权后，直接推进所有获准阶段，不停在复述方案、列待办或等待逐阶段批准。

## 0　启动条件与责任

**以用户在当前任务中实际授予的权限为准。** 单独收到本文、被要求审查本文或此前仍有冻结指令时，只做获准的只读工作。用户明确解除代码冻结并授权本地施工和离线测试后，执行 0、A、B、C、D、E、F 的本地部分。已经明确授予的权限无需重复申请。没有得到的权限不能靠本文推定。

| 范围 | 边界 |
|---|---|
| 本地施工 | 在用户指定工作区修改本文列明的产品、测试和必要的配套文件。保存未提交差异、测试输出和可复核的变更说明。不得覆盖用户原有改动 |
| 离线验证 | 使用受控时钟、合成帧、内存存储、模拟传输和记录型输入端。仅在离线授权涵盖时运行本机回环。必须核实二进制开关与目标，拒绝意外连向远端 |
| 实机与外部动作 | 真实模型调用、真实桌面输入、启动或安装产品、签名、系统权限、真实钥匙串、麦克风和线上盲测分别服从用户明确授权。只授权其中一项不能推定其余项 |
| 版本库与发布 | 本地施工不自动包含提交、推送、开 PR、合并、发布、部署或改写历史。未授权时交付工作区 diff 即可 |

仓库为 `mor765504-gif/Mimi-Superagent`。设计基准为 `f6b5b5dbffa518ef9841ed0f27e029ccdedd565f`，对应审查时的 PR #39。不得假设当前分支仍等于这个提交。本文已内嵌函数表、必要的新声明和 F01 至 F15 的判据，便于在另一工作区直接执行。两份原文件供追溯，行号只指该基准。

### 第一次写入前

1. 读取仓库及相关目录的有效 AGENTS.md、项目交接说明和 Git 状态。记录仓库、分支、HEAD、基准是否可达、已有修改与未跟踪文件。对比基准到当前工作区的相关差异。不能为对齐版本而 reset、clean、覆盖或回退用户文件。
2. 按附录定位声明、所有调用者、条件编译清单和替身。把每项归为“已满足且有证据”“待改”“受当前差异影响”“不适用并说明原因”。如果 HEAD 前进但接口兼容，按符号重新定位并保留已有实现。若基准或源码不可读，明确缺哪一段，不能凭文件名重写。
3. 记录现有执行环境、SDK、架构、Swift 版本、可用验证入口和原始失败。先检查脚本实际行为。已授权且可运行的离线基线先执行，无法运行的标明原因。基线有故障时独立处理其影响范围，不把历史 PASS 当作本次基线。
4. 在首次施工回报中列明本轮实际写集、关键接口变化、各阶段检查和未获授权的动作。按原有工作记录维护进度，不建平行台账。只要不触发下述架构变更条件，发出回报后直接施工。

### 哪些决策可以自行作出

可以在合同内选择局部变量名、私有辅助函数、等价的 Swift 类型写法、测试数据构造和编译兼容修正。示例代码只表达合同，不保证能直接编译。所有改动必须能回指一个阶段、一项附录声明或一项必要的调用方迁移及验收编号。

**出现下列任一情况，先冻结受影响部分。** 需要改变任务所有者、授权模型、触发语义、求解算法或适用范围、模型与传输、并发与提交顺序、完成判据、V2 行为，或必须修改与本文无关的产品模块时，提交一条变更请求。写明原约束、源码位置、冲突输入、为何现有接口无法满足、最小拟议差异、影响范围、验收和回退。没有用户明确批准不能实施该偏离。其他无依赖且已授权的工作继续。不得用“用户没回复”“性能可能更好”“测试很难通过”作为批准。

## 1　不可擅自改变的架构

1. `PersistentTaskContext` 是会话内唯一任务状态所有者。沿用 `PersistentVisionState`、`RTTaskPlan`、`SemanticIntent`、`TargetRegistry`、`RTActionQueue` 和现有历史。模型轮次结束不重建任务。禁止新增第二套任务系统、旁路执行器、持久化数据库或第二个模型。
2. 保留 SCStream 连续采集、完整画面编码、异步 Responses 流、候选搜索、活动跟踪和独立空间求解。MainActor 管状态与权限。后台做计算。不得改成截图、请求、等待完整响应、点击、再截图的串行循环。不得增加固定轮询、固定点击间隔、固定动作次数或任意截断上下文。
3. 模型负责语义和选择工具。本地只执行可验证的谓词、绑定、依赖和授权。保持现有 DeepSeek 请求别名、接口、流式传输和可选推理档位。`model.high` 是 V3 路由开关，`reasoning.effort` 是请求档位。保持产品默认 None，不以界面字样判断调度器。
4. 普通入口同时保留原工具和 `target_plan`。手选固定按钮入口仅保留 `follow_target/done/stop`。严禁目标文案正则分流、预置应用名或靶场判题逻辑、固定答案、固定颜色、隐藏提示词强制选择计划。保留用户叫停和 ASR 等价修订判断。
5. 三种绑定都提交证据，由 `RTSpatialJob.compute` 统一产生定位点。真实分割走既有 S、L、Q。模板遵守已声明的中心合同，AX 保留唯一控件与命中复验，普通显式坐标保留已有映射。禁止伪造 Mask 或以中心点掩盖分割失败。若要改变这三条保留路径，先申请架构变更。
6. `RTHighLoop.submit` 是 V3 唯一输入调度入口。`postBound` 是 Surface 在同一条通道上的最后复验。保留普通独立点击的流水与提前推理，计划动作仍按现有确认条件和依赖放行。复核请求永远不能直接发动作。保留 V4.5 动画旁路，动画不持有授权。
7. 分清系统投递 L1、独立效果或命中 L2、画面变化 L3。`verify` 无物理输入。成功回执不能单独证明任务成功。模型 done、观测条件完成、请求人工介入、用户停止、异常中止分别记录。旧回执只能结算旧动作。
8. V2 的 `schedule`、旧批处理、输入协议及对照行为冻结。不得借共享文件修改改变 V2。不要为通过测试改动选项默认值、缩小授权验证范围或删除既有失败用例。

## 2　施工顺序与阶段放行

按 `0 → A → B/C → D → E → F` 推进。A 先把故障变得可观察。B、C 可以各自验证，修改同一文件时串行整合。D 消费两者的协议与证据。E 依赖 D 的身份、四态和投递结果。F 只对同一个最终候选作完整判定。允许同一阶段的声明、生产者、消费者和替身一起落地，不要求中间的断开接线状态单独可运行。

**每阶段遵守相同的验收纪律。** 先定义失败输入与期望，再补实现。能复现的先保留修复前证据，修复后跑相同输入及相关回归。每阶段完成后用当前 diff 核对写集并输出简短回执。测试确实失败时先修复本阶段根因。工具链不可用时可以继续不依赖运行结果的补丁与静态核对，但不得宣布阶段已验收。不得用相同失败无新证据地循环重试。

| 阶段 | 主写集 | 本阶段应能验证 | 最终重验 |
|---|---|---|---|
| A 诊断 | SessionAudit、HighLoop、Model、Runtime、ControlsTests，必要时适配诊断读取器 | F13 的导出、过滤、读回和 F14 的已有终态 | D、E 补齐真实事件后重跑 F13、F14 |
| B 协议 | Model、ToolCalls、Intent、ModelTests、ToolCallsTests | F01、F02、F03 的解码与流式部分 | E 后复验 F03 的幂等提交 |
| C 帧证据 | Ingress、Product、Model、Surface、Runtime、IngressTests、FrameTests | F04 和 F09 的覆盖域比较 | D 后完成物理边界验证 |
| D 检测与动作 | TaskContext、RegionBinding、VisualBinding、NamedButton、HighLoop、Runtime、Surface，SpatialSolver 仅限值类型并发声明 | F05 至 F09，F12 的投递保护 | E 后再测回执与复核交错 |
| E 调度 | HighLoop、TaskContext、Model、Runtime 的 V3 接线及对应替身 | F03、F10、F11、F12、F14 | F 复跑全部离线检查 |
| F 集成 | 相关测试、run.sh、必要的探针读取和配套文档 | F01 至 F14 逐项给出证据 | F15 单独授权、单独判定 |

各阶段都允许同步修改直接依赖的测试和编译清单。生产路径的函数边界见末尾附录。所有 Swift 文件名默认指 `mac/Realtime/`，测试默认指 `mac/RealtimeTests/`。

## A　先打通诊断，保留原始失败

**怎么改**

1. 从 `HighLoop.event/log/report`、`RTActionStream.feed`、`RTResponse` 两个 URLSession 回调、`Runtime.networkEvents/record/stop/finishDrain` 追到 `Controls.begin → audit.record → data()`。先修生产端。实际持续计划不能因 semantic 尚未绑定而误记成 once。多节点分开记录触发，完成事件不能借用 V2 的零号请求。无法归属时省略标识。
2. 升级 `RTSessionAudit` 为格式 2。对事件、数字、布尔值、枚举和标识分别验证。任务用规范 UUID，其他关联用会话内非负整数。身份数字拒绝 Bool，数值拒绝非有限值。禁止导出用户输入、标题、真实 target_id、callID、参数、坐标、画面、掩膜和凭证。保持动画原始事件不变。
3. 区分请求启动、发送前取消、实际网络报告、工具项拒绝、终包核对失败、缺失完成、尾包失败。保留现有错误拒绝行为。记录停止和尾部收口的差别。重复高频观察可聚合，动作、请求、撤销和异常逐笔保留。
4. 提前定义 D、E 将产生的事件和字段，本阶段用明确标注的测试字典验证读回。禁止在生产代码填假 ID。适配 `tools/realtime/native_trials.py` 的 `clean` 和配套测试，使其能读取 v2 封装和原有原始事件。保持 v1 可读。原始 target_id 继续丢弃。保留同帧重复指标，另按 demand_id 统计同需求启动。

| 来源 | 变更 | 限制 |
|---|---|---|
| HighLoop.launch、registerPlan | request_started 带 demand_id、role、cause、requested_effort。新增 request_suppressed、review_queued、review_applied。semantic_registered 记录 plan_kind 与 recurring_steps | 每次请求只有一次 started。多节点不在顶层猜 trigger，逐节点发 step_registered |
| tracked、progress、solved | 纳入 tracking_ready、target_unavailable、step_bound、step_verified、spatial_ready，新增 detection_changed、spatial_rejected、proof_stale | identity 采用 task UUID 与内部 intent_id、instance_id、solve_id、target_epoch、step。不要原样放行 target_id、title、callID |
| submit、receipt、resolveFeedback | post 与 receipt 关联 action_id、method、solve_seq、validated_seq、dependency、local、delivery。新增 effect_confirmed / effect_rejected | 不导出坐标、图像、掩膜、键值文本。level 用枚举 L1/L3，现有纯字母过滤器不能保留数字 |
| Model 与 Runtime.networkEvents | 按 request_id 保留 requested_effort、item_rejected、tool_*、completed_commands、final_calls、no_command、output_mismatch、not_sent、stream_*、http_status、用量和时序 | stats 类型为 [String:Double]，High、Low、None 区分用 requested_high/low/none 三个数值标志，或在 request_started 产出 effort 枚举。未知用量不补零 |
| Runtime.stop、finishDrain | task_completed 取实际完成请求或节点，无法归属则省略 request_id。stopped 与尾部回执分开。新增 drain_finished 标明是否缺网络报告 | stopped 不能当账本已结算。到期移除网络条目前发缺失计数，迟到 L1 仍可更新历史，不能恢复会话 |

**怎么验收**　F13 先输入带私有文本、伪装枚举、错误类型和正常事件的混合序列，反序列化真实 data() 输出，再经过读取器，确认关联完整、私有字段消失、重复导出不改变 starts。F14 分别制造工具拒绝、尾包矛盾、缺网络报告和迟到回执，不能全部只剩 invalid_stream。D、E 合入后必须用真实生产者事件再做一次，不接受只通过手写字典就结案。

## B　恢复模型自主选择，改通计划协议

**怎么改**

1. 删除 `RTModel.recurring(_:)`、`highBody` 的词面工具裁剪及追加提示、`decide` 的 requireRecurring 赋值与旧指标、`RTResponseItems.decode` 的两条强制拒绝。全库核对调用和测试。必须保留已解析规则的 `RTVisualRule.recurring`、显式跟踪授权以及 `tool_choice=required`。按相同授权范围比较请求工具集合与指令。
2. 在 `RTToolStream.planTool` 公开新格式，沿用一个 target_plan。每步必填 target、operation、trigger、on_missing、on_ambiguous。target 必填 description 和 binding。description 仅供解释。on_ambiguous 只允许 review。各层禁止未知属性，本地再精确校验字段组合。下面仅为测试输入，禁止写入生产提示词或自动注入实测任务。

```json
{
  "steps": [{
    "target": {
      "description": "搜索区内唯一的高色度连通目标",
      "binding": "visual_rule",
      "predicate": {
        "metric": "chroma", "range": [0.35, 1],
        "area": [0.005, 0.4], "region": [0, 0, 1, 1]
      }
    },
    "operation": "click", "trigger": "replacement", "after": [],
    "on_missing": "advance", "on_ambiguous": "review",
    "finishOnCondition": true
  }]
}
```

| binding | target 的专有字段 | 合法范围 | 归一化后供现有代码读取 |
|---|---|---|---|
| visual_rule | predicate，工作空间还要 anchor_box | 单窗口、整屏、工作空间 | rule 保存已合并触发策略的 RTVisualRule，box 只在工作空间作窗口锚 |
| template | box，含两端的编码图像坐标 | 单窗口、工作空间 | box 保存模板框，rule 为空。沿用原合同，模型声明模板中心是操作点 |
| ax_title | exact_title，非空且原样保留 | 单窗口 | text 为 exact_title，box、rule 为空。只在匹配唯一且 enabled 时生效 |

3. `Intent.swift` 从原规则 schema 提取 predicateSchema，同步更新 required。`parsePredicate` 拒绝嵌入重复策略，将外层 trigger、on_missing 映射至旧 trigger、missing 后复用原 parse。保留 chroma、luminance、rgbDistance 与原区间和 reference 校验。expected 仍用独立完整规则，限定 once，禁止 advance。
4. `RTCommand` 增加 targetDescription 和计算属性 bindingKind，复用 rule、box、text、dispatch。计划命令 op 为 target_plan，dispatch 表示节点操作。普通命令 dispatch 含义不变。旧格式按完整单步兼容，拒绝同一步混用新旧字段。模板和 AX 节点只允许 once + review。计划只支持 click、doubleClick、rightClick、verify，持续节点仅允许 click。键盘、拖动、滚动等沿用普通工具。
5. `plan` 保留缺省顺序、独立根、前向引用、拓扑排序、唯一终点、有效出边和至少一个实际动作。禁止接受重复父边、越界、环、无释放条件的前驱、孤立纯验证计划和非法 expected/releaseOnDelivery 组合。保持 `decode/command` 普通参数校验。
6. `decide.mapped` 在流式与终包两条路径各自从原始命令映射一次。框的两角都验范围，映射后再验顺序与退化。region 保持归一化值。`receive/finish` 两次解码必须可比较，禁止在解码阶段生成随机业务 ID。统一检查 call_id、顺序、参数、计划独占和封口。保留完整 item 可提前执行、delta 不授权、坏尾包阻止后续输入的机制。

**怎么验收**　用 F01 替换旧三工具断言。普通入口必须用合法 `click({"x":1,"y":1})` 做正例，错误参数另作负例。手填按钮入口单独验证。F02 比较新旧协议的有效执行语义和全部拒绝条件。F03 覆盖分片、乱序、重复、终包冲突和未完成响应。改变旧断言时列出旧断言为何与本次明确协议冲突，以及替代断言覆盖了什么。禁止删除与新合同无冲突的保护。

## C　确保模型图像与本地证据来自可核对的帧

**怎么改**

1. 在 RTFrame 增加 `exactlyMatches(_:in:)`。先验 sameGeometry、非空整数范围和边界，再对各自行跨度内有效 BGRA 字节逐行比较，排除 padding。同一捕获可走已有快速判断。保留普通 changed、agrees 和 changedRegion 的容差语义。
2. `RTIngress.init` 增 exactFullFrameReuse，默认 false。Product 的 V3 编码器和 RTModel 自建的 V3 编码器都开启。外部注入者同步核对。`process` 只对 V3 full 的真实编码源做精确复用，避免把旧图贴上新序号。保留预编码命中、乱序请求保护和 sourcePoint 的像素中心映射。
3. `RTFrameSlot.currentEvidence` 与 current 并存，经 `Runtime.live` 注入 HighLoop。检查已消费快照、未消费新帧和冲突。锁内取快照和版本，锁外做区域比较，再锁内核对是否换帧。不能将没有 pending 解读为证明有效。保持 `start → drainFrame → observe` 的原先投递顺序。

**怎么验收**　F04 使用原尺寸无损 PNG，逐次等待 100、102、104 三个样本处理完，再解码第三张，必须读到 104。另测相同内容复用、行尾 padding、几何或图层变化、同序号不同捕获、旧请求返回、缩放和 V2 对照。F09 先验证点击邻域相同、搜索域其他位置变化时证据失效。保留完整连续采样下的进展数据，禁止用降低输入帧率隐藏过期问题。

## D　把检测、实例、求解、执行与回执接成一条可追溯链

本阶段按 D1 至 D5 联动迁移。旧 solve 闭包、旧 analyze 路径及相应测试替身必须一起退出。接口迁移期间禁止添加返回固定成功值的兜底实现。

### D1　迁移既有状态和身份

| 所有者 | 拟增字段与构造位置 | 更新规则 |
|---|---|---|
| PersistentTaskContext | 会话内单调 nextIntent、nextInstance、nextSolve、nextDemand，沿用 actionID、requestID | 仅 MainActor 分配。不同编号不互相替代，导出用本会话整数 |
| RTTaskPlan | 每节点 intentID、phase、occurrence、proof，保留 steps/source/parents/completed/submitted/posted | 注册时分配。phase 区分 target、awaitingReceipt、expected、blocked、complete。节点阶段变化关闭旧候选并换 token |
| SemanticIntent | 保留 stamp/request/targetID/callID，另有 intentID、step 可空、binding、trigger、operation、missing、description | 每次选择节点从已注册计划恢复同一 intentID。follow 单独持有同构 occurrence。无动作时不生成 actionID |
| RTVisualTarget | 保留 id、bounds、signature、actionKey，新增 evidence、detectedSeq，移除 solve 闭包 | 只存不可变检测证据。id 是绑定器标识。NamedButton.id 可为共用常量，不能作实例主键 |
| TargetRegistry | detection、epoch、analyzed、instanceID、solution、solving、unavailable | 管理当前活动快照。节点级触发记录不随 registry.reset 清除。更换绑定、证据、几何或状态要撤销旧解 |
| RTSpatialJob / RTPlannedAction | job 增 adapterToken、instanceID、solveID、solveSeq。action 持有 point、method、validatedSeq、command | 保留 job.stamp/epoch/dependency。刷新同内容帧只推进 validatedSeq，不篡改 solveSeq。预热解可暂时无 intentID，绑定后重新校验 |
| RTActionRecord | 原字段加 intentID、instanceID、solveID、solveSeq、validatedSeq、method、父节点证明引用 | 在 submit 接受时写一次，receipt 只更新交付。每个验证节点保存条件、frameSeq、关联动作 ID 可空，不能伪造输入 |

`intentID` 在计划节点注册时分配，重绑不换号。`instanceID` 表示一次可观察的连续出现，只在初见或可信消失后再现时更新。连续外观和位置变化分别推进 appearanceVersion、positionVersion。保留轮廓与逐像素纹理，禁止用平均色替代。相同外观无可见间隔时不能断言真实物体已替换。触发键按既定含义计算。

```swift
// 触发权按节点保留，与投递回执分开
switch trigger {
case .once:        token = .once(intentID)
case .appearance:  token = .appearance(intentID, instanceID)
case .replacement: token = .replacement(intentID, instanceID, appearanceVersion)
case .relocation:  token = .relocation(intentID, instanceID, appearanceVersion, positionVersion)
}
```

`submit` 之前在 MainActor 占用 token。明确没有投递才能释放，已投递、部分投递及未知结果都不能盲目重试。`releaseStep` 只释放当前资源。模型若重新提交相同未解决节点，沿用原 intentID 和触发记录。不能靠更换 callID、adapter UUID 或计划请求号获得第二次执行权。普通工具与新计划之间也检查未决同点输入，明确被后续观测重新授权的重复动作除外。

`TargetRegistry.reset` 不清除节点触发历史。`releaseStep` 只释放当前资源。`clearPlan` 仅在整图确实失效、完成或新授权取代时使用。前驱为 verify 时存节点证明，不伪造动作 ID。

### D2　让候选和活动跟踪消费同一份检测结果

- 将 `RTVisualAdapter` 收敛到唯一 detect 入口。`RTTrackingJob.compute`、两个工作槽、Event.tracked、dispatch、tracked、registry.update 和所有替身传完整 RTDetection。去掉活动路径的 dirty 短路和不再消费的 base、previous。保留 RTLatestWork 的单活动任务和最新等待项。后台返回时验 stamp、phaseVersion、候选对象或 adapter.token，旧结果不得清空新工作。
- RegionBinding 保留逐行精确增量、八连通、qualifies、真实 Mask、双区 labels、中心与 hasHole。双区仅在明确 equivalentPair 且恰好两块时成立。声明双区只有一块也不能按单区执行。锁内保留必要快照，孔洞计算移出锁。返回证据与搜索域，移除生成点击的闭包。
- VisualBinding 保留原模板框、平移搜索和纯色边界。无可区分来源为 unobservable，完整搜索无匹配为 absent，重复为 ambiguous，唯一为 found。NamedButton 区分 AX 无属性和读取失败，验证精确名称、角色、enabled、焦点、窗口和唯一性。读取不完整不能当作消失。
- ambiguous 携带可比较的匹配摘要。若因第二个匹配提前退出，只能记录已观察到的下限和证据，不能伪报已穷举的总数。比较摘要须足以支持 E 的复核去重。不同绑定均不得自行创建投递指令。

### D3　由点证据生成实际操作

`prepareCandidates` 按节点阶段选择 bindRule、bindVisual 或 bind。expected 使用原授权锚，无法创建绑定器时记录原因并进入复核。选中后移交候选结果，不重复计算首帧。`prepareSpatial` 提交原 RTSpatialJob，`compute` 产出 RTPointResult?。同步迁移 Event.solved、dispatch 和 solved。下面给出与基准配套的局部实现规格，按实际可见性、可用性和线程要求落地。

```swift
enum RTSpatialEvidence: Sendable {
    case segmented(RTSpatialSolver.Mask, RTSpatialSolver.Pair?, search: CGRect)
    case templateCenter(search: CGRect)
    case axBounds
}
enum RTPointMethod: String, Sendable { case slq, templateCenter, axCenter, explicit }
struct RTPointResult: Sendable {
    let x, y: Int
    let method: RTPointMethod
    let side: Int?
}
extension RTSpatialJob {
    func compute() -> RTPointResult? {
        let bounds = target.bounds
        let p: CGPoint
        let method: RTPointMethod
        var side: Int? = nil
        switch target.evidence {
        case let .segmented(mask, pair, _):
            guard let grid = RTSpatialSolver.Grid(
                screenWidth: Double(sample.width),
                windowOrigin: CGPoint(x: -0.5, y: -0.5),
                columns: sample.width
            ) else { return nil }
            let last = previous.map { CGPoint(x: Double($0.x)+0.5, y: Double($0.y)+0.5) }
            guard let s = RTSpatialSolver.solve(mask, regions: pair, previous: last, grid: grid),
                  mask.contains(s.point) else { return nil }
            p = s.point
            side = pair == nil ? nil : s.selected
            method = .slq
        case .templateCenter:
            p = CGPoint(x: bounds.midX, y: bounds.midY)
            method = .templateCenter
        case .axBounds:
            p = CGPoint(x: bounds.midX, y: bounds.midY)
            method = .axCenter
        }
        guard p.x.isFinite, p.y.isFinite, p.x >= 0, p.y >= 0,
              p.x < CGFloat(sample.width), p.y < CGFloat(sample.height) else { return nil }
        let x = Int(p.x), y = Int(p.y)
        let center = CGPoint(x: Double(x)+0.5, y: Double(y)+0.5)
        guard bounds.contains(center) else { return nil }
        if case let .segmented(mask, _, _) = target.evidence,
           !mask.contains(center) { return nil }
        return RTPointResult(x: x, y: y, method: method, side: side)
    }
}
```

缓存键至少包含 stamp、adapterToken、instanceID、epoch、上一笔空间依赖。回调另验 solveID。预热只产出几何证据。相同内容复用仅推进 validatedSeq，保留 solveSeq。失败为 no_safe_point，不得冒充 absent。`solved` 按真实 operation 和 callID 组装指令。verify 仅消费存在或命中证据，零投递、零动作 ID。普通显式坐标保留 `mapped → authorize → post → submit`。

**数学验收基准**　用 PipelineTests.ruleFlow 的首帧，128×96，目标 x=8 至 31、y=20 至 43，BGR 为 44、175、230。预期色度 186/255、面积 576、面积比 0.046875、最大棋盘深度 12。按现有平局规则取局部 (11,11)，源中心 (19.5,31.5)，命令索引 (19,31)。64×48 点窗口内的局部点应为 (9.75,15.75)。这些是待验证的预期，禁止把常量写入求解器。另验空心、同心双区、非等价多目标及无安全点。

### D4　处理四态和乱序事件

`consumeDetection` 在主线程只更新事实、撤销许可和登记需求。`progress` 先收集全部可观察节点状态，再择一放行。不能因第一个节点有歧义就饿死独立根。

| 状态 | 当前许可 | 记录与转移 |
|---|---|---|
| found | 最新有效且匹配唯一，或显式等价双区 | 更新 occurrence、registry 和 epoch。激活键未消费才求解。expected 或 verify 只检查存在，不发输入 |
| absent | 禁用旧点，撤销审批 | 在可信可观察范围内才记录 gap。wait 等待，review 只阻塞该节点。advance 必须为持续节点、曾成功交付、当前条件在 down 后有效、范围仍可见。首次空帧不能完成 |
| ambiguous | 禁止猜测及确认消失 | 保留上次激活，发起一次有证据的 review。若歧义涉及同一操作范围，其他可能冲突的节点也暂缓 |
| unobservable | 暂停该范围，不推断消失 | 保留触发记忆，不清策略，不按帧请求。待范围恢复重新检测。确实发生绑定或几何改变仍走 geometryChanged，绝不跨范围沿用旧授权 |
| found 但无安全点 / validate 失败 | 禁止投递 | 标记 no_safe_point 或 validation_failed，不能转成 absent。对重试无意义的同一证据只复核一次 |

每次投递后把实际观察到的可信消失记录成 `latestGap(seq,shown,phaseVersion,actionID)`。候选与活动交接时先移交证据再释放，不能只留最后一帧。检测与 receipt 两侧调用同一结算逻辑。只在同动作、同阶段、成功 L1、down>0、gap.seq 晚于源帧且 gap.shown 晚于 down 时认可间隔。若随后已有有效再现，按触发策略重启一次。advance 要求当前仍然可信缺失。帧被合并、范围被遮挡、旧证据换时间戳或单纯发生冲突都不证明消失。显式 follow 的 appearance 和 replacement 分别保持原有可见间隔与丢失复核合同。

### D5　投递前的最后复验

1. `eligible` 检查 final、ready、!stopped、!expired、stamp、intentID、phaseVersion、绑定 token、instanceID、epoch、solveID、dependency、触发许可，以及未决输入。`drive` 在授权前、授权后、最后 drain 后重新取 registry 当前解。只有同一求解身份且证据仍成立才能复用批准。审批结果不得替换成另一个实例的点。保留用户拒绝和旧审批迟到语义。
2. `submit` 仍为唯一调度入口。把所有最终校验放在分配记录和发给 Surface 之前。普通显式请求仍走现有 post。给 [Runtime L80~94](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Runtime.swift#L80-L94) 的 RTInputSurface **新增** `postBound(command:source:clickWindow:search:validate:completion:)`，只供 V3 本地 click、doubleClick、rightClick。定义所需类型仅用 RTCommand、RTFrame、CGRect、闭包和标准类型，避免 Frame 套件引入 TaskContext。V2 原方法签名、默认参数和路径保留。
3. 在 RTSurface 内将 [Surface L693~706](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Surface.swift#L693-L706) 的公共实现提取成内部 postImpl，原 post 传 nil 条件。postBound 传搜索区域及 @MainActor 的再校验闭包。plainClick 和异步 deliver(0) 均在真正提交之前做检查。规则核对整段搜索区，模板核对整个搜索域，AX 用最新焦点、唯一性与指向控件复验。坐标复用 Surface 原来的单次换算。不要在持有 Surface.lock 时调用 AX、adapter.validate、emit 或调度器。
4. 物理边界先取 latest，锁外验证 geometry、覆盖域和当前作用域，再锁内对照同一快照、generation、截止和 closed，成功才发送第一包。`postBound` 对明确未发的过期快照返回 `.staleBeforeDown`，与 `.finished(ok:down:)` 分开。已报 post 的过期尝试必须以同 actionID 结算为未投递，清 outstanding、feedback、posted、对应 submitted、预留 token，保留审计，投递失败事件让动画队列出队。只在有更新证据时重选。先前已交付记录不能因本次失败丢失，故 submitted 的旧值在预留时暂存并可恢复。真正失败继续 post_failed，down>0 后失败继续 partial_input。
5. `submit` 调用 surface 后才写 history，回调继续用 DispatchQueue.main.async 入队，避免同步返回早于登记。异步复验捕获不可变 action 身份和 stamp，不能调用要求 outstanding 为空的 eligible 自己挡住自己。为这一步单设 `stillAuthorized(inputID:proof:)`，允许唯一在途者就是当前动作。同步 plainClick 可按预留 token 核对。改口、撤销、过期先使 token 失效。保留 [Surface L773~825](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Surface.swift#L773-L825) 拖动中断后的释放行为，V2 与普通拖动不走 postBound。
6. `receipt` 一次性移除 outstanding。旧版本回执仍结算历史，不驱动新动作。成功 local 回执写 lastClick，保持当前“上一笔本地落点”的数学语义。普通工具仍交 model.noteReceipt，不把本地点击伪装成 function_call 的逐步回执。[Runtime L369~373](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Runtime.swift#L369-L373) 的 confirmEffect 独立保留。像素变化只写 changed。计划条件成立只记录节点证明，不能自动写 confirmed。

**怎么验收**　运行 F05 至 F09 和 F12 相关回归。以可控制的回调顺序分别重现检测先到、回执先到、迟到旧解、重复回执、授权中改口、异步首包前冲突。必须检查实际记录的 down 次数，不能只数 post 事件。记录稳定搜索域在连续入帧时的有效投递数、过期丢弃数和最长无进展时间。报告线程与锁的实际位置。仅测试替身通过时，真实 AX 和 CGEvent 行为继续列为未验证。

## E　同一需求只发一次，独立复核不取得执行权

### E1　统一准入

1. 在 PersistentTaskContext 保存 pendingNeeds 和 requestsByNeed。用 `(taskID, revision, geometry, cause, intentID?, step?, predecessorAction?, observationVersion, evidenceVersion)` 表示需求，状态为 queued、inFlight(requestID)、consumed、parked。请求角色与需求身份分开。
2. 观察版本由绑定范围内的有效变化决定，包括匹配状态、相关候选位置、数量与特征。效果版本只由该需求依赖的交付结果、节点证明、可信间隔、撤销等变化推进。不能用新帧号、请求号、callID、随机 adapter、描述改写或时间经过冒充新证据。无绑定整图复核采用固定基线，并说明无关动画仍可能影响判断。
3. initial、intent、geometry、lookahead、next_action、missing、ambiguous、no_safe_point、effect_review、plan_review 都从 launch 准入。相同前驱与观察的 lookahead 和 next_action 在建键前归并为同一逻辑需求，角色仍各自记录。保留 f6b5b5d 已有的普通点击静止等待。右键和双击需区分实际局部变化、显式效果及无关整图变化。尚未获得 down 的观察只能支持预取，不能独立授予输入权。
4. `launch` 返回 Bool。先检查未停止、未过期、ready、授权世代、有效证据、队列空位及 queued 状态。准入后分配 requestID，写 inFlight 并安装 Batch，再 register、记录事件、复验所有权、启动 flow。失败时不丢 owner，不消耗 note 或 childAttempted。检查所有调用处，禁止忽略返回值。不得用 sleep、频率阈值或永久禁用模型代替去重。
5. 旧计划的失败指纹按规范化的可执行字段与原节点关联。相同歧义允许首次复核，再次返回同一未解决规则时停在 parked。证据不变时不重复请求、不自旋。真实冲突、新证据或实质改口允许新需求。等价 ASR 临时稿转定稿迁移旧许可和请求，target_plan 以实际动作判断动词兼容。临时稿可推理，未定稿不能执行。

### E2　复核与独立动作并行

1. 在原 `RTActionQueue` 增加至多一个 `review: Batch?`，复用 Turn、流和事件分发。`reassess` 先登记需求并只阻塞相关节点及其依赖。计划原 SSE 未封口时先排队，继续有权进行的健康分支。对账完成后再发复核。禁止因 owner 尚在直接丢需求或清全图。
2. `advance` 处理截止和旧历史，推进计划后再判断复核。`owns` 和 `dispatch` 必须区分接收结果与执行授权。review 的 commands、response、failure 走专门分支，不能覆盖 owner、借用 successor、直接进入普通 admit、registerPlan 或 submit。保留 closing、historyOnly、early_grant、claim、窗口焦点及间距约束。
3. 复核挂起期间只放行可证明独立的其他节点。依赖关系、授权范围或焦点冲突不明时只允许后台计算。复核返回时检查完整封口、stamp、观察及动作历史。复核期间若另有输入，旧整图动作与 done 默认失效。
4. 只有一个受阻节点且返回单节点修订时，允许在既有授权内修正绑定。保留 intentID、after、phase、operation、触发、释放、完成条件、证明和已消费记录。expected 阶段只能修正验证条件，不能回到点击。无法无损归并时，须等未决输入清零、独立分支结算、原图完成或明确转入整图复核，再由普通 owner 重新校验。不能把返回工具直接插进执行中的图。
5. `reconcile` 保留原防重。`RTModel.commit` 在原锁内按 request 幂等核对，相同输出、completed、goal 重复提交不写第二轮，同 ID 异内容拒绝。保留回执前缀、顺序和 partial 验证。收到计划以 completed=0 对账，本地动作另记。失效且无动作的复核批次不写入历史。`stop/invalidate/geometryChanged/intent` 同步撤销复核。保留旧动作归属和未确认事实。

**怎么验收**　复跑 F03、F10、F11、F12、F14。固定歧义、同义计划、新 callID、新帧号、100 次 kick 应只有初始和首次复核两次启动，零输入。随后只改变相关证据，验证能再次准入。挂起 A 的复核，证明独立 B 在复核返回前确实完成允许的投递，C 在双亲证明齐全前没有投递。保留按时间排序的事件和 ID，不能以“存在多个 Task”证明并行。

## F　集成、验收与回退

### F1　先闭合构建和测试依赖

逐项核对 `mac/build.sh`、`mac/RealtimeTests/run.sh`、`tools/realtime/pipeline_probe.py` 以及独立求解探针。产品通配编译通过不能代替子套件编译通过。

- [build.sh L54](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/build.sh#L54) 生产构建使用 Realtime/*.swift。[run.sh L17~28](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/RealtimeTests/run.sh#L17-L28) 各套件按文件子集编译。Runtime 当前没有 SpatialSolver，且 [RuntimeTests L6~49](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/RealtimeTests/RuntimeTests.swift#L6-L49) 自定义 RTFrame、RTCommand、RTDecision 和 RTModel。将 Runtime 的编译清单加入 SpatialSolver.swift，给替身补 exact 比较、targetDescription、bindingKind、postBound 及实际使用的新字段。保留现有可控构造器，不能简单多链一份生产 RTCommand。新增 RTBoundResult 放在 Surface.swift，RuntimeTests 同步提供替身定义，见函数册的编译分层。
- [PipelineTests L55~93](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/RealtimeTests/PipelineTests.swift#L55-L93) 的 RecordedSurface 同步 postBound。[PersistentCases L13~18](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/RealtimeTests/PersistentCases.swift#L13-L18)、[PersistentCases L56~65](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/RealtimeTests/PersistentCases.swift#L56-L65)、[PersistentCases L98~123](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/RealtimeTests/PersistentCases.swift#L98-L123)、[PersistentCases L195~204](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/RealtimeTests/PersistentCases.swift#L195-L204) 改为四态和真实可解释的测试证据。若要保持旧指定点，用该点像素为唯一前景的真实夹具，或调整 bounds 使中心与期望一致。不要恢复 solve 闭包。保留后台线程断言，在实际 compute 的观察钩子检查。
- [PipelineTests L254~267](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/RealtimeTests/PipelineTests.swift#L254-L267)、[PipelineTests L287~293](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/RealtimeTests/PipelineTests.swift#L287-L293) 不再直接调用 target.solve / visual.analyze，改走同一 job.compute 和 detect，分别断言 ambiguous 与 absent。[pipeline_probe.py L100~104](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/tools/realtime/pipeline_probe.py#L100-L104) 已显式引入 SpatialSolver，若增加别的文件需同步。保持 [baseline.py L41](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/tools/realtime/visual/v4/baseline.py#L41) 的独立求解器构建。
- [realtime-vision-v3.md L50~54](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/docs/architecture/realtime-vision-v3.md#L50-L54)、[realtime-vision-v3.md L64~71](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/docs/architecture/realtime-vision-v3.md#L64-L71)、[realtime-vision-v3.md L152~156](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/docs/architecture/realtime-vision-v3.md#L152-L156) 在实际实施后再更新。旧历史证据保留原提交和原结论。

额外核对 AX 用例的真实编译入口。基准 Pipeline 的显式源清单没有 NamedButton.swift。若在 Pipeline 添加 AX 替身用例，同步加入所需生产文件并校验导入依赖，或在包含全量源码的 Controls 套件覆盖相同断言。离线只能用可控读取替身，不能为运行单测请求真实辅助功能权限。区分“测试了状态映射”和“实机 AX 查询已验证”。

### F2　冻结同一候选并执行离线检查

记录 HEAD 和工作区补丁标识，包含相关新增文件。检查现有脚本、平台、框架、依赖和网络目的地后，执行本次授权覆盖的命令。基准入口如下。若当前仓库入口有变化，给出实际等价命令及其映射，不能静默缩减覆盖。

```bash
git diff --check
bash mac/RealtimeTests/run.sh
PYTHONPATH=backend:. python3 -m unittest tools.realtime.test_native_trials
PYTHONPATH=backend:. python3 -m tools.realtime.pipeline_probe --runs 30
PYTHONPATH=backend:. python3 -m tools.realtime.pipeline_probe --runs 30 --paired-tail-ms 0
PYTHONPATH=backend:. python3 -m tools.realtime.pipeline_probe --runs 30 --paired-tail-ms 200
```

确认测试框架实际收集了预期用例。若 unittest 未发现用例，查仓库既有运行器并按实际框架运行，零用例不算通过。确认回环仅访问本机且使用夹具。检查总脚本退出码、各子套件输出、跳过项及有效计数。确认全部生产 Swift 源在目标 SDK 上可以编译，未获签名或安装授权时仅选择无签名、无启动的构建核对。没有相应环境则保留未验证状态。

### F3　逐项验收表

下表为期望值，初始状态统一为 NOT_RUN。每个编号都要有独立结果。组合用例存在多个场景时逐场景列出。若一次运行覆盖多项可复用同一证据，指出各项对应断言。

| ID | 夹具或操作 | 必须成立的断言 |
|---|---|---|
| F01 | ModelTests 同一授权下输入“持续点击”“请一直点”“不要持续点击”、英文改述、单次点击 | 暴露同一工具集合和同一静态指令。有效 click 参数 {"x":1,"y":1} 可解码，持续 / 单次计划均可。显式按钮仍仅原三个工具 |
| F02 | ToolCallsTests 新旧 JSON、重复边、环、前向引用、布尔坐标、空谓词、混合绑定、无出口持续父节点 | 等价输入规范化相同。非法输入在投递前拒绝。唯一终点和旧图验证均保留 |
| F03 | ModelTests 分片、乱序、重复 ID、终包改参数、丢 completed、封口后追加工具、同 request 重复 commit | 完整项只投递一次。尾包冲突停止并保留已发历史。同内容重复提交不加轮次，异内容拒绝。工具拒绝与尾包错误可区分 |
| F04 | IngressTests 原尺寸 PNG，顺序处理 100、102、104 与完全一致帧 | 解码第三图像读到 104。同内容有复用。旧 V2 配置对照不变，缩放映射、旧请求和碰撞测试保留 |
| F05 | PipelineTests 让每种适配器依次遇到唯一、缺失、重复、不可观测。增加色差 1 的跨阈值用例 | 候选和活动给出一致四态。读不到 AX 或遮挡不能放行 advance。出现两个匹配时零误投 |
| F06 | ruleFlow 首帧、空心图、同心双区、无安全点、模板、AX、普通坐标 | 首帧 (19,31)，空心点在前景，同心区面积 [72,1]。分割失败零点击，其他合法路径 method 正确，verify 零输入 |
| F07 | PersistentCases 依次注入 A、平移 A、变色 B、空帧、同样 B。每次有可用回执，missing=wait。单次节点复核不再发动作 | 以完整有序检测计，once 1 次，appearance 2 次，replacement 3 次，relocation 4 次。改变授权或遮挡不算消失 |
| F08 | 先到空帧再到 L1，以及 L1 先到。另测空帧早于 down、空帧被完全合并、空帧后目标恢复 | 两种有效顺序结果相同。早于 down 和不可证明间隔不重启。恢复后不能用历史空帧完成。无动作首次空帧不完成 |
| F09 | 延迟求解、延迟授权或异步右键，在原落点 33×33 外但 ROI 内增加第二对象，或换层、换意图、过期 | 不得向失效目标发 down。明确未发按 stale 结算，部分输入必须停止，旧回执不复活。持续高帧率且 ROI 不变能继续进展 |
| F10 | 固定歧义输入，连续返回同义规则，更换 callID 和帧号，100 次 kick | 仅初始与首次复核两次启动，零动作。改变对应证据才允许下一次。原普通 click 静止等待仍满足 [RuntimeTests L366~375](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/RealtimeTests/RuntimeTests.swift#L366-L375) |
| F11 | 两个独立窗口根节点，A 歧义，B 唯一，C 汇合。挂起复核，再使 B 交付 | 能重叠检测与复核，B 只发一次。无权限交叉，C 仅在两边证明齐全后推进。过期 review 不覆盖 B 或提前 done |
| F12 | 普通独立点击、提前推理、outstanding 倒序、重复回执、撤销、改口 | [ConcurrencyCases L145~175](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/RealtimeTests/ConcurrencyCases.swift#L145-L175) 的顺序对账和 [RuntimeTests L256~281](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/RealtimeTests/RuntimeTests.swift#L256-L281) 的冲突撤销保留。普通与计划共享投递入口，旧 V2 套件继续通过 |
| F13 | ControlsTests 发送真事件字典，经 data() 反序列化，再过探针读取 | 可从需求追到动作和结算，实际 trigger 无误。拒绝私有标题、坐标、键、参数及伪装标签。未导出网络事件不得算零成本 |
| F14 | 受控 transport，模型 stop、done、无动作、缺失尾包、迟到网络报告、L1 部分失败 | stop 等介入，done 与 observed 完成分开，网络无回报标未知。停机无新动作。故障能定位阶段 |
| F15 | 另行授权后，真实产品自然语言盲测，不预填按钮、不注入工具或规则。独立记录目标与 mouseDown | 每条报告工具是否自主选择、规则是否有效、识别是否唯一、求解与投递来源、独立命中、重复、漏点、停止原因、请求数及未知数。普通工具完成任务可计业务成功，不能计为持久计划激活 |

### F4　真实盲测的独立条件

只有用户明确批准的真实模型、操作范围、设备与费用边界全部覆盖本次操作时，才执行 F15。若只授权真实模型调用和记录型输入端，可核验模型选择与解析，实机命中仍未验证。不得用测试权限替代系统授权。

在真实盲测前冻结候选及任务清单。选择普通入口，保持按钮名为空。只提交自然语言与已授权画面。真实服务端不注入规则、工具答案、阈值、点击坐标或计分状态。覆盖同义改述、否定或单次请求、静止、平移、外观变化、消失再现、多候选、遮挡、改口、结束。记录配置、请求角色、工具选择、规则解码、四态、求解、最后复验、实际按下、反馈、独立计分和终止原因。对照使用相同授权和输入条件。

分开报告普通业务完成、持续计划自主激活、计划正确执行、真实命中与停止可靠性。逐条给出分母、误点、漏点、重复、无证据项、请求数和可验证用量。启动不等于服务收到，模型别名不证明服务端权重版本。发生越权、未知效果或异常停止时中止受影响运行，保留原结果，不自动重放。没有用户确定的总体性能阈值时报告实测数据，不自设达标线，不宣称可发布。

## 3　故障处理、交付和续接

### 验收状态

| 状态 | 适用条件 |
|---|---|
| PASS | 已在指定候选和环境执行，观察到全部对应断言成立 |
| FAIL | 已执行，至少一个必要断言观察到不成立。修复后保留首次失败和复验 |
| NOT_RUN | 未执行，注明未授权、环境不足或前置条件未满足 |
| UNVERIFIED | 有部分材料，但不足以证明该结论，指明缺少哪一项观察 |

BLOCKED 只描述受阻工作，不替代上述验收结果。没有新的证据或修法时，同一原因连续失败两次就停止该项重复尝试，继续独立工作。禁止放宽阈值、删除断言、吞掉错误、扩大允许工具、绕过验证、注入测试答案或用无条件等待掩盖缺陷。已有对照失败不得归到本轮，除非有同条件证据。

按以下结构交付每阶段回执。尽量复用仓库已有记录，不要求为每个字段另建文件。

```text
阶段及候选    仓库、分支、HEAD、未提交差异标识、时间、平台与工具链
实际改动      文件、原声明、最终声明、调用者、被调用者、保留行为
检查          编号、输入或事件顺序、期望、实际、命令、退出码、证据位置
结果          PASS / FAIL / NOT_RUN / UNVERIFIED，原始失败与复验分别保留
偏离与风险    触及的架构约束、是否获准、未决效果、影响的后续阶段
续接          最后已证明的状态、未证明项、下一项获准工作、回退范围
```

**最终交付必须包含以下内容。**

1. 实际工作区补丁和变更文件清单。按附录 135 处逐项给出处理状态，复用项可以按文件归组，列出发生变化的签名、新增声明、全部直接调用方及对应验证。原先 59/64/11/1 是设计分类，不能当作实际修改量。声明已由当前源码满足时保留实现和证据，不为凑数改代码。
2. 同一候选的 F01 至 F15 结果、编译及回环输出、未覆盖范围。附最少三条可还原的证据链，分别覆盖模型工具到落点、失效阻止输入、歧义复核与独立分支。注明哪些证据来自模拟输入。
3. 对照第 1 节逐条给出架构保持情况，明确 V2、模型配置、数学算法、连续视觉、授权、停机和动画路径是否变化。任何实际偏离都列出批准依据。没有批准的偏离不得作为已完成成果交付。
4. 给出按阶段逆序撤回本次差异的方法，保留用户原修改和未决回执。不要主动执行破坏性回退。代码回退不能撤销已发出的物理输入。
5. 结论分别写明“源码实施”“离线验收”“真实模型自主选择”“真实桌面命中”。未做 F15 时，只报告已证明的离线范围。不写“全量通过”“已上线”或“真实问题已修复”。

**若会话中断**，恢复时先核对候选、权限、差异、证据与未决输入。只续接仍有效的阶段。不得把完成设计、声明了函数、编译通过或模拟成功当作后续层级的验收。除非用户改变目标，持续完成其余获准工作。

## 附录　受控接口与 135 项函数对照

以下是施工范围的一部分。新增声明按所在文件分别实现。表中 L 为基准源码行号，跨版本按符号解析。同签名复用的函数不得改行为。表中明确移除的是 `RTModel.recurring(_:)`，不包括 `RTVisualRule.recurring`。同一方法只迁移一次，所有生产和测试调用方同步。

### 需新增的声明及消费方

```swift
// Intent.swift。继续使用 RTVisualRule 的原 Trigger / Missing
static func parsePredicate(_ object: Any, trigger: Trigger, missing: Missing) throws -> RTVisualRule
// ToolCalls.swift 的 RTCommand。bindingKind 为计算属性，三个 case 对应规则、模板和 AX
var targetDescription: String? = nil
var bindingKind: RTBindingKind? { get }

// Surface.swift。保持独立 Frame 套件可编译
func exactlyMatches(_ other: RTFrame, in roi: CGRect) -> Bool  // RTFrame
enum RTBoundResult {
    case staleBeforeDown
    case finished(ok: Bool, down: Double)
}
struct RTBoundCheck {
    let search: CGRect
    let validate: @MainActor (RTFrame) -> Bool
}
// Runtime.swift 的 RTInputSurface 新要求，RTSurface 在 Surface.swift 实现
@MainActor func postBound(command: RTCommand, source: RTFrame, clickWindow: UInt32?,
    search: CGRect, validate: @escaping @MainActor (RTFrame) -> Bool,
    completion: @escaping (RTBoundResult) -> Void) throws
// Surface.swift 内部方法。公开 post 与 postBound 各自适配
private func postImpl(command c: RTCommand, source: RTFrame, clickWindow: UInt32?,
    focusGuard: (@MainActor () -> Bool)?, check: RTBoundCheck?,
    motion: @escaping @MainActor (Double, Double, String, Double) -> Void,
    completion: @escaping (RTBoundResult) -> Void) throws

// Runtime.swift 的 RTFrameSlot，与旧 current 并存
func currentEvidence(_ source: RTFrame, in search: CGRect) -> Bool
// NamedButton.swift。枚举区分 value / missing / failure
private func readAttr(_ element: AXUIElement, _ key: String) -> AttributeRead
// TaskContext.swift 的 RTSpatialJob
func compute() -> RTPointResult?

// HighLoop.swift。RequestRole 仅决定批次去向，不参与重复需求的语义身份
enum RequestRole { case owner, successor, review }
enum LossReason { case absent, ambiguous, unobservable, noSafePoint, validationFailed }
private func consumeDetection(_ detection: RTDetection, for step: Int?, on sample: RTFrame)
private func stillAuthorized(inputID: Int, proof: RTPlannedAction) -> Bool
private func settleStale(_ input: Input)
private func applyReview(_ batch: Batch, on sample: RTFrame)
```

这是分文件的声明对照，不能拼成单个 Swift 文件。新类型只放在使用它的所有编译目标均可见的层。具体约束如下。

- `RTBindingKind` 在 Intent.swift 声明，原始值为 visual_rule、template、ax_title。`RTCommand.bindingKind` 仅在 op 等于 target_plan 时非空。RTVisualRule 仍为 Equatable、Sendable、Decodable。计划描述和精确名称随命令参与最终核验。
- `RTSpatialEvidence`、`RTPointResult`、`RTPointMethod`、`RTMatchSummary`、`RTNeedKey`、`RTNeedState` 及 Cause 放 TaskContext.swift。RTMatchSummary 按检测器自身的规范顺序比较。更新所有 `.ambiguous` 产生点，switch 可以忽略附带值。RTLatestWork 不跨 actor 传递 AXUIElement 或 surface。
- `RTHighLoop.Event` 以 `.tracked(RTTrackingJob, RTDetection)` 和 `.solved(RTSpatialJob, RTPointResult?)` 替换旧载荷，新增 `.staleBeforeDown(Input)`，同 receipt 一样允许停止后结算。新旧状态交接一次。staleBeforeDown 与 finished 互斥，均要求至多一次回调。
- `RTSurface.postImpl` 将旧 completion(ok,down) 的调用改成内部 finished 结果。旧 post(command:) 和 post(x:y:) 对外仍交付 Bool、Double。无 check 时不产生 staleBeforeDown。postBound 只处理三种已支持指针手势。传入的 validate 在主线程、锁外执行。不能添加一个忽略 check 的默认协议实现来让替身编译。
- `currentEvidence` 在 Runtime.live 把 slot 的方法传入 HighLoop。范围检查先验 frame.seq 和 stamp，再验覆盖域和槽中冲突。无 pending 时仍需检查已消费最新快照，不能靠“槽为空”证明正确。Surface.latest 是第一包前最后一关。
- `applyReview` 只接受尚有效的 review 和已完成响应，不能直接调用 post。`settleStale` 释放本次预留，在同一动作发出失败结算供动画消费。过期证据未变化时不自旋。`stillAuthorized` 不允许自我阻塞，不忽略其他在途输入。
- 旧版代码里同名函数很多，例如两处 submit、两处 observe。下表按文件及行号区分。WebP、Voice、KeyLease 没有求解或复核的接线任务，保持其现有职责。


### Controls.swift

| 定位与原签名 | 拟改签名 | 调用者 → 主要去向 | 局部改动或保留行为 | 验收 |
|---|---|---|---|---|
| [L61](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Controls.swift#L61) `private var sessionEnvironment: [String: String]` | 同签名，复用 | begin→RTProduct | 保持 full 和原分辨率档位 | F04 |
| [L389](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Controls.swift#L389) `private func begin(_ speech: Bool)` | 同签名，复用 | startText/startVoice→RTProduct、audit.record | 保留 None 默认和手填按钮授权，复用现有等待状态提示 | F01、F13 |
| [L50](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Controls.swift#L50) `@objc private func exportAudit()` | 同签名，复用 | 导出按钮→audit.data | 只导出当前或最近任务，不改变实时事件字典 | F13 |

### Product.swift

| 定位与原签名 | 拟改签名 | 调用者 → 主要去向 | 局部改动或保留行为 | 验收 |
|---|---|---|---|---|
| [L26](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Product.swift#L26) `init(pid: Int32, windowID: UInt32, key: String, goal: String, optical: Bool, expiry: RTSessionExpiry? = nil, environment: [String: String] = ProcessInfo.processInfo.environment, toolsEnabled: Bool, displayID: CGDirectDisplayID? = nil, workspace: [UInt32:Int32] = [:], effort: RTModel.Effort = .none, adapter: RTVisualAdapter? = nil, deadline: @escaping @Sendable () -> Double? = { nil }, emit: @escaping ([String: Any]) -> Void, confirm: @escaping (Int, Int) async -> Bool, drained: @escaping () -> Void = {})` | 同签名，改实现 | Controls.begin→RTIngress、RTSurface、RTModel、RTRuntime | 产品 toolsEnabled 开启精确全图复用，保留三种工厂、会话截止及 expiry 检查 | F04、F09 |
| [L73](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Product.swift#L73) `func start() async throws` | 同签名，复用 | Controls.begin→runtime.start | 保留租约到期终止 | F14 |
| [L83](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Product.swift#L83) `func intent(_ text: String, final: Bool)` | 同签名，复用 | RTVoice.update→runtime.updateIntent | 沿用 partial/final 输入 | F12 |

### Model.swift

| 定位与原签名 | 拟改签名 | 调用者 → 主要去向 | 局部改动或保留行为 | 验收 |
|---|---|---|---|---|
| [L656](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Model.swift#L656) `init(key: String, environment: [String:String] = ProcessInfo.processInfo.environment, configuration: URLSessionConfiguration = .ephemeral, toolsEnabled: Bool = false, legacyChat: Bool = false, desktop: Bool = false, workspace: Bool = false, effort: Effort = .high, tracking: (id:String,description:String)? = nil, encoder: RTIngress? = nil)` | 同签名，改实现 | Product.init→RTIngress、RTWire | 自建 encoder 时传 high 为精确复用开关，保留 high 的现有定义 | F01、F04 |
| [L860](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Model.swift#L860) `static func recurring(_ goal:String) -> Bool` | 移除 | highBody、decide→正则 | 删除所有依赖和相关旧断言。保留规则本身的 recurring 属性 | F01 |
| [L864](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Model.swift#L864) `private func highBody(goal: String, image: RTVisionImage, detail: String, observation: String?) throws -> Data` | 同签名，改实现 | makeRequest→RTToolStream.tools、planTool | 按授权模式组装工具，移除词面判断及追加提示，维持历史和工具调用协议 | F01 |
| [L717](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Model.swift#L717) `func makeRequest(goal: String, width: Int, height: Int, images: [RTVisionImage], lastClick: [Int], wire: RTWire, observation: String? = nil) throws -> URLRequest` | 同签名，复用 | decide、另一重载→highBody | 保留 Responses、单图、stream，V2 条件原样 | F01、F03 |
| [L798](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Model.swift#L798) `func flow(goal: String, frame: RTFrame, requestID: Int, observation: String? = nil, sink: AsyncThrowingStream<[RTCommand], Error>.Continuation) async throws -> RTDecision` | 同签名，复用 | HighLoop.launch→decide、sink | 沿用不可变请求快照，成功和异常均结束流 | F03、F11 |
| [L969](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Model.swift#L969) `func decide(goal: String, frame: RTFrame, requestID: Int = 0, lastClick: [Int] = [], observation: String? = nil, deliver: (([RTCommand]) -> Void)? = nil) async throws -> RTDecision` | 同签名，改实现 | flow、旧调度器→ingress.prepare、mapped、RTResponse | 移除 requireRecurring 与旧指标。记录三档 requested 标志，保留取消和请求来源核验 | F01、F03、F04 |
| [L996](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Model.swift#L996) `func mapped(_ batch: [RTCommand]) throws -> [RTCommand]` | 同签名，改实现 | items.deliver、decide 终包→sourcePoint | 区分规则锚与模板，映射后再验，坐标映射不能重复 | F02、F06 |
| [L78](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Model.swift#L78) `private func decode(_ id: String,_ name: String,_ args: String) throws -> [RTCommand]` | 同签名，改实现 | receive、finish→plan、RTToolStream.decode | 删普通工具和非重复计划的强制拒绝，保留 plansEnabled、显式 targetID | F01、F02 |
| [L99](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Model.swift#L99) `func receive(_ event: [String: Any]) throws` | 同签名，改实现 | RTActionStream.feed→decode、deliver | 统一验证非空可打印 ID，保留排序、互斥、封口和一次交付 | F03 |
| [L126](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Model.swift#L126) `func finish(_ response: [String: Any]) throws -> Data` | 同签名，复用 | RTActionStream.feed→decode、序列化 | 对照 callID/name/commands 两次等值。运行期 ID 不参与 wire 解码 | F03 |
| [L210](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Model.swift#L210) `mutating func feed(_ data: Data) throws -> (String, Int, Int)?` | 同签名，改实现 | RTResponse.urlSession→items.receive/finish | 按解析阶段记录拒绝、未知事件、工具和终包不符。维持未知事件拒绝 | F03、F14 |
| [L522](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Model.swift#L522) `func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data)` | 同签名，改实现 | URLSession→stream.feed、resolve/fail | 保留封口等待 EOF 和冲突拒绝。细分错误阶段，避免只留 invalid_stream | F03、F14 |
| [L571](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Model.swift#L571) `func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?)` | 同签名，复用 | URLSession→stream.finish、report.finish | 保持尾包统计与缺 completed 诊断，不能重复交付 | F03、F14 |
| [L621](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Model.swift#L621) `func noteReceipt(request: Int, action: Int, command: RTCommand, ok: Bool, down: Double)` | 同签名，复用 | HighLoop.receipt→pendingEffects | 普通动作唯一回执，保留 partial。计划动作写本地账本 | F03、F12 |
| [L821](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Model.swift#L821) `func commit(_ result: RTDecision, completed: Int, request: Int, goal: String) throws` | 同签名，改实现 | HighLoop.reconcile→pendingEffects、turns | 按 request 在原锁内幂等提交。保留逐项回执匹配与计划 completed=0 | F03 |
| [L687](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Model.swift#L687) `func cancel()` | 同签名，改实现 | finishDrain、deinit→session、ingress | 清理已提交身份缓存，保留外部 encoder 所有权 | F14 |

### ToolCalls.swift

| 定位与原签名 | 拟改签名 | 调用者 → 主要去向 | 局部改动或保留行为 | 验收 |
|---|---|---|---|---|
| [L22](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/ToolCalls.swift#L22) `init(op: String, x: Int = 0, y: Int = 0, x2: Int = 0, y2: Int = 0, dx: Int = 0, dy: Int = 0, text: String = "", modifiers: [String] = [], callID: String = "", dispatch: String? = nil)` | 同签名，复用 | 普通工具、plan→RTCommand | 新增字段用默认值，在 plan 归一化后赋值。保持普通构造 API | F02 |
| [L159](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/ToolCalls.swift#L159) `static var planTool: [String:Any]` | 同签名，改实现 | highBody→predicateSchema、原 expected schema | 发布 target.description 与 binding 专用字段，保持单独调用 | F01、F02 |
| [L178](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/ToolCalls.swift#L178) `static func plan(id: String, arguments: String) throws -> [RTCommand]` | 同签名，改实现 | RTResponseItems.decode→parsePredicate、parse、拓扑验证 | 单节点新旧格式归一化，限制重复操作与图出口，拒绝空 predicate | F02 |
| [L312](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/ToolCalls.swift#L312) `private static func command(_ op: String, _ raw: Object, _ id: String) throws -> RTCommand` | 同签名，复用 | finish→RTCommand | 沿用普通参数、键盘、滚动和 dispatch 校验 | F02、F12 |
| [L338](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/ToolCalls.swift#L338) `static func decode(id: String, name: String, arguments: String) throws -> [RTCommand]` | 同签名，复用 | RTResponseItems.decode→finish | 普通工具继续走受限解析。计划不经仅支持整数字面量的解析器 | F01、F02 |
| [L378](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/ToolCalls.swift#L378) `mutating func feed(_ event: [String:Any]) throws -> [RTCommand]?` | 同签名，复用 | 旧协议流→finish | V2 保持现有终止和错误处理 | F12 |

### Intent.swift

| 定位与原签名 | 拟改签名 | 调用者 → 主要去向 | 局部改动或保留行为 | 验收 |
|---|---|---|---|---|
| [L44](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Intent.swift#L44) `static func parse(_ object: Any) throws -> RTVisualRule` | 同签名，复用 | plan、parsePredicate→JSONDecoder、interval | 保留度量及范围验证，纯视觉字段在新增入口合并策略 | F02 |

### Ingress.swift

| 定位与原签名 | 拟改签名 | 调用者 → 主要去向 | 局部改动或保留行为 | 验收 |
|---|---|---|---|---|
| [L52](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Ingress.swift#L52) `init(environment: [String: String])` | `init(environment: [String: String], exactFullFrameReuse: Bool = false)` | Product.init、Model.init→配置 | 初始化只读开关，默认 false | F04 |
| [L63](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Ingress.swift#L63) `func offer(_ frame: RTFrame)` | 同签名，复用 | PersistentVisionState.accept→consume | 保留最新等待帧和后台预编码 | F04 |
| [L90](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Ingress.swift#L90) `func prepare(_ frame: RTFrame) async throws -> RTPrepared` | 同签名，复用 | RTModel.decide→process | 按需编码与预编码同一串行队列，保留取消 | F04 |
| [L116](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Ingress.swift#L116) `private func process(_ frame: RTFrame, speculative: Bool) throws -> RTPrepared` | 同签名，改实现 | consume、prepare→exactlyMatches、encode | V3 full 仅精确相同才复用，其他策略不动 | F04 |
| [L23](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Ingress.swift#L23) `func sourcePoint(x: Int, y: Int) throws -> (Int, Int)` | 同签名，复用 | decide.mapped→编码首图 rect | 保留左上角原点和像素中心反投影。输入范围检查不能删 | F04、F06 |

### TaskContext.swift

| 定位与原签名 | 拟改签名 | 调用者 → 主要去向 | 局部改动或保留行为 | 验收 |
|---|---|---|---|---|
| [L44](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/TaskContext.swift#L44) `func offer(_ job: Job, refresh: @escaping @MainActor (Job) -> Job = { $0 }, compute: @escaping @Sendable (Job) -> Output, consume: @escaping @MainActor (Job, Output) -> Void)` | 同签名，复用 | track、prepareCandidates、prepareSpatial→compute、consume | 一运行一等待。旧任务不能靠 discardPending 保证失效，回调另验身份 | F08、F09 |
| [L91](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/TaskContext.swift#L91) `func parents(_ i: Int) -> [Int]` | 同签名，复用 | ready、submit→after | 保留顺序默认与多父引用 | F02、F11 |
| [L92](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/TaskContext.swift#L92) `var ready: [Int]` | 同签名，改实现 | progress、prepareCandidates→parents | 按节点 phase 和 proof 判断。blocked 仅可观察，不可再投递 | F08、F11 |
| [L130](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/TaskContext.swift#L130) `func compute() -> (CGRect?, RTVisualTarget?)` | `func compute() -> RTDetection` | track、prepareCandidates→adapter.detect | 不再取 .target 或以 dirty 复用 nil | F05 |
| [L167](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/TaskContext.swift#L167) `func update(_ value: RTVisualTarget?, on frame: RTFrame)` | `func update(_ detection: RTDetection, on frame: RTFrame, instanceID: Int?, adapterToken: UUID)` | tracked、progress→registry 快照 | 保存完整检测与实例。状态、证据或身份变化作废旧解 | F05、F07、F09 |
| [L180](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/TaskContext.swift#L180) `func reset()` | 同签名，改实现 | releaseStep、accept、clearPlan→epoch | 只清注册表，节点触发与 gap 留在计划 | F07、F08 |
| [L213](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/TaskContext.swift#L213) `func accept(_ frame: RTFrame) -> Bool` | 同签名，复用 | Runtime.observe→registry.reset、encoding.offer | 保留几何变化和编码先行，窗口层次也算几何 | F04、F09 |
| [L226](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/TaskContext.swift#L226) `func stop()` | 同签名，复用 | Runtime.stop→encoding.cancel、tracking.close、spatial.close | 关闭后旧工作不能重新提交 | F14 |
| [L279](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/TaskContext.swift#L279) `func resetCandidates()` | 同签名，复用 | clearPlan→candidate.work.close | 保留全图释放入口，节点局部只关闭自身 | F11 |
| [L285](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/TaskContext.swift#L285) `func clearPlan()` | 同签名，改实现 | intent、geometryChanged、stop→resetCandidates、registry.reset | 全图失效时才用，清节点状态并撤销复核，不擦历史 | F11、F14 |
| [L297](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/TaskContext.swift#L297) `var ledger: String?` | 同签名，改实现 | HighLoop.launch→history | 加入节点证明与实例，保留未确认效果说明。避免把普通回执算两次 | F11、F13 |

### RegionBinding.swift

| 定位与原签名 | 拟改签名 | 调用者 → 主要去向 | 局部改动或保留行为 | 验收 |
|---|---|---|---|---|
| [L62](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/RegionBinding.swift#L62) `init?(rule:RTVisualRule, source:RTFrame, anchor:[Int]?, workspace:Bool)` | 同签名，复用 | Product.bindRule→windowAt、scope | 归一化区域相对授权窗口，工作空间锚仅选窗口 | F02、F05 |
| [L85](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/RegionBinding.swift#L85) `@MainActor func adapter(_ surface:any RTInputSurface) -> RTVisualAdapter` | 同签名，改实现 | Product.bindRule→detect、observesLayers、clickScope | 删除 .target 降级闭包，保留窗口和当前点核验 | F05、F09 |
| [L100](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/RegionBinding.swift#L100) `private func update(_ frame:RTFrame)` | 同签名，复用 | detect→withBGRA、memcmp | 沿用逐行比较和连续段生成，不用容差短路 | F05 |
| [L152](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/RegionBinding.swift#L152) `private func components() -> [Component]` | 同签名，复用 | detect→add、qualifies | 八连通合并和稳定排序不改 | F05、F06 |
| [L25](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/RegionBinding.swift#L25) `func qualifies(_ rule: RTVisualRule, in size: Int) -> Bool` | 同签名，复用 | components→inside | 按区域面积、填充、长宽比过滤 | F05 |
| [L34](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/RegionBinding.swift#L34) `func hasHole() -> Bool` | 同签名，复用 | detect 双区→背景遍历 | 仅在等价双区计算，复用原算法 | F06 |
| [L185](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/RegionBinding.swift#L185) `func detect(_ frame:RTFrame) -> RTDetection` | 同签名，改实现 | adapter.detect→update、components、Mask、Pair | 返回四态与真实证据。无坐标决策，保留 labels、纹理和搜索范围 | F05、F06 |

### VisualBinding.swift

| 定位与原签名 | 拟改签名 | 调用者 → 主要去向 | 局部改动或保留行为 | 验收 |
|---|---|---|---|---|
| [L8](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/VisualBinding.swift#L8) `static func make(source: RTFrame, box: [Int], surface: any RTInputSurface, window: UInt32?) -> RTVisualAdapter?` | 同签名，改实现 | Product.bindVisual→withBGRA、windowAt、clickScope | 区分重复与无匹配，返回模板证据，不构造点击 | F05、F06 |

### NamedButton.swift

| 定位与原签名 | 拟改签名 | 调用者 → 主要去向 | 局部改动或保留行为 | 验收 |
|---|---|---|---|---|
| [L13](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/NamedButton.swift#L13) `private func attr(_ e: AXUIElement, _ key: String) -> CFTypeRef?` | 同签名，复用 | rect、validate 等→AXUIElementCopyAttributeValue | 旧便捷读取保留给不需细分错误的路径。枚举使用新增 readAttr | F05 |
| [L33](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/NamedButton.swift#L33) `private func matches(_ element: AXUIElement) -> Bool` | 同签名，复用 | validate→attr | 保留授权前精确匹配，遍历另用可区分错误的检查 | F05 |
| [L43](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/NamedButton.swift#L43) `private func focused(_ app: AXUIElement, _ frame: RTFrame) -> AXUIElement?` | 同签名，复用 | unique、validate→rect | 焦点或窗口不符一律不可观测 | F05 |
| [L50](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/NamedButton.swift#L50) `private func unique(_ frame: RTFrame) -> CGRect?` | `private func unique(_ frame: RTFrame) -> Match` | adapter.detect、validate→focused、readAttr、rect | 完整遍历后区分四态。无子节点和读取错误分开 | F05 |
| [L71](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/NamedButton.swift#L71) `private func validate(_ frame: RTFrame, _ command: RTCommand) -> Bool` | 同签名，改实现 | drive、verify、postBound→unique、AX 命中 | 最后再核标题、角色、窗口、唯一性与控件矩形 | F05、F09 |
| [L85](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/NamedButton.swift#L85) `var adapter: RTVisualAdapter` | 同签名，改实现 | Product.bind、Controls.begin→unique、validate | 变换 AX 矩形，返回 axBounds。两种按钮范围不混用 | F05、F06 |

### SpatialSolver.swift

| 定位与原签名 | 拟改签名 | 调用者 → 主要去向 | 局部改动或保留行为 | 验收 |
|---|---|---|---|---|
| [L22](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/SpatialSolver.swift#L22) `init?(screenWidth: Double, windowOrigin: CGPoint, columns: Int? = nil)` | 同签名，复用 | RTSpatialJob.compute→Grid | source pixel 的 columns 等于帧宽，origin 为负半像素 | F06 |
| [L31](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/SpatialSolver.swift#L31) `func project(_ p: CGPoint) -> CGPoint` | 同签名，复用 | solve→axis | 保留实际像素格投影 | F06 |
| [L47](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/SpatialSolver.swift#L47) `func contains(_ p: CGPoint) -> Bool` | 同签名，复用 | solve、RTSpatialJob.compute→pixels | 检查投影点和重建的真实像素中心 | F06 |
| [L70](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/SpatialSolver.swift#L70) `static func solve(_ mask: Mask, regions: Pair?, previous: CGPoint?, grid: Grid) -> Solution?` | 同签名，复用 | RTSpatialJob.compute、SpatialProbe→verticalEDT、Grid.project | 保留单区和双区选择，不改系数与回退策略 | F06 |
| [L169](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/SpatialSolver.swift#L169) `private static func verticalEDT(_ dist: inout [Double], _ w: Int, _ h: Int)` | 同签名，复用 | solve→列距离变换 | 保留虚拟背景行和线性算法 | F06 |

### HighLoop.swift

| 定位与原签名 | 拟改签名 | 调用者 → 主要去向 | 局部改动或保留行为 | 验收 |
|---|---|---|---|---|
| [L21](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L21) `func revokeLocal()` | 同签名，复用 | intent、tracked、releaseStep→approval.cancel | 保留 approvalID 撤销，关联申请中的 token | F09 |
| [L101](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L101) `func changed(_ frame: RTFrame) -> Bool` | 同签名，改实现 | observe、advance、observeFeedback→agrees、changed | 双击和右键分开记录点击局部与已声明效果。保留其他工具的全图变化语义 | F10、F12 |
| [L143](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L143) `init(model: RTModel, task: PersistentTaskContext, emit: @escaping ([String: Any]) -> Void, current: @escaping (RTFrame) -> Bool, drain: @escaping () -> Void, watch: @escaping (RTFrame?) -> Void, claim: @escaping (RTFrame) -> Bool, register: @escaping (Int, Int, Int) -> Void, settled: @escaping () -> Void, end: @escaping (String) -> Void)` | `init(model: RTModel, task: PersistentTaskContext, emit: @escaping ([String: Any]) -> Void, current: @escaping (RTFrame) -> Bool, currentEvidence: @escaping (RTFrame, CGRect) -> Bool, drain: @escaping () -> Void, watch: @escaping (RTFrame?) -> Void, claim: @escaping (RTFrame) -> Bool, register: @escaping (Int, Int, Int) -> Void, settled: @escaping () -> Void, end: @escaping (String) -> Void)` | Runtime.live→现有回调 | 注入证据校验闭包，保留 claim、watch、register、settled | F09 |
| [L179](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L179) `func dispatch(_ input: Event)` | 同签名，改实现 | Runtime、工作回调、模型流、输入回调→事件路由 | 替换 tracked/solved 载荷。区分 review 与执行 owner。停止后回执仍可结算 | F05、F11、F14 |
| [L223](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L223) `private func event(_ kind: String, _ request: Int, _ version: Int, _ seq: Int, _ fields: [String: Any] = [:])` | 同签名，改实现 | log、report、tracked、solved→emit | 加入需求及来源标识，保持网络与任务 ID 归属 | F13 |
| [L242](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L242) `private func report(_ kind: String, _ input: Input, _ fields: [String: Any] = [:])` | 同签名，改实现 | drive、post、submit、receipt→event | 按 Input 身份关联解和实例，原始动画信息不删除 | F13 |
| [L254](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L254) `private func owns(_ turn: Batch) -> Bool` | 同签名，改实现 | launch、dispatch、registerPlan→队列身份 | 可接收 review，但普通授权只认 owner，closing 无追加权 | F11、F12 |
| [L258](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L258) `private func discardSuccessor()` | 同签名，改实现 | observe、admit、invalidate→child.cancel | 收口预取需求并保留冲突事实，不碰无关复核 | F10、F12 |
| [L267](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L267) `func invalidatePrediction()` | 同签名，改实现 | dispatch.conflict、observe、post→discardSuccessor、kick | 保留 promoted 首动作撤销，冲突使相关证明失效 | F09、F12 |
| [L280](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L280) `private func invalidate(keepTail: Bool = false)` | 同签名，改实现 | intent、geometryChanged、stop→cancel、historyOnly | 撤销复核和请求权，保留已产生输入的对账 | F11、F14 |
| [L299](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L299) `private func intent(compatible: Bool, ready: Bool)` | 同签名，改实现 | dispatch.revised→invalidate、track、kick | 等价稿接续在途请求，实质改口作废旧许可 | F10、F12 |
| [L328](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L328) `private func observe(_ sample: RTFrame)` | 同签名，改实现 | dispatch.frame→track、observeFeedback、kick | 推进相关观察版本，保留预取冲突与 unverifiedClicks | F08、F10 |
| [L360](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L360) `func observeFeedback(_ sample: RTFrame)` | 同签名，复用 | observe、conflict→resolveFeedback | 保留先画面后回执。像素变化不触发 L2 | F08、F12 |
| [L368](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L368) `func stop()` | 同签名，改实现 | dispatch.cancel→invalidate、clearPlan、retireFeedback | 清复核槽、预留与待决需求，未决回执记 unknown | F14 |
| [L380](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L380) `private func resolveFeedback(_ input: Input)` | 同签名，复用 | observeFeedback、receipt→history、report | 须 shown 晚于 down，变化不覆盖已确认效果 | F08 |
| [L405](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L405) `private func launch(_ sample: RTFrame, after parent: Batch? = nil, note: String? = nil)` | `@discardableResult private func launch(_ sample: RTFrame, need: RTNeedKey, role: RequestRole, after parent: Batch? = nil, note: String? = nil) -> Bool` | advance→register、model.flow、dispatch | 唯一请求准入点，原子去重。先占位再发事件，拒绝时调用者不丢原 owner | F10、F11 |
| [L468](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L468) `private func fail(_ turn: Batch, _ why: String)` | 同签名，改实现 | dispatch.failure、admit→end、discardSuccessor | review 失败只阻塞受影响分支，已发动作的坏尾包仍终止 | F03、F11 |
| [L483](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L483) `private func admit(_ commands: [RTCommand], to turn: Batch)` | 同签名，改实现 | dispatch.commands→queue、kick | 去除复核进入普通授权的可能。保留计划独占、封口与有序入队 | F02、F11 |
| [L505](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L505) `private func track(_ sample: RTFrame)` | 同签名，改实现 | observe、intent→tracking.offer | 构造新 job，不再传 previous/base，token 与 phaseVersion 随工作保存 | F05、F09 |
| [L523](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L523) `private func tracked(_ work: RTTrackingJob, _ output: (CGRect?, RTVisualTarget?))` | `private func tracked(_ work: RTTrackingJob, _ detection: RTDetection)` | dispatch.tracked→consumeDetection、registry.update、prepareSpatial | 状态不可降级。迟到结果不得回滚进度，条件相同时复用计算保留来源 | F05、F08 |
| [L559](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L559) `private func targetLost(_ sample: RTFrame)` | `private func targetLost(_ sample: RTFrame, reason: LossReason, step: Int?)` | tracked、solved、drive→reassess 或暂停 | 分别标记 absent、ambiguous、unobservable、noSafePoint、validationFailed | F05、F10 |
| [L593](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L593) `func geometryChanged()` | 同签名，改实现 | dispatch.frame→surface.invalidatePending、clearPlan、invalidate | 清旧证据及复核，不清已发动作。重建几何需求 | F09、F14 |
| [L612](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L612) `private func prepareSpatial()` | 同签名，改实现 | tracked、progress、receipt、solved→spatial.offer、job.compute | 统一求解点。预热不授权，保留 solveSeq，依赖变化重新求解 | F06、F09 |
| [L618](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L618) `func reusable(_ j: RTSpatialJob) -> Bool` | 同签名，改实现 | prepareSpatial→求解键 | 原 stamp/epoch/dependency 加 adapterToken、instanceID。回调另验 solveID | F09 |
| [L641](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L641) `private func solved(_ work: RTSpatialJob, _ command: RTCommand?)` | `private func solved(_ work: RTSpatialJob, _ point: RTPointResult?)` | dispatch.solved→prepareSpatial、event、kick | 消费点而非假 click，验来源与 mask，构造实际操作或验证点 | F06、F09 |
| [L668](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L668) `private func registerPlan(_ batch: Batch, on sample: RTFrame)` | 同签名，改实现 | advance→RTTaskPlan、SemanticIntent、reconcile、progress | 仅首次注册时分配节点身份。计划项接收与 SSE 成功分开记录 | F03、F07、F13 |
| [L700](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L700) `private func reassess(_ note: String, cause: String = "lost_binding")` | `private func reassess(_ note: String, cause: Cause, step: Int?, on sample: RTFrame)` | progress、targetLost→登记需求、kick | owner 在途时排队，保留图和有证据的动作历史 | F10、F11 |
| [L713](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L713) `private func prepareCandidates(_ graph: RTTaskPlan, on sample: RTFrame)` | 同签名，改实现 | progress→bindRule、bindVisual、bind、work.offer | 同一 detector，阶段切换更换候选。适配器构造失败显式复核 | F05、F08 |
| [L741](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L741) `private func releaseStep()` | 同签名，改实现 | targetLost、completeStep、progress→revokeLocal、registry.reset | 移交 gap 和最新观察，只释放活动节点资源 | F07、F08 |
| [L751](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L751) `private func completeStep(_ graph: RTTaskPlan, index:Int, sample:RTFrame, condition:String)` | 同签名，改实现 | progress→releaseStep、end 或 kick | 写入节点证明。仅唯一完成终点且 SSE 已对账才结束 | F08、F11、F14 |
| [L768](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L768) `private func progress(on sample: RTFrame)` | 同签名，改实现 | advance、registerPlan→prepareCandidates、completeStep、drive | 先结算再处理所有可观察节点，最后择一行动。expected 不能回到原 click | F07、F08、F11 |
| [L884](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L884) `private func eligible(_ plan: RTPlannedAction, _ policy: SemanticIntent) -> Bool` | 同签名，改实现 | drive→缓存、触发、授权核验 | 增加截止、求解身份、绑定 token、证据覆盖与跨通道未决去重 | F07、F09 |
| [L908](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L908) `private func drive(_ policy: SemanticIntent)` | 同签名，改实现 | progress→eligible、confirm、validate、submit | 授权前后重取有效解，拒绝不转移给另一实例。verify 不触发物理输入 | F06、F09 |
| [L972](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L972) `private func kick()` | 同签名，复用 | 多事件→drain、advance | 保留事件合并，未发生状态变化时不得自旋 | F10 |
| [L983](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L983) `private func advance()` | 同签名，改实现 | kick→progress、launch、reconcile、authorize | 先对账再推进计划和受限复核，保留普通点击静止等待、预取和独立交接 | F10、F11、F12 |
| [L1103](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L1103) `private func park(_ turn: Batch, on sample: RTFrame)` | 同签名，改实现 | advance→watch、kick | 模型 stop 或无工具时 park 绑定证据基线，避免静止重发 | F10、F14 |
| [L1112](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L1112) `private func reconcile(_ turn: Batch, _ result: RTDecision) -> Bool` | 同签名，改实现 | registerPlan、advance→model.commit | 原 turn.reconciled 快路保留。复核按原请求与执行次序提交 | F03、F11 |
| [L1132](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L1132) `private func independentWindow(parent: Batch, child: Batch) -> UInt32?` | 同签名，复用 | advance、valid→clickScope、separate | 保持 independent_last、同窗、间距与焦点条件，review 不能借用 | F12 |
| [L1153](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L1153) `private func canSend(_ command: RTCommand, in turn: Batch) -> Bool` | 同签名，复用 | advance、post→clickScope、separate | 保留同轮流水。计划不绕过 outstanding | F12 |
| [L1171](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L1171) `private func valid(_ command: RTCommand, in turn: Batch) -> Bool` | 同签名，改实现 | authorize、post→independentWindow、agrees | 补上跨通道未决点击的拦截，保留键盘焦点与拖动双端 | F09、F12 |
| [L1194](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L1194) `private func authorize(_ command: RTCommand, in turn: Batch)` | 同签名，复用 | advance→valid、confirm、post | 保留普通工具确认前后校验 | F12 |
| [L1225](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L1225) `private func post(_ command: RTCommand, in turn: Batch, window: UInt32?, scoped: Bool, pipelined: Bool)` | 同签名，改实现 | authorize→claim、submit | 显式动作标记 explicit，不改输入坐标。不赋予 review 执行权 | F06、F12 |
| [L1265](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L1265) `private func submit(_ input: Input, batch turn: Batch?, window: UInt32?, pipelined: Bool)` | 同签名，改实现 | drive、post→surface.postBound 或 post、history | 本地证据与 token 绑定，保存求解来源和父证明，明确未发时回滚预留 | F08、F09、F13 |
| [L1330](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/HighLoop.swift#L1330) `private func receipt(_ input: Input, ok: Bool, down: Double, at: Double)` | 同签名，改实现 | dispatch.receipt→model.noteReceipt、resolveFeedback、kick | 去重、迟到、partial 保持。合并 gap，分开记录投递、可见与独立确认 | F08、F12、F14 |

### Runtime.swift

| 定位与原签名 | 拟改签名 | 调用者 → 主要去向 | 局部改动或保留行为 | 验收 |
|---|---|---|---|---|
| [L21](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Runtime.swift#L21) `func claim(_ source: RTFrame) -> Bool` | 同签名，复用 | post→slot.prediction | 普通预取首动作原子认领 | F12 |
| [L31](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Runtime.swift#L31) `func offer(_ next: RTFrame) -> Bool` | 同签名，复用 | start 的 onFrame→帧槽 | 保留最新帧、冲突和覆盖证据，冲突不能证明消失 | F08、F09 |
| [L58](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Runtime.swift#L58) `func current(_ source: RTFrame) -> Bool` | 同签名，复用 | HighLoop.current→帧槽 | 保留容差检查，新增 currentEvidence 供活动证明 | F09 |
| [L174](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Runtime.swift#L174) `init(surface: any RTInputSurface, model: RTModel, goal: String, adapter: RTVisualAdapter? = nil, bind: ((String) -> RTVisualAdapter?)? = nil, bindVisual: ((RTFrame,[Int]) -> RTVisualAdapter?)? = nil, bindRule: ((RTVisualRule,RTFrame,[Int]?) -> RTVisualAdapter?)? = nil, encoding: RTEncodingPort? = nil, deadline: @escaping () -> Double? = { nil }, emit: @escaping ([String: Any]) -> Void, confirm: @escaping (Int, Int) async -> Bool, waitForFeedback: Bool = true, drained: @escaping () -> Void = {})` | 同签名，复用 | Product.init→PersistentTaskContext | 保留三工厂注入。lazy live 另接 currentEvidence | F05、F09 |
| [L195](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Runtime.swift#L195) `private func finishDrain(networkExpired: Bool = false)` | 同签名，改实现 | settled、stop、networkEvents→model.cancel、drained | 报告收口状态，统计网络缺失，不丢迟到输入 | F14 |
| [L205](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Runtime.swift#L205) `private func networkEvents(_ id: Int)` | 同签名，改实现 | register→model.setNetworkSink、record | 依据真实请求号映射网络结果及 effort，标明未发送 | F13 |
| [L223](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Runtime.swift#L223) `private func record(_ fields: [String: Any], _ revision: Int? = nil, id: Int? = nil, action: Int? = nil)` | 同签名，改实现 | networkEvents、stop→emit | V3 完成事件绑定真实归属，不套 V2 的零初值 | F13 |
| [L258](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Runtime.swift#L258) `static func matchesVerb(_ prompt: String, command: RTCommand?) -> Bool` | 同签名，改实现 | advance→intentKey | 等价别名遇 plan 时检查实际动作，禁止误将 target_plan 当动词 | F12 |
| [L277](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Runtime.swift#L277) `func updateIntent(_ text: String, final: Bool)` | 同签名，复用 | Product.intent→live.dispatch 或 V2 schedule | 保留停止、空白、等价修订。迁移需求交给 high 路径 | F12 |
| [L311](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Runtime.swift#L311) `func start() async throws` | 同签名，复用 | Product.start→surface.start、slot.offer | 保留启动及投帧，避免另一条捕获链 | F04 |
| [L330](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Runtime.swift#L330) `func stop(_ reason: String)` | 同签名，改实现 | Product.stop、live.end→slot.close、live.cancel、finishDrain | 已有完成区分保留，补归属和 drain 缺失计数 | F13、F14 |
| [L369](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Runtime.swift#L369) `func confirmEffect(actionID: Int, success: Bool)` | 同签名，改实现 | 独立确认方→history | 只接受合法 unknown/changed 转移，补 effect 事件 | F13 |
| [L377](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Runtime.swift#L377) `private func drainFrame()` | 同签名，复用 | start、HighLoop.drain→slot.takeBurst、observe | 保留先 conflict 再 frame | F09 |
| [L385](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Runtime.swift#L385) `private func observe(_ frame: RTFrame)` | 同签名，复用 | drainFrame→vision.accept、live.dispatch 或 V2 | 不改两套调度的路径边界 | F04、F12 |
| [L437](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Runtime.swift#L437) `private func schedule()` | 同签名，复用 | 旧调度器→model.decide | V2 函数体冻结 | F12 |

### Surface.swift

| 定位与原签名 | 拟改签名 | 调用者 → 主要去向 | 局部改动或保留行为 | 验收 |
|---|---|---|---|---|
| [L118](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Surface.swift#L118) `func sameGeometry(as other: RTFrame) -> Bool` | 同签名，复用 | 捕获、检测、投递→几何比较 | 保留 binding、捕获区域、显示器与窗口层次 | F09 |
| [L173](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Surface.swift#L173) `func agrees(with newer: RTFrame, x: Int, y: Int) -> Bool` | 同签名，复用 | 普通输入、反馈→matches | 保留原邻域容差，禁止单凭该结果证明区域唯一 | F05、F09 |
| [L186](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Surface.swift#L186) `func changedRegion(from old: RTFrame) -> CGRect?` | 同签名，复用 | Ingress 其他策略→matches | 保持原用途，移除活动目标的 dirty 门 | F04、F05 |
| [L441](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Surface.swift#L441) `private func accept(_ image: CVPixelBuffer, shown: Double, received: Double) -> Bool` | 同签名，复用 | SCStream→pool.capture、mode.deliver、handler | 保持捕获顺序。合帧丢失的间隔不得推定 | F08 |
| [L493](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Surface.swift#L493) `@MainActor func observesLayers(_ frame:RTFrame) -> Bool` | 同签名，复用 | Region.adapter→workspaceWindows | 可见性复验，不能由窗口编号代替 | F05、F09 |
| [L673](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Surface.swift#L673) `@MainActor func clickScope(_ command: RTCommand, source: RTFrame) -> UInt32?` | 同签名，复用 | adapter.validate、independentWindow→foregroundWindow | 沿用工作空间与桌面真实路由 | F09、F12 |
| [L693](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Surface.swift#L693) `func post(command c: RTCommand, source: RTFrame, clickWindow: UInt32? = nil, focusGuard: (@MainActor () -> Bool)? = nil, motion: @escaping @MainActor (Double, Double, String, Double) -> Void = { _,_,_,_ in }, completion: @escaping (Bool, Double) -> Void) throws` | 同签名，改实现 | 普通 submit、V2→postImpl | 公开签名不变，普通路径内部传 nil 校验 | F09、F12 |
| [L839](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Surface.swift#L839) `@MainActor func deliver(_ index: Int)` | 同签名，改实现 | postImpl→accepts、物理事件 | 第一包发出前检查证明，保留后续键盘包焦点检查 | F09 |
| [L895](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Surface.swift#L895) `private func plainClick(x: Int, y: Int, source: RTFrame, clickWindow: UInt32?, completion: @escaping (Bool, Double) -> Void) throws` | `private func plainClick(x: Int, y: Int, source: RTFrame, clickWindow: UInt32?, check: RTBoundCheck? = nil, completion: @escaping (RTBoundResult) -> Void) throws` | postImpl、旧坐标重载→CGEvent | 锁外确认最新证据、锁内确认快照和 generation，保持同步 down/up | F09 |

### SessionAudit.swift

| 定位与原签名 | 拟改签名 | 调用者 → 主要去向 | 局部改动或保留行为 | 验收 |
|---|---|---|---|---|
| [L24](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/SessionAudit.swift#L24) `func record(_ event:[String:Any])` | 同签名，改实现 | Controls.begin→events | 过滤事件、字段和枚举。保留内部整数和 UUID，不收任意 target_id | F13 |
| [L37](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/SessionAudit.swift#L37) `func data() throws -> Data` | 同签名，改实现 | Controls.exportAudit→JSONSerialization | 输出 version 2、starts、events，导出无副作用 | F13 |

### Optical.swift

| 定位与原签名 | 拟改签名 | 调用者 → 主要去向 | 局部改动或保留行为 | 验收 |
|---|---|---|---|---|
| [L12](https://github.com/mor765504-gif/Mimi-Superagent/blob/f6b5b5dbffa518ef9841ed0f27e029ccdedd565f/mac/Realtime/Optical.swift#L12) `mutating func accept(_ event: [String:Any]) -> [[String:Any]]` | 同签名，复用 | Optical.ingest→按动作顺序输出 | 投递成功前不绘制成功动作，明确未发也要有失败结算 | F09、F13 |

## 基准文件

以上契约取自同一轮审查的两份文件。保留基准以便追溯。

- `Mimi-V3-f6b5b5d-Implementation.md`
- `Mimi-V3-f6b5b5d-Functions.md`
