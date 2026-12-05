# macOS 与 iOS 中文持续联想开发计划

适用版本为言泉首版上屏后联想。代码基线是 [`tonyxia2016/cassotis-ime` 的 `master`，`37c6082`](https://github.com/tonyxia2016/cassotis-ime/tree/37c608209599f21ed80c42becebb32ae41b22e6e)。macOS 输入法经 Unix socket 调用引擎，iOS 键盘扩展通过 `cassotis_core_dispatch` 嵌入同一套 Free Pascal 代码。两端共用候选算法和服务状态，各自在实际编辑器中验证插入位置。[仓库结构](../../REPOSITORY.md)

用户选择“努力”时，正文已经写入“努力”。光标旁或键盘候选栏随后显示“学习、提高、工作、奋斗”等词。点“学习”只追加“学习”，接着可选“方法”。若直接输入 `mingtian`，从 `m` 起就是新的拼音输入。每次明确选择都可以接下一轮，直到用户自行输入、结束编辑，或词库用尽合格结果。

## 1. 用户操作

“中文持续联想”独立设为开关。正式版对尚未设置的用户默认开启，升级保留用户的显式选择，试用阶段按第 6 节放量。每轮一页、最多五项，被动展示时没有预选项，候选文字与最终插入的文字相同。macOS 随当前简繁词库，iOS 使用已随键盘分发的简体库。

| 操作 | 结果 |
|---|---|
| 正常点选、空格或数字选择一个完整中文拼音候选 | 实际上屏且组合结束后，显示可用联想。分段选择还有剩余拼音时，继续显示拼音候选。全拼和双拼共用这条规则。 |
| 鼠标点击或手指轻点某项 | 一次追加该项；下一轮初始仍为无选中状态。 |
| iOS 联想栏出现时轻点空格 | 追加第一项。下一轮联想出现后，可再次轻点空格选择首项。 |
| macOS 联想列表出现时按数字或空格 | 每项显示从 1 开始的编号。按对应数字直接追加该词，按空格追加首项。系统和已配置的快捷键优先。 |
| macOS 按 ↓ 浏览联想 | 首次按 ↓ 高亮首项，随后用 ↑ 或 ↓ 移动，到首尾停住。回车或空格确认高亮项，数字仍选择对应项。 |
| 输入字母、无效编号、其他按键或快捷键 | 收起列表，把当次事件完整交给原输入流程。列表刚出现时，Tab、回车、标点、左右方向和删除执行原操作。iOS 数字页上的数字始终按文本输入。 |
| Esc、移动光标、换框、切语言或词库、关闭设置、断线 | Esc 收起联想并消费这一次 Esc；其余操作清理对应文档的联想，照常完成自己的动作。打开菜单、表情、符号页或光标拖动也收起候选。 |

仅用户确认的中文拼音词与联想词启动下一轮。英文原样上屏、标点提交、快捷输入、Tab 补全、用户短语的字面展开、启动重放、失焦强制提交和异常恢复均结束该轮。候选为空时直接回到普通输入。

## 2. 词库与排序

使用 schema 24 的 `dict_base_long_completion`。构建器把可展示后继放在这张表，`dict_base_long_completion_text` 还含较宽的召回记录。现有 `lookup_long_one_key_completions` 还会查询用户的 Tab 反馈。把其中读取基础行的部分提取为共用函数，新增 `lookup_post_commit_candidates` 调用基础读取，旧入口继续叠加自己的反馈。沿用词库线程、绑定参数和索引。首版依靠这份随包词库即可离线运行。[建库规则](../../lexicon/scripts/build_long_completion_index.py) · [SQLite provider](../src/engine/nc_dictionary_sqlite.pas) · [词库结构](../data/schema.sql)

```sql
SELECT suffix_pinyin, suffix_text, suffix_path, evidence, source_count
FROM dict_base_long_completion
WHERE anchor_path = ?1 AND evidence >= 560 AND source_count >= 5
ORDER BY evidence DESC, source_count DESC, length(suffix_text),
         suffix_text COLLATE BINARY, suffix_pinyin COLLATE BINARY
LIMIT 8;
```

1. 从 `commit_text_raw` 的 `combined_segment_path` 在 `reset` 前取得真实尾词、字形和提交来源，确认没有 `remaining_pinyin`。只有已验证的分词路径才能扩展词链。若整词有确定的词库身份，允许作为单词锚点；无法核对的整句跳过本轮。运行时路径分隔符为 `#3`，原料 TSV 用 `|`。
2. 保存当前词链最后三个词，依次按三词、两词、一词查，较长路径先填，再用短路径补满。两份随包库的可见表每个锚点最多八行，因此每轮最多三次索引查、24 条原始行。后继限 2～6 个汉字，按 Unicode 码点计数，读音非空，各分段均非空且拼接后等于 `suffix_text`。门槛可以剔除单字、标点和过长片段，搭配是否自然需用第 6 节的句境评测。按当前字形去重，保留首次出现项的原始路径。插入被确认后，把 `suffix_path` 的各词续接旧链再截尾。
3. 在两份实际 SQLite 基础库上复算，简体可见表 41,244 行，其中 29,940 行符合上述证据和文字结构规则，覆盖 8,583 个路径；繁体对应 38,302、28,462 和 8,103。简体词频表里，取纯汉字且长 2～4 字的前 1,000 词（同分按文字升序），953 个至少有一项，898 个至少有五项。这是基础库覆盖率。真实下一词的排名另用保留语句评估。[简体原料](../../lexicon/data/generated/dict_long_completion_sc.txt) · [繁体原料](../../lexicon/data/generated/dict_long_completion_tc.txt) · [词频口径](../../lexicon/data/generated/dict_word_frequency_sc.txt)

| 固定样例 | 简体基础库结果 |
|---|---|
| 努力 | 学习 711、提高 701、工作 696、奋斗 695。数值是库内排序分。 |
| 努力 `#3` 学习 | 双词路径为空；回退到“学习”得到方法、资料、如何、过程、一下。 |
| 你好、我 | “你好”的可见后继“运、看”被长度门槛过滤；“我”缺少可见记录。两者都应收窗。 |

Rime 的独立联想开关和 Fcitx 在明确选择后提交后继并刷新候选的做法可供对照。首版的语料、参数、排序及交互均以言泉的上述规则为准。[Rime 联想插件](https://github.com/rime/librime-predict) · [Fcitx 选择实现](https://github.com/fcitx/fcitx5-chinese-addons/blob/4836e698890ec093dc8fe94506f1e2311ede171b/im/pinyin/pinyincandidate.cpp) · [libime 预测实现](https://github.com/fcitx/libime/blob/53df6a248793f9a00c1769e658630de313f3e419/src/libime/core/prediction.cpp)

## 3. 一次提交怎样带出下一轮

在 `macos/src/engine/` 增加 `nc_post_commit_prediction.pas`。每个 `TncEngineContext` 持有自己的最近三词、至多一个待确认提交和一份已发布快照。连接重建采用新会话身份。`nc_engine_intf.pas` 只输出一次可联想提交的元数据；`nc_engine_service.pas` 负责显式选择、确认和失效。普通拼音列表与联想列表分别保存，被动联想的 `selected_index = -1`。[现有提交收尾](../src/engine/nc_engine_intf.pas) · [上下文](../src/engine/nc_engine_context.pas) · [服务](../src/service/nc_engine_service.pas)

| 转换 | 谁执行，何时生效 |
|---|---|
| 正常拼音提交 → 等待观察 | 引擎随最终 `commit_text` 返回一次性 `commit_token`，保存规范尾词路径和实际输出字形。前端按原有方式上屏。 |
| 等待观察 → 显示候选 | 前端确认同文档、预期文字及插入点，发送 `observed(token, document_epoch, input_seq)`。服务验证并消费 token，查询词库，发布锚点、版本和最多五个带身份的候选。读回暂未更新时，最多下一个主循环再读一次。 |
| 显示候选 → 用户选择 | 点击时捕获 `(connection, context, document_epoch, anchor_token, revision, slot, expected_text)`。服务在该快照校验整组身份，一次性消费，返回 `origin=prediction`、后继文字及新提交 token；槽号仅在该快照内有效。 |
| 执行后继插入 → 下一轮 | 主线程在真正 `insertText` 前再次验证原锚点，且同一动作最多执行一次。写入只包含后继文字。观察成功才接续词链。失败、过期及重试均不得重放宿主插入。 |
| 新输入或外部编辑 | 旧查询、快照和观察立即失效。已经接受、仍在同一文档同一插入点的动作按 FIFO 先写一次，再处理随后键入；外部换框或移位则在写入前作废。 |

`document_epoch` 标记外部编辑位置的失效，`input_seq` 标记本前端有序输入，`revision` 标记已发布列表。三者与 IPC 帧的 `generation_id` 分工不同。将同一输入序号贯穿 UI 入队、引擎操作和主线程应用。新字母可以收起旧推荐，已经点选的写入仍按先后顺序执行。落后的 poll、cancel 或 observed 只能影响自己携带的身份。`handled=false` 的收窗结果也要应用。

iOS 点击后，把随后的按键暂存在主线程管理的小队列，延后取左文、推测和发给引擎的时机，主线程继续响应事件。正常路径是校验位置、调用一次 `insertText`、在当次或下一次主循环读回，然后按序释放按键，并在每笔真正开始时取左文。建议以点击后 **100 ms** 作为等待尚未执行的写入的初始上限，用模拟迟到响应和真机数据校准。超过上限或原位置失效时，将该动作标为终结并放行后续有效输入，丢弃对应的迟到写入。若已调用 `insertText` 但观察结果不确定，结束这条联想链，按当前宿主状态继续输入。每个动作只允许一个终结结果，任何路径都不能重试插字。换框时撤销旧文档队列，已送达新文档的键按新会话处理。

```pascal
{ 设计伪代码。普通拼音提交已有学习逻辑，联想提交单独取已发布项。 }
if not Context.Prediction.Matches(Action) then Exit(StaleAction);
Chosen := Context.Prediction.Consume(Action.Slot);
Intent := MakeAppendIntent(Chosen.OutputText, Chosen.SuffixPath, Chosen.SuffixPinyin);
Context.AwaitObservation(Intent.Token, Action.DocumentEpoch, Action.InputSeq);
```

联想选择避开 `commit_text_raw` 的空拼音回退，避免把“学习”学到 `nuli`。首版允许短期内存词链，展示、忽略及接受联想均不产生拼音学习、旧 Tab 反馈或新同步记录。收到有效确认后同步实际左文，清理可能跨联想错误拼接的旧拼音学习锚点；下一笔手动拼音照常学习。现有 `record_context_pair/trigram` 的持久化写入已停用。若后续尝试个性化，要同时评估用户自己打出的后继。[SQLite 学习入口](../src/engine/nc_dictionary_sqlite.pas) · [现有同步表](../src/sync/SyncStore.cpp)

## 4. Apple 公共协议与设置

* 创建 context 后在首个新格式请求前，通过既有 `PING(3)/PONG(4)` 交换带不同请求/应答标记、版本和功能位的探测包。旧服务回显原包即降级为普通拼音。普通 ping 保留回显。连接/嵌入实例只协商一次，重连重新探测。macOS 的 dispatcher 属于连接；服务状态属于映射后的内部 context。iOS 使用嵌入实例的 dispatcher。
* 帧继续使用 1.0，消息尾部在 `imt_user_data_changed=22` 后追加 `23 observed`、`24 choose_prediction`、`25 cancel_prediction`。23、24 返回 `imt_engine_result=11`，25 回同类型空确认。双端 `EngineClient` 的响应类型映射增加 3→4、23/24→11。socket server 为 23～25 加入外部/内部 context 映射；协商时只更新所属连接。新操作带业务序号；23/25 与探测使用当前 transport generation，24 作为选择推进 generation。业务丢弃返回正常的空操作结果。匹配失败清理相应旧 UI，绝不 reset 新拼音。
* 支持方使用 Result schema 8。追加 `mode`、提交/锚点 token、快照身份和明确的选择来源，复用页面版本和候选文字。v8 的旧段含合法的空调试块，联想页始终一页，兼容 `selected=-1`，普通结果可继续用旧版本。State schema 10 携带 `prediction_enabled` 和显式 `includes_custom_phrases` 标志。接收旧 State 更新时保留已存联想设置；缺省短语表示保留，显式携带的空列表才清空。按连接协商决定返回格式，新旧客户端可同时工作。两份 C++ 编解码器、Pascal payload 和 dispatcher 使用相同的字段顺序、限长和枚举检查。[协议](../src/ipc/nc_ipc_protocol.pas) · [载荷](../src/ipc/nc_ipc_payload.pas) · [分发](../src/ipc/nc_ipc_dispatcher.pas) · [socket 映射](../src/service/nc_unix_socket_server.pas)
* iOS `EngineClient::transact` 现有“响应过大再执行一次”适用于可重读操作。新的有副作用动作须保证只执行一次，例如给有限响应预留经过编码证明足够的缓冲区，并为同一请求 ID 的重试复用原结果。重连后不重发不确定的插入。新增消息经现有 C ABI。设置保存到现有 `setting.*` 元数据，初始化、读写、状态比较及两个设置入口一起改；关闭即时撤下所有相关快照。[Mac 客户端](../src/macos/EngineClient.cpp) · [iOS 客户端](../../ios/client/EngineClient.cpp) · [设置持久化](../src/dictionary/nc_user_dictionary.pas)

## 5. 宿主接入

**macOS。** 在 `InputSession.mm` 的普通提交分支完成 `insertText` 后，独立观察预期位置。在开始一段拼音时保存 marked range 外的基线；确认同一 IMK client、空选区、预期的绝对 UTF-16 位置、有限左/右文和这次输出。渲染联想仅更新 `CandidatePanel`，点击允许空 `preedit`，使用被点按钮自己的快照。用 `CassotisClientCaretRect` 取上屏后的有效光标矩形；取不到则本轮收窗。普通 `setMarkedText` 与离场 flush 维持在组合路径。已有快捷键与修饰键优先；窗口切换、鼠标置位、外部编辑、helper 重启会使锚点失效。被动显示期间借现有定时器复核编辑位置，不抢焦点。[IMK 会话](../src/macos/InputSession.mm) · [候选窗](../src/macos/CandidatePanel.mm) · [设置界面](../src/macos/SettingsController.mm)

**iOS。** `CommandKeyboardController` 统一承接普通 UIKit 测试键盘与日常键盘。候选按钮绑定不可变的快照和槽位，在主线程点击瞬间捕获，再交给 `EngineBridge` 的显式选择操作。联想选择避开普通候选的“翻页＋模拟数字键”。`sameList` 比较模式、锚点及版本；日常键盘允许 `selected=-1`，联想页关闭展开和加载更多。新字母从 touch-down speculation 起使旧 UI 失效，抬手、长按撤回、直接数字、粘贴与删除均走自己的原路径。设置面板接入同一个开关。[共享控制器](../../ios/app/Keyboard/CommandKeyboardController.swift) · [桥接](../../ios/app/Keyboard/EngineBridge.mm) · [日常键盘](../../ios/app/KeyboardSwiftUI/KeyboardViewController.swift) · [测试键盘](../../ios/app/Keyboard/KeyboardViewController.swift)

iOS 在主线程以 `documentIdentifier`、`selectedText`、有限左右文、当前视图生命周期和本地事件序号验证位置。已有 200 ms 的换框检查只是补充，点击和写入前各即时检查。已知的外部编辑、光标拖动或非空选区立即取消。用插入前后的预期关系识别自身引发的回调，笼统的时间屏蔽会漏掉用户在此期间的操作。两边各最多取 64 个 UTF-16 单位，裁剪不拆代理对。系统代理只给局部文本，重复截断窗口无法证明是同一位置。[现有文档轮询](../../ios/app/KeyboardSwiftUI/DocumentEditing.swift) · [Apple 键盘文本交互](https://developer.apple.com/documentation/uikit/handling-text-interactions-in-custom-keyboards)

首版可验收的一条路径是从已知空的短输入框开始。在出现第一段 marked text 之前，用有效文档 ID 和 `hasText == false` 建立空基线。之后维护本键盘已观察的正文，在宿主可核验的情况下逐字对照预期左右文、选区和焦点。读不到的值保留为未知，空文档证据或宿主已验证的边界语义才能解释空边界。若重建失败、窗口已截断或已有文字的输入框无法证明当前位置，跳过本轮；以后能重新建立基线时再启用。短字段连续“努力 → 学习 → 方法”为必测正例，长文中两个相同的截断片段为必测负例。临时正文只驻留内存，失效即释放。[Apple 文档代理](https://developer.apple.com/documentation/uikit/uitextdocumentproxy) · [Apple 的空文档判断](https://developer.apple.com/documentation/uikit/uikeyinput/hastext)

## 6. 实施与发布验收

| 先后 | 可验收交付 | 估算人日 |
|---|---|---:|
| 1 | 固定行为及简繁词库正负例；抽取纯基础查询、实现过滤与三层回退 | 1～2 |
| 2 | 共享 Pascal 提交来源、服务状态与协议；socket 和嵌入客户用同一组字节样例互测 | 2～3 |
| 3 | macOS 非激活候选窗、选词、真实上屏验证、设置和离场处理 | 2～3 |
| 4 | iOS 两个键盘的点击身份、主线程写入顺序、文档验证和设置 | 2～3 |
| 5 | 双端回放、真机宿主、旧版本混用、质量和性能报告 | 2～3 |

一个熟悉仓库的开发者顺序实施约 **9～14 人日**。以下是发布门槛与目标，不是已经完成的端上测试。

| 检查 | 验收口径 |
|---|---|
| 连续与自行输入 | 实际点出“努力学习方法”，每轮只追加后继一次；在“努力”后忽略联想输入 `mingtian`，首个 `m` 即时出现且仅出现一次，输出“努力明天”。全拼与至少一种双拼各测连续三轮。 |
| 按键与来源 | 覆盖第 1 节所有按键、无效编号、分段选词、简繁切换、英文、Tab、快捷输入、失焦和回放。被动状态无高亮；关闭开关重启后仍关闭。 |
| 时序与写入位置 | 分别复现双击、重复 request/receipt、旧 poll、换框、同框移光标、非空选区、外部粘贴、撤销/重做、同样截断文本以及读回失败。错误位置和重复动作的新增写入均为零。“点学习后立即打字”必须先出现一次“学习”，下一字母出现一次。 |
| 学习与兼容 | 比较前后用户词频、查询记录和 Tab 反馈。仅联想展示/点选的增量为零，随后普通手动选词仍学习。覆盖新旧前后端四种组合、同进程新旧客户端、短语的省略和显式清空、坏载荷、重连及缩容重取。缺模型、无合格数据或词库异常时普通输入可用。 |
| 实机与既有回放 | macOS 用「备忘录」、TextEdit 和浏览器文本框测试相同操作，覆盖可核验与不可核验的宿主。iOS 在模拟器及至少一台真机验证日常键盘和测试键盘，覆盖短字段、长文、切框与 trackpad。扩展 `socket_replay` 和键盘 `mode=type`，记录正文、preedit、模式、快照版本及动作序号。关功能和开功能但始终手动输入两组，对齐原拼音候选、逐键结果和提交文字。[Mac 回放](../tools/bench/socket_replay.cpp) · [iOS 回放入口](../../ios/README.md) |
| 推荐质量 | 词库冻结后，独立编写至少 200 条日常句境，按来源文档隔离、与可获得的构建文本去重，含口语、书面、单字负例及无匹配项。分别报显示覆盖率、以全部有真实后继的样本为分母的 Top‑3/5 命中率、人工认为至少一个建议顺畅的展示比例。两人独立标注通顺度，复核分歧。首发目标为通顺展示比例 ≥85%，同时公布其分子分母；对负例误展示逐例复核。 |
| 性能与回退 | 以同设备、同版本词库各预热后至少 1,000 次采样。查询和筛选 p95 ≤5 ms，自有效提交观察至可点击 p95，Mac ≤50 ms、iOS ≤80 ms；另报从用户选词到可点击的全程及冷启动。普通键入 p95 相对基线增量目标 ≤2 ms，30 分钟连选/换框内存无持续增长。先使用有界每轮数据；出现回归时通过独立开关回到普通输入。 |

### 分阶段发布

| 阶段 | 范围与晋级条件 |
|---|---|
| 开发内测 | 两端的开发构建供维护者手动开启。先通过逐键回放、四种新旧组合、宿主写入位置与按键保序测试，再向试用者发包。 |
| 邀请试用 | macOS、iOS 分别邀请少量用户主动开启。建议每端至少 3 人、连续 2 天，合计完成至少 30 次联想选择和 100 次忽略后直接打字，包含切框与快速连击。记录次数、延迟、问题类别及可重现步骤，正文不进入日志。 |
| 正式发布 | 各端独立晋级。完成本节全部验收、达到推荐质量及性能目标，且试用期间错位写入、重复写入、丢失或重复按键均为零，才在该端正式包中启用默认值。升级沿用显式偏好。 |
| 暂停与回退 | 发现一次上述写入或按键错误即暂停该端放量，先让受影响用户用现有开关关闭，再用修复构建关闭功能入口或回退实现。构建可用性与用户偏好分开保存，修复后从对应验证和邀请试用重新开始。 |
