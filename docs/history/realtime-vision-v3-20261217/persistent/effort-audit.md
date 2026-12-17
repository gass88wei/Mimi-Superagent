> 历史专项记录。预设双峰追踪器和专用启动入口已退役。相关数字不代表通用 GUI 性能，撤回据此作出的通用速度对比。

# Mimi 持久双峰靶的 High 复测与专项性审计

2026-12-17。结论限于“反复点击画面中唯一的亮蓝色双峰目标”。本次没有发现执行器读取靶场答案或生成虚假命中的证据。靶场规则与专用检测器高度匹配，正式计分不包含逐目标的模型理解。以此宣称通用 GUI 或模型推理快 20 倍缺乏依据。

## 实测

| 指标 | 上次 None 完整轮 | High 完整轮 |
|---|---:|---:|
| 提交至首次动作就绪 | 2102.18 ms | 1159.75 ms |
| 提交至开始计分 | 2181.73 ms | 1233.42 ms |
| reasoning_tokens | 0 | 23 |
| 会话请求 / 计分期间请求 | 1 / 0 | 1 / 0 |
| 计分命中 / 靶内误点 | 1788 / 0 | 1788 / 0 |
| 显示至按下均值 | 14.20 ms | 14.40 ms |
| P50 / P95 | 14.23 / 15.97 ms | 14.39 / 16.41 ms |
| 本地提取和求解 P50 | 2.15 ms | 2.17 ms |
| 未完成目标 | 1 | 1 |

[High 逐击表](dual60-high.csv)与[None 逐击表](dual60-live.csv)中全部 1788 个坐标对逐项完全相同。两个完整轮使用同一台 Mac、同一二进制、同一素材目录和种子。应用和靶窗的 SHA-256 与[此前记录](dual60-live.md)一致。没有改变发布默认值。服务端 HTTP 200，模型别名匹配。CLI 的 High 沿用 --native-tools 默认 high，None 显式传入 --effort none。每轮只有一次模型请求，首请求耗时的差异无法用来判断哪个档位启动更快。

### 首次失败与最后一次事件

[High 首轮](dual60-high-failed.csv)使用原计分脚本。首动作就绪 4341.31 ms，46 个推理 token。靶窗记录 1787 次有效命中，0 误点。截止前 2.52 ms 发起最后一次投递，截止后 6.16 ms 收到 ok=false、down=0 的回执。运行时报告 post_failed，旧脚本抢先关闭了独立靶窗，缺少 complete。原判定 FAIL 保留，不补造结束事件，不计入正式成绩。

[917a373](https://github.com/mor765504-gif/Mimi-Superagent/commit/917a373) 仅修改计分脚本及回归测试，使截止后的 post_failed 先等待独立结果，再保留 FAIL。25 项测试通过。复测应用和靶窗二进制没有改变。第二轮有完整 complete，运行时停止原因为 deadline，计分 PASS。最后一击在 59.974812 秒。另一次尝试在截止前约 1 ms 开始，在截止后约 5.71 ms 收到失败回执，down=0，没有对应的物理按下或计分。该失败仍记录在 failed_receipts 中。两次 High 均未记录截止后的按下。

## 路径审计

1. [启动器](https://github.com/mor765504-gif/Mimi-Superagent/blob/917a373/tools/realtime/native_trials.py#L1014-L1058) 将素材路径及种子交给靶窗。应用得到进程和窗口绑定、任务模式、密钥和单调时间截止点。没有发现将答案位置、目标掩膜、种子或下一图传给执行器的路径。未做封闭沙箱下的所有系统调用跟踪。
2. [目标生成](https://github.com/mor765504-gif/Mimi-Superagent/blob/0a5ddab/tools/realtime/visual/v4/dual60.py#L14-L56)主动重排到相邻目标无交叠。[适配器](https://github.com/mor765504-gif/Mimi-Superagent/blob/0a5ddab/mac/Realtime/DualTarget.swift#L88-L119)使用固定亮蓝阈值和唯一连通域，[对应触发规则](https://github.com/mor765504-gif/Mimi-Superagent/blob/0a5ddab/mac/Realtime/DualTarget.swift#L205-L230)将不重叠前景判为新实例。180 项循环仅 105 个掩膜，完整轮只出现 47 个不同落点。对同一目标变化的第 181–1788 击与前一周期完全一致。
3. [计分器](https://github.com/mor765504-gif/Mimi-Superagent/blob/0a5ddab/tools/realtime/MimiTarget.swift#L303-L332)在独立进程的鼠标回调读取掩膜判分。离线核验了全部素材哈希、实际落点所在像素、动作编号与系统回执。最大 Q 投影误差小于 0.000061 pt。每轮独立检验，计分不含热身，不统计靶外事件。
4. [产品入口](https://github.com/mor765504-gif/Mimi-Superagent/blob/0a5ddab/mac/Realtime/Product.swift#L158-L173)明确指示模型注册 follow_target。模型不为之后的 1788 个目标逐次选择位置。High 没有把语义请求重新放回点击关键路径。

## 离线扰动

[探针](../../../../mac/RealtimeTests/DualScopeProbe.swift)直接调用相同检测器，未请求模型或发送鼠标输入。每项 24 个新生成位置，固定 640×640 图像。蓝色哑铃得到 24 个有效解。相同几何换为绿色，或保留蓝色并增加第二个不相连的蓝块，分别得到 0 个解。蓝色整体平移 1 pt 后仍有 24 个有效解，但没有生成新的实例键。换色和多目标是边界检查，不能计为原任务误点。以上说明强烈的任务专用性，没有证据证明使用坐标查表。

建议将成绩命名为“单一蓝色目标连续追踪吞吐量”。若要评估通用 GUI 能力，需要在冻结适配器后，盲测用户临时指定的目标、相似干扰物、部分重叠与真实应用状态变化，并单列初始化时间和模型调用次数。
