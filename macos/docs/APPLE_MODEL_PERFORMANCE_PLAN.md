# 言泉输入法 macOS 与 iOS 模型性能开发计划

2026-12-10 · 产品与源码基线为 [`tonyxia2016/cassotis-ime@adfa0ee`](https://github.com/tonyxia2016/cassotis-ime/commit/adfa0eef51786bce2194ea7c79899995b9b3cd11)。本文是实施计划。下文分别标明已有结果、发布门槛和待测收益。

## 优先级与交付顺序

| 顺序 | 可独立验收的改动 | 决定上线的证据 | 估算 |
|---|---|---|---:|
| M0 | 修正 iOS 批回放中断计数，补两端分段计时与模型调用计数 | 单次中断只消费一次，能将一个按键关联到用户真正看到的候选和最终正文 | 2–3 人日 |
| M1 | 共享字符模型的 Tab 续写按原置信度提前停止 | 同后端、同工作量的保留文字与分数相同，实际图执行次数下降 | 1–2 人日 |
| M1 同期 | macOS 正式 IMK 的按键帧序、提前中断窗口和等待归因 | 带模型的真实路径复现后，才启用范围受限的编辑键优化 | 1–2 人日测量 |
| M2 | 已失效的后台任务及被新编辑打断的前台重排，在安全点退出 | 过期图、前台等待下降，轮询能结束，确认键和点选仍提交正确正文 | 2–4 人日 |
| 按设备数据选做 | Core ML 续写末行转换、超时线程、两端候选界面、短语表 | 每项独立测量，在目标设备上达到其对应收益 | 每项 0.5–2 人日 |
| 发布 | 质量、真实宿主、降级设备、半小时连续输入和单项回滚 | 各平台发布记录包含设备、分母、产物与仍缺的实测 | 2–3 人日 |

按一名熟悉项目的开发者估算，设备、签名和语料准备时间另计。优先交付 M0、M1。macOS 帧序测量可以与 M1 同期开展。M2 的竞态夹具、前台等待和过期工作基线先于任何调度改动。

## 证据与测量边界

**12 月 9 日的 M1 Pro 对照。** 在 macOS 27.2.1 上从基线独立导出和构建，关闭学习，简体词库，评分及纠错两宿主都报告 Core ML 就绪。55 句、1,519 键，每键轮询至 pending 清零或满 900 ms 即取样，保留服务正常时限。第二轮重新导出源码、编译并完整重跑。限时取样与模拟普通快打的测试分别输出。

| 指标 | 基线 | 仅开启 Tab 提前停止 |
|---|---:|---:|
| 两轮各自的 530 次续写请求所执行的图 | 1,590 | 594 |
| 两轮各自的评分 / 纠错图 | 1,709 / 1,317 | 1,709 / 1,317 |
| 两轮各自的全部模型图 | 4,616 | 3,620（少 996 次，21.6%） |
| 首轮续写图耗时之和 | 7.90 s | 3.08 s |
| 530 个固定请求的原生调用 P50 / P95，热模型、关时限、交替顺序 | 14.99 / 15.39 ms | 5.05 / 10.03 ms |
| 普通 socket 按键 P95，首轮 / 重跑 | 40.49 / 40.27 ms | 40.97 / 40.02 ms |
| 首选整句命中，两轮各自 | 33 / 55 | 33 / 55 |

530 个请求保留 0、1、2、3 个字的个数分别为 **474、48、5、3**。固定请求、关闭原生时限的配对微基准，按同一概率规则过滤后，保留文字与分数逐项相同。四份限时取样轨迹各有 1,519 行，SHA-256 都是 `eaed9e1187a4406f652048ee4b617474431ed5155cab14e15f5f29b81537c14c`。散列覆盖取样时的组字串、查询、当前页候选文字/注释/来源/类型及顺序、选择、页码、Tab 文字/来源和按键返回的提交串。工具到达 900 ms 上限仍会写行，旧格式无法还原每键是否已收敛。候选注释可能是剩余拼音；实际选词读音和 Tab 完整拼音由 M0 的引擎夹具核验。语料 SHA-256 为 `3335582b2af2a7627878f5e78441c01f6648f795c10d455243d906bcfdf9c22b`。图数来自实际提交点。正式首屏、按键长尾和耗电另测。[轨迹写入](../tools/bench/socket_replay.cpp#L132) · [候选注释](../src/engine/nc_candidate_presentation.pas#L60) · [固定语料](../../ios/bench/corpus.tsv)

**独立的受控检查。** 12 月 9 日的 R1 评估用固定输出替代图，覆盖两个门槛、三种上下文及邻近浮点值，750/750 个保留结果相同。使用生产 `EngineClient.cpp` 的 socketpair 各 10/10 次收到旧顺序 `17/Poll → 12/GetState → 10/ProcessKey` 和直接发键的 `17 → 10`。12 月 10 日在 Mac 上抽出原版 iOS `Interrupter`，让真实计时线程触发、连续两次 disarm、第二次不 arm，100 次回调产生 100 次重复报告。在同一夹具将读取改为一次性消费后，100 次回调、0 次重报、0 次漏报。完整回放仍需 M0 的跨轮唤醒测试。[客户端收发](../src/macos/EngineClient.cpp#L256) · [回放计时器](../../ios/bench/replay.cpp#L63)

**仓库历史基准。** 另一组 M1 Pro、iOS 配置、真人节奏的 1,519 键记录合计 4,604 个图、37.7 秒模型工作。iPhone 15 Pro / 12 Pro Max 较早的批回放含 UI 的 P95 为 78.37 / 92.38 ms，模型 poll P95 为 64.66 / 83.28 ms，扩展峰值 42.2 / 43.9 MiB。另一次 15 Pro 日用键盘按住 55 ms，1,200 个字母松手至主线程候选更新 P95 为 3.25 / 3.22 ms（上屏后联想关 / 开后忽略）。它们的起点、终点和负载各异。iPhone 提前停止的端到端收益和能耗仍待同机 A/B。[历史模型跟踪](../../ios/results/kv-trial.txt) · [15 Pro](../../ios/results/read15-paced.json) · [12 Pro Max](../../ios/results/read12-paced.json) · [真实触控口径](POST_COMMIT_PREDICTION_VALIDATION.md#L86)

## M0　让观测覆盖真实输入

macOS 的 InputMethodKit 会话经 Unix socket 进入 Pascal helper。iOS 键盘把同一套引擎和 Core ML 静态嵌入扩展。正常配置下，引擎先交付词库候选，`PollResult` 再用模型重新生成本代候选，随后排队 Tab 和一键重排。两个模型宿主有各自的句柄和可变状态，Core ML 图在共享模型锁下执行。上屏后“努力 → 学习 → 方法”的列表查词库后继关系，单独量宿主确认、查询与显示。[两阶段服务](../src/service/nc_engine_service.pas#L1097) · [iOS 默认参数](../../ios/app/Keyboard/EngineBridge.mm#L107) · [共享锁](../src/host/native/nc_char_lm_coreml.mm#L449) · [上屏后联想](../src/engine/nc_post_commit_prediction.pas#L126)

1. **修 iOS 批回放。** `ios/bench/replay.cpp` 的 `pollBefore` 只在模拟编辑中断时 arm，所有 pending poll 都 disarm。给一次 arm 一个序号。加锁后以该序号保存 deadline，仅由本轮的调用者消费一次 fired。重臂、解除和销毁唤醒计时线程，`wait_until` 谓词同时识别序号变化，重新读取截止时刻。提交键没有本轮 arm 就正常处理 poll。用可控屏障覆盖「一次触发、两次 disarm」「等待中改到更早/更晚 deadline」「前键打断、后键空格、有效 poll 计入 applied 和 digest」「销毁未触发」。分别统计 timer fired、确实命中运行中的 pass、被丢弃的结果及实际图数；估算减少的图数需同负载 A/B。新旧报告标注计数版本，补齐样本、缺失和丢弃原因。[回放调用点](../../ios/bench/replay.cpp#L146)
2. **输出端点。** 统一用单调时钟。macOS 取事件进入、状态响应、引擎按键响应、宿主标记串更新、候选区域可命中。iOS 分开记录触下、松手和首屏可操作。两端再记末次编辑到本代模型候选可操作、Tab 可用、空格/点选到宿主实际写入；界面绑定和显示帧分开。没有 Tab、无变化、超时、主动翻页、被替换、模型尚未就绪都保留分母。记录候选出现率、及时显示率和确认正文。
   - 给 socket 测量输出加版本号，逐键记录 `settled`、`pending`、`settle_timeout`、实际等待毫秒及起始/最终代次。稳定质量套件要求本代全部明确收敛，超时样本标为未验证、单列并在固定配置下复跑；生产报告保留全部分母。另在引擎夹具核对候选选择所用的实际词典/分段读音，以及 `get_one_key_completion().full_pinyin`。多音字用例如“单县”，分别验证首音节选择、最终正文和补全。前端注释单独比较。[补全结构](../src/common/nc_types.pas#L214) · [多音字回放](../tools/bench/polyphone_replay.cpp)
3. **模型与队列。** 每个事件携带 service 实例、上下文/实例、generation、任务种类、任务序号和按键序号。分逻辑任务、原生 API、`CharLmRun`、后端物理执行四层。Core ML 在实际 `predictionFromFeatures`、ORT 在实际 session 运行处计数；将排队、宿主 gate、共享锁、图运行、输出转换、主线程交付分别计时。记录长度桶、输入行/转换行、memo 命中、起跑后失效、失效后仍起跑及其毫秒数。关联前台等待区间和当时占锁任务，另记总墙钟时间。沿用现有跟踪工具，分母读本轮实测键数。常规测量仅记 ID、长度与计数，公开回放语料另存逐键轨迹。[历史采样工具](../../ios/bench/kv/trace_summary.py#L1) · [Core ML 提交](../src/host/native/nc_char_lm_coreml.mm#L379)
4. **对照规则。** 各方案同设备同 Release 构建选项、同模型/词表/词库散列、同测试用户库及设置。分别冷编译、进程重开、同进程热态。记录实际后端、机型/系统、热状态、供电、学习与 Full Access。首轮 A/A 量波动，预先冻结各主要端点可接受的回退范围。主要 A/B 每个条件至少 5 轮交错，报告逐轮 P50/P95/P99、样本数与配对差值。稀有慢键附事件类型，计数和单位同时展示。端到端收益须超出重复波动。以少算为目标的项目可以按图数放行，前提是质量通过且用户可见长尾、稳定候选、内存均无可重复恶化。

## M1　用原门槛终止 Tab 贪心续写

1. 在 `nc_char_lm_extend_continuation` 保留原消费端检查。来源是模型下一字时使用 0.70，词库后缀使用 0.85。初选补全的 0.02 和续写上限 3 仍按原定义。保持一次 `max_chars=3` 的调用，这个参数还参与裁剪上下文。加一个带独立 GUID 的可选 Pascal 接口，普通宿主、后台视图、简繁包装都透传 `Double`；旧接口仍可查询和调用。[门槛与消费方](../src/engine/nc_char_lm.pas#L729) · [简繁包装](../src/engine/nc_char_lm_traditional.pas#L227)
2. 给共享 native 实现增加可选的 `nc_lm_continue_threshold`，旧入口保留签名、行为和输出约定。macOS 动态查符号，缺少新接口/符号或显式关闭早停时，才使用旧入口与 Pascal 截断。新入口成功返回零字或运行失败都按各自契约结束，同一请求不得自动重跑旧入口。iOS 静态声明和 `nc_lm_symbol` 映射一起更新。Core ML 与 macOS ORT 分别构建、验证成功及失败返回。正常零字与错误要能区分，UTF-16 代理对仍只对应一个概率。[宿主](../src/host/nc_char_lm_host.pas#L647) · [静态符号](../src/host/nc_lm_runtime.pas#L63) · [原生导出](../src/host/native/nc_char_lm_ort.inc#L1130)
3. 在已按原有汉字掩码和同分顺序选出 `best` 后、写入输出和执行下一步前插入判断。示意代码中的比较以线上 Pascal 的 `Exp(Single) < Double` 为对照。用阈值上下可表示的 `float` 验证两个后端，数值边界不确定时继续生成，交回原过滤裁决。[贪心循环](../src/host/native/nc_char_lm_ort.inc#L627)

```cpp
if (best < 0) break;
const float logp = row[best];
if (cutoffEnabled && belowPascalCutoff(logp, minProbability)) break;
CharLmAppendUtf16(text, h.code_points[static_cast<size_t>(best - 2)]);
logps.push_back(logp);
// 后接现有的步数判断、前缀缓存及下一次 CharLmRun。
```

4. **建立独立的固定工作量质量配置。** 引擎的 deterministic-work 只固定搜索上限。字符宿主原生调用默认 100 ms，前台 gate 最多等待 60 ms，Tab 发布预算另有 80 ms。测试夹具等待评分与纠错都就绪，固定请求顺序、缓存初始状态、后端及长度桶，使模型调用串行、gate 无竞争（断言无因等待而跳过的调用），将原生时限与 Tab 发布时限分别设为 0，保留确定的搜索工作上限。必要时向测试构造器注入参数；发布配置另跑正常时限。[搜索预算](../src/engine/nc_engine_intf.pas#L1672) · [宿主默认值](../src/host/nc_char_lm_host.pas#L85) · [gate 等待](../src/host/nc_char_lm_host.pas#L260) · [发布预算](../src/host/nc_local_completion_host.pas#L12)
5. **逐项验证入口契约与可见结果。** 扩展 `lmtest.cpp` 和 Pascal 消费夹具。现版调用旧接口时用 6 字且没有输出逐字 `cont_logp`。对照双方都传 `max_chars=3`；记录两路各自原始字数/错误状态与完整 `Single` 位型，旧路经过实际 Pascal 过滤，新路也经过相同末端过滤，再逐请求比较保留长度、UTF-16 文本和保留分数的 32 位值。低置信时新版原始成功字数可以更短。覆盖保留 0/1/2/3 字、门槛相等或相邻、超窗、未知字、补充平面汉字、繁体转换成空、旧动态库、无模型与失败不重试。已收敛的整机用例核对候选顺序、实际读音、Tab 来源及完整拼音、提交正文。对算满三步的这批请求，理论节省为 `2 × 474 + 48 = 996`，另计物理图、拆分图和异常。生产时限下逐例复核由超时变为显示的提示和用户最终选择。上线可单独回到旧入口。[既有原生测试](../../ios/bench/lm/lmtest.cpp#L106)

## M2　释放被过期工作占用的模型时间

**先处理后台 Tab 与一键重排，再单独交付前台可中断纠错。** 当前 worker 可替换未领取任务，已经领取的任务仍可等锁并继续执行。前台 `InterruptCharLmPass` 只在 pass 已运行时标记和暂停宿主；原生纠错的超时参数为 0。单次同步 Core ML 图在返回后才有机会响应。先用 M0 找出哪一类工作拖住了新键。[后台 Tab](../src/host/nc_local_completion_host.pas#L273) · [一键重排](../src/host/nc_one_key_rerank_host.pas#L111) · [前台中断](../src/service/nc_engine_service.pas#L1079) · [纠错宿主](../src/host/nc_lm_repair_host.pas#L442)

| 位置 | 具体改动 | 必须保持的行为 |
|---|---|---|
| 任务建立、换代、重置与销毁 | 工作项持有可跨线程存活的取消标记及完整身份。输入线程仅标记匹配实例、代次、任务类型与序号 | A→B→A、重用同一 context 数字、两个窗口、同代两种任务各自独立。跨上下文的前台优先调度与业务失效分别处理 |
| 出队、宿主 gate 后、第二批打分前 | 查询标记，取消方不等待模型锁。Tab 的 80 ms 发布预算仍从现有 `RunTask` 计时点起算，0 表示禁用，保留原来的等号边界 | 当前代无结果也能走正确终态，已失效的任务不能清掉新任务的 pending。空格、回车、接受补全和点选继续依各自确认规则 |
| 原生推理 | 可选新 ABI 将标记传至调用。拿到模型锁后、预填充前、每个 beam 步、续写下一字和每次物理图前检查，图返回后和发布前再查。旧后端可在调用之间退出 | 用受控屏障覆盖已经发图后撤销及等锁期间撤销。正常取消有明确内部状态，不能被误报为词库错误，不能留下残缺候选 |
| 回收与发布 | 未完成的 memo、`waiting`、`correction_chain` 等本次可变状态应丢弃或恢复至一致点。服务保留已有 instance/generation 校验，新增按任务种类及序号校验发布和终态 | 旧结果迟归、新结果先到、同代替换、切框销毁、失败后再次打同一句，均可结束轮询，正文无漏字或重复 |

**跨窗口被覆盖也要有终态。** 两个宿主目前各有一个全局待领槽和一个完成槽。B 入队可覆盖待领 A，也会清除 A 尚未取走的完成标记。服务当前只核对实例与代次。实施时给每个活动上下文的每种任务新增 `expected_seq` 与终态槽，完整键为服务、上下文、实例、代次、种类和序号。终态按「成功、无变化、失败、取消/替换」区分。待领 A 被覆盖时，为仍有效且等待 A 的原身份留下取消终态；A 已完成时保留其真实结果直至 A 消费。B 的入队或完成只写自己的槽。发布者在锁下核对最新序号，迟到的旧任务不能替换已记录的新终态。服务线程只在收到匹配终态时清对应 pending，并按剩余任务重新计算 `async_pending`。Enqueue 失败当场结束，换代/销毁清理各自的槽并使迟到回调失效。每个活动实例、每类至多保留当前序号的一个结果，内存随活动上下文数有界。[Tab 槽](../src/host/nc_local_completion_host.pas#L298) · [重排槽](../src/host/nc_one_key_rerank_host.pas#L95) · [发布校验](../src/service/nc_engine_service.pas#L1357)

用两个活动窗口、可控 worker 屏障强制复现两种顺序。① A 入队未领取，B 入队覆盖，A、B 分别轮询；② A 已完成还没消费，B 入队并完成，再交错轮询 A、B。两种任务都跑，另加同实例同代后发序号与旧结果迟归。断言每个仍被等待的身份各取到一个终态、错序回复不会清新 pending、两个窗口都按预期停止轮询且提交给正确宿主。

**验收按两个分母做。** 用 40/80 ms 快打、退格、长句纠错记录每千键的过期图和用户被旧任务挡住的毫秒数。再测 170 ms、停顿等 Tab 和立即确认三种操作，报告显示/接受率、首选与 P99。只有在可归因的过期工作减少且当前代正确性通过的场景启用。[模型锁与图边界](../src/host/native/nc_char_lm_coreml.mm#L449) · [纠错搜索](../src/host/native/nc_char_lm_ort.inc#L691) · [结果发布](../src/service/nc_engine_service.pas#L1353)

## macOS　把按键帧序和用户实际等待对齐

`handleEvent:` 在发送编辑键前同步读取 `state(false)`。有旧 poll 在途时，`transact` 先发新请求，再依序收回旧响应与新响应。watcher 用 `MSG_PEEK` 看第一个完整帧，状态帧排在字母前面会使它错过这次打断机会。Mac 上用同一组 302 键、12 句、40 ms 间隔作 ABBA 对照，先查状态两轮全键 P95 为 49.36 / 50.97 ms，直接发键为 49.05 / 51.75 ms。旧 poll 在途的字母中，单独查状态的 P95 曾达 30–31 ms，跳过这一步仍可能在收按键返回时等待。应分别量发生率、分段与整键。[真实入口](../src/macos/InputSession.mm#L977) · [有序收包](../src/macos/EngineClient.cpp#L265) · [帧识别](../src/service/nc_unix_socket_server.pas#L144)

1. 给 socket 回放增加正式入口的 `state → key` 对照，保留直接发键。带模型的 AppKit 夹具在慢 poll 开始前后注入下一键，记录首个新帧、打断是否生效、旧图结束、整键返回和首次可点。当前私有夹具默认使用空模型目录；另设带模型模式，核验后端就绪。已注册 IMK 在原生文本框、浏览器和 Electron 各跑一次相同动作，分开报告旧 poll 在途和普通按键。无模型夹具继续覆盖宿主联想。[AppKit 入口](../tools/bench/prediction_appkit.sh#L12)
2. **先复现 watcher 的窄窗口。** `BeginPoll` 在请求分派前监听，`PollResult` 稍后清中断位并设置 running。用屏障按顺序测试编辑帧已在输入缓冲、开始监听后但未置 running、正在运行、刚结束四种情况。若确认存在漏中断，为本轮 poll 建递增序号与锁存编辑到达的状态，开始前消费、结束后注销。绑定具体 poll 及来源，别把前一轮迟到的信号套到下一轮。当前会监听多连接，保留服务级前台优先能力，避免错误改变另一个上下文的候选和提交。[开始监听](../src/service/nc_unix_socket_server.pas#L697) · [运行标记](../src/service/nc_engine_service.pas#L1381)
3. **仅为能准确识别的键缩短路径。** 已连接、同一活动会话、输入模式已恢复、已有组字、无联想 token 或启动重放、无未决快捷键手势、无修饰（含 Caps/Fn）的普通 keyDown，只考虑小写拼音、撇号、退格。若前端可能消费用户自定义快捷键，需有可信的当前设置与版本，未知时取权威状态。可抽出原有共用的 `key → apply → sendPoll` 尾段，保留重连、未处理键、数字、首键周边文本、Option 死键、模式切换、提交与点选。对照已有修饰快捷键和从旧版导入的设置。有重复改善再默认启用。[按键与宿主上下文](../src/macos/InputSession.mm#L512)
4. **候选窗单独测。** 异步重排可能重复构造带样式标记串并向宿主 `setMarkedText`。计数证实有开销后，同一客户端、相同组字/选区/警告样式、无提交且标记所有权可确认时，只更新候选窗。复测按住时重排、第二次快速点选、空白行、浏览器选区和切框，比较真实插入正文。[宿主标记更新](../src/macos/InputSession.mm#L782) · [分段点选回归](https://github.com/tonyxia2016/cassotis-ime/commit/e1ba51a)

## iOS　测到候选可操作和宿主上屏

日用键盘已在触下预计算词库候选、松手发布。引擎线程做 idle poll，主线程在仍 pending 时约每 30 ms 重试，最多约 3 秒。批回放通常在下一键前取一次结果。分别使用两种入口；先测 15 Pro 与历史对齐，12 Pro Max 验证较慢设备，18 Pro Max 在可用时验证新设备，XS Max/A12 验证模型拒载后的词库输入。新机、慢机与降级机各自报告。[日用轮询](../../ios/app/Keyboard/CommandKeyboardController.swift#L885) · [触下与松手](../../ios/app/Keyboard/CommandKeyboardController.swift#L977) · [模型能力检查](../src/host/native/nc_char_lm_coreml.mm#L495)

- **先测主线程发布竞态。** 用可控队列制造同拼音 A→删除→再次输入 A，让旧 poll 的完成回调最后才上主线程。覆盖 handled / 无变化而需要重试两条路径，以及切框、pendingChoice、长按滑取消、双指和立即空格。若旧结果能穿过 query 检查，使用本次请求携带的会话和输入序号，在工作线程及主线程交付时核对。当前代模型重排允许改变候选 revision。点选沿触下时捕获的真实词条身份和旧页映射核验。[结果采用](../../ios/app/Keyboard/CommandKeyboardController.swift#L885) · [选词](../../ios/app/Keyboard/CommandKeyboardController.swift#L1045)
- **把 poll 序号贯穿正式 `EngineThread`。** 它先在条件锁内将 idle 作业标为 running，解锁后执行；编辑键的 `EngineBridge.interrupt()` 在条件锁外发出。为领取、原生 pass 登记、编辑中断、返回/交付绑定同一 poll 序号及引擎实例。在 C ABI 内按目标序号锁存或核对取消，过期信号作废。分别卡住「已领取、原生尚未 running」和「旧中断延迟到下一轮」两处，验证应中断的旧 pass 被标记，下一轮正常，提交键仍按既有顺序运行。[引擎线程](../../ios/app/Keyboard/CommandKeyboardController.swift#L36)
- **首页和分页分别验收。** 已有 `sameList` 处理仅 Tab 行变化的情况。横向栏真正追加一页时还会重建已有 UILabel；先做同代尾部追加，按文字、字体和可用宽度缓存测量。网格已追加 cell，可按布局变化复用分隔层。新布局结束后整体发布不可变的命中区域和选词动作快照，保证手指抬起仍选触下时的词。测每追加 27 项的标签创建/销毁数、主线程布局 P95、滚动偏移和内存。用 `shanxian` 翻页点“单”再迅速点“县”，并覆盖旋转、同字异音、收放网格、点按中途重排和辅助功能。[触下与追加](../../ios/app/KeyboardSwiftUI/CandidateViews.swift#L20) · [候选身份夹具](../../ios/bench/candidate_selection.cpp#L64)
- **发布回归含真实正文。** 普通拼音、快空格、立即点 Tab，及“努力 → 学习 → 方法”、忽略联想接打“明天”、连续点选、宿主重写、末尾换行、切换文本框分别读回。比较松键到首屏、末键到模型候选或 Tab 可用、确认到宿主写入和热态内存。学习压力用隔离测试库。30 分钟有模型输入同时记录峰值 `phys_footprint`、最小可用内存、扩展重启/系统回收、热状态及能耗。记录设备级测量工具和采样区间，保留每次重启前的最后样本。[宿主回归与触控用例](POST_COMMIT_PREDICTION_VALIDATION.md#L110)

## 有条件推进的项目

| 假设 | 最小实现与约束 | 晋级条件 |
|---|---|---|
| 续写首轮的 FP16→FP32 搬运 | `CharLmContinue` 的预填充只读末行，传入同长度的 `read` 掩码，仅末位为 1。保留全部输入、祖先链、步数、词表与长度桶。在共享锁内将所需输出拷入独立拥有的内存 | 530 个早停请求同为 594 个图，转换行 9,642→594，按 12,017 列累计少写 **414.8 MiB**，同机原生 P95 9.953→9.928 ms。逻辑数组仍按原大小申请。在目标手机量 CPU 时间、能耗与峰值后决定 |
| Core ML 正时限创建临时线程 | 在 Core ML 包装层用单调绝对截止时刻与显式取消位，检查进入、等锁后、分图前和末图返回；单测纯 memo 命中、0/极短时限、异常后的下次输入。macOS ORT 继续使用可主动终止正在执行的 session 的 watchdog | M1 Pro 无图、全命中 memo 的 2,500 对调用中，有/无 100 ms 时限的 P50 为 23.98 / 2.54 **微秒**。看每千次 API 线程创建、唤醒、CPU 及整段表现，保持既有超时、成功/失败语义 |
| 普通键同步自定义短语表 | `SyncStateFromEngine` 复制数组并可能比较，`GetState` 再复制。用 0、128、1,024 条测普通按键分配。若开销显著，在实际写入时更新短语修订号，让普通读复用稳定快照 | 编辑、导入、清空、同步、旧状态读写均正确；可变调用方拿独立副本，区分省略字段与显式空表 |
| 其余模型和 UI 热点 | 先量同代两遍 `build_candidates`、纠错候选窗口排序、同父链重复评分，以及冷启动每个桶的加载。只有能证明语义等价且有收益时才缓存或提前筛选。空闲定时器分清测试命令、焦点保护、联想有效性与实际结果交付 | 输出可归因的热点和清晰失效条件。优先检查低成本改动；K/V 的既有长形状 5.96→7.19 ms，另需约 15 MB，重启研究须有目标手机的新证据 |

末行掩码的最小实验如下。第一次运行仍产生 `keys.Append` 所需的全部前缀链。测同后端保留分数、长短桶边界、连续三步与输出 stride，随后再决定是否压缩分配。[评分的既有掩码](../src/host/native/nc_char_lm_ort.inc#L549) · [转换与分配](../src/host/native/nc_char_lm_coreml.mm#L379) · [超时线程](../src/host/native/nc_char_lm_ort.inc#L29) · [短语同步](../src/service/nc_engine_service.pas#L417) · [K/V 原始报告](../../ios/REPORT-MODEL.md#L287)

```cpp
std::vector<uint8_t> read(ids.size(), 0);  // ids 至少含有 BOS
read.back() = 1;
auto outputs = CharLmRun(h, ids, positions, mask, 0, nullptr, true, options, &read);
```

## 执行、验收与回滚

以下是**已有入口**，命令从仓库根执行。每一轮使用单独的产物目录与报告标签。macOS 的 `$SOCK` 指向使用相同模型和临时用户库的私有 helper。下方 socket 命令生成限时采样文件，只能比较其明确记录的字段。固定工作量、全部收敛和真实读音另按 M0、M1 的测试配置验收。[socket 工具](../tools/bench/socket_replay.cpp#L8) · [质量与生产时延口径](../BENCHMARK.md#L138)

```sh
OUT=$(mktemp -d)
xcrun clang++ -std=c++20 -O2 macos/tools/bench/socket_replay.cpp \
  macos/src/macos/EngineClient.cpp -o "$OUT/socket_replay"
"$OUT/socket_replay" --socket "$SOCK" --corpus ios/bench/corpus.tsv \
  --keys 1519 --pace-us 0 --settle-ms 900 \
  --input-trace "$OUT/sampled.tsv" --output "$OUT/sampled.json"
"$OUT/socket_replay" --socket "$SOCK" --corpus ios/bench/corpus.tsv \
  --keys 1519 --pace-us 80000 --output "$OUT/paced80.json"
# 另跑 170000 微秒，以及 M0 增加的正式帧序模式。
ios/bench/lm/ab.sh "$BASE_LM_LIB" "$BASE_MODEL_DIR" "$NEW_LM_LIB" "$NEW_MODEL_DIR"
macos/tools/bench/prediction_appkit.sh --system
```

先生成模型/词库并准备两个优化构建和签名设备。`ab.sh` 比较现有 ABI，M1 另为新增入口和旧库回退加断言；比较脚本要校验用例数、ID、各自返回契约、经过 Pascal 过滤的逐项结果及逐字分数位型，遗漏行或无解释差异使测试失败。`--system` 使用已安装的输入源，分别确认 A/B 的前端及 helper 版本和后端。批回放的 `pace` 为微秒，`mode=type` 的 `hold/pace` 为毫秒。以下以 A 为标签，B 和各轮替换标签；在应用测试宿主选择日用键盘。[原生对照](../../ios/bench/lm/ab.sh) · [手机脚本](../../ios/scripts/device_keyboard.sh) · [构建说明](../../ios/README.md)

```sh
ios/scripts/device_keyboard.sh swiftui perf_A_bulk \
  'keys=1519 pace=170000 learning=0 lm=1 defer=1 async=1 ui=1'
ios/scripts/device_keyboard.sh swiftui perf_A_touch \
  'mode=type prediction=1 lm=1 learning=0 taps=1 spec=1 hold=55 pace=60 keys=nuli_mingtian_ cycles=100 expect=努力明天'
ios/scripts/device_keyboard.sh swiftui perf_A_pick \
  'mode=type prediction=1 lm=1 learning=0 pace=90 keys=nuli_{picktype}ingtian_ cycles=100 expect=努力学习明天'
```

**按报告内容判定手机运行结果。** `show_report.py` 负责显示。验收器另校验本轮 label/设备、后端与预期模型状态（有模型组为就绪，拒载组单列）、实际分母以及错误字段。批回放要求 `run.error` 为空、键数与语料/整句停止规则一致，这组为 1,519 键、55 句。`mode=type` 的 `run.keys` 是每轮脚本 token 数，另核 `cycles`、`mismatches=0`、预期正文和 `release_ms.count`（上例 touch 为 1,200 个字母），为完整运行补记实际派发与完成键数。短跑须完成指定轮数，压力测试另断言持续时长及有效轮数。半小时长测用隔离测试库、显式 `soak=1800 learning=1 lm=1`，并设置 `CASSOTIS_TIMEOUT=2400` 等足够的脚本超时；异常结束、提前停止或报告缺字段标记失败。[手机报告字段](../../ios/app/Keyboard/CommandKeyboardController.swift#L1458) · [报告显示器](../../ios/scripts/show_report.py)

| 发布记录 | 通过条件 |
|---|---|
| 模型与质量 | 固定工作套件按 M1 的独立时限配置与返回契约执行。要求全部样本明确收敛，过滤后的分数位型、候选、引擎读音、Tab 完整拼音、顺序和正文无未解释差异。macOS 分跑 Core ML、ORT 与旧动态库回退，含简繁；iOS 验正式简体和拒载降级。跨后端遵循既有误差与质量口径。大语料按可得数据跑 16,300 长句、65,000 上下文短词、12,831 短词 Tab 与长句 Tab，分别报 Top1/Top2、覆盖和净省键数；缺项写实际分母 |
| 真实时间预算 | 在 40/80/170 ms、连发与停顿等提示中记录首屏、稳定候选、Tab、确认正文与能耗。超时后新增/消失的提示独立审阅。按会话/代次核对，点选漏字、串词、重复提交或错误状态都阻断该项发布 |
| 内存与降级 | 10,000 键记录峰值和趋势，再做 30 分钟学习+模型长测。按机型自身 A/A 波动判定退化，A12 等拒载设备仍可键入。首次键盘可打字、评分和纠错分别就绪、首次模型候选单列 |
| 回滚 | 早停选回旧入口；取消策略关闭后仍做发布身份校验；macOS 恢复原 `state → key` 路径；iOS 恢复原视图更新；末行转换和 Core ML 时限分别可撤回。旧用户库、偏好、学习记录在回滚后继续可用。每项记录基线提交、构建、样本、差值与复验人 |

先发布减少整次推理且通过质量门槛的改动。实测报告分别给出每千键节省的图数、正式前端的 P95/P99、设备资源变化，以及出现或消失的可见结果。
