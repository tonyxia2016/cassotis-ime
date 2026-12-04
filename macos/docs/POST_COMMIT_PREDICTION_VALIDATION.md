# 中文持续联想开发验证

2026-12-04 在 Apple M1 Pro、macOS 27.2.1、iOS 27.2 模拟器和 iPhone 15 Pro（iOS 27.2.1）验证。开发构建默认关闭。macOS 在输入菜单的“设置… → 常规”开启“中文持续联想”，iOS 在日常键盘的“言泉设置”开启。词库随包分发，全程可以离线使用。[开发计划](POST_COMMIT_PREDICTION.md)

## 词库能推荐什么

简体库首次提交“努力”后显示“学习、提高、工作、奋斗、做到”。选“学习”只追加这两个字，随后可以继续选“方法”和“就是”。直接输入 `mingtian` 得到“努力明天”。多词路径也经 socket 实测，“药品 → 监督 → 管理 → 委员会”按长路径优先补齐候选，“中华 → 人民共和国 → 成立”保留了后继中“人民”和“共和国”的分词。“你好”没有符合长度门槛的后继，会直接收窗。繁体库实际返回“學習”，小鹤双拼 `xtxi` 提交“学习”后可以选“方法”。[词库查询](../src/engine/nc_dictionary_sqlite.pas) · [选词和回退逻辑](../src/engine/nc_post_commit_prediction.pas)

冻结的简体评测集有十个题材，每类 20 句。180 句有明确后继，另 20 句在锚点处收句。以整句去除标点、空白与路径分隔符，与仓库中可取得的 30 份词库构建文本、样例和回放文本核对，200 个句子互不重复，未发现整句重合。未分发的上游语料不在核对范围内。评测从选中的锚词起步，另用连续选词回放检验多词回退。[评测句境](../tools/bench/prediction_contexts.tsv) · [评测程序](../tools/bench/prediction_quality.py)

| 简体库指标 | 实测 |
|---|---:|
| 至少显示一项 | 143 / 200（71.5%） |
| 真实下一词排在前三 | 13 / 180（7.2%） |
| 真实下一词排在前五 | 19 / 180（10.6%） |
| 句末仍展示 | 7 / 20（35%） |
| 热词库查询与候选过滤，各 1,000 次 | 两次测量的 P95 分别为 0.027 和 0.034 ms |

七条句末误展示出现在“这场讨论到此结束”“他只回了一个字”“我把你写的备注看完了”“收到，谢谢提醒”“对方轻声说好”“她选中了表格里的零”“那页的页脚印着完”。例如末尾“零”仍返回“排放”。此时句号尚未输入，用户可以继续打标点。维护者后续评估建议是否顺畅，本次没有人工通顺率或双端试用成绩。正式版的默认开启条件仍待评估。

## 写入与兼容

| 用例 | 观测 |
|---|---|
| macOS AppKit | 在真实 `NSTextView`、候选窗和 socket 会话中验证三轮续选、↓ 加回车、忽略后自行输入、数字直选、列表边界、被动按键、Esc、非空选区、光标移动、替换、不可读文档与失焦。在长段落中间插入“努力学习”时，两侧的 emoji 和原文均保留。光标右侧被等长替换后，旧候选失效。 |
| macOS 注册的系统输入法 | 已安装的签名输入法经系统 InputMethodKit，实际在标准 `NSTextView` 中输入“努力学习方法”和“努力明天”。切到内容相同的另一个文本框后按 ↓、回车，新框按自己的规则换行，旧框保留“努力”。测试覆盖系统后台刷新输入菜单时的连续选词。 |
| macOS 外部应用 | 分别在 TextEdit 临时文稿、备忘录搜索框和 Chrome 本地文本框尝试通过桌面自动化键入。三者收到拉丁字母。Chrome 只发出普通 `input` 事件。该路径未验证三款宿主经系统 IMK 进行的端到端中文输入。 |
| iOS 两种键盘 | 模拟器及真机覆盖日常键盘的连续选择、UIKit 测试键盘的手动续输。真机全拼和小鹤双拼均得到“努力学习方法就是”。双击只写一次。 |
| iPhone 15 Pro 日常操作 | 切到数字页或表情面板后再点旧候选，正文仍是“努力”。数字页的 `3` 写成“努力3”。字符模型就绪时可连续点出“努力学习方法”。逐字按下并抬起拼音键得到“努力明天”，长按取消一个字母后继续打字也得到相同正文。 |
| 快速按键 | 点选后立即开始 `mingtian` 得到“努力学习明天”。人为延迟引擎 180 ms 时，100 ms 的写入期限生效，正文为“努力明天”。 |
| iOS 文档边界 | 在有 96 个汉字的重复文本后提交“努力”不会展示联想。方向键、空格轨迹板移动及选区变化收窗。初始为空的短字段可以持续联想。 |
| 协议与偏好 | 新旧客户端和服务的四种组合保留普通打字。一个新服务同时接入新旧客户端。两个新客户端即便使用相同的外部 context 编号也不能互选。短语省略、显式清空、开关重启、非法载荷、错误版本、重复选择、重复观察和嵌入响应缩容重取均有独立夹具。 |
| 词库写入与降级 | 在正常“努力”提交后对隔离的用户数据库取完整逻辑快照。展示、选择、确认、取消后内容相同，随后手动选“明天”产生正常学习记录。移除测试词库的后继表、禁用模型后，普通拼音仍可输入。 |

### iOS 宿主主动改写正文

真机上用两个具有相同内容的 UITextView 切换焦点，旧点击没有改写任一字段。非空选区、系统粘贴、撤销、重做和通过输入代理通知的替换也都撤销了旧候选。用 UIKit 粘贴“粘贴”后点击旧按钮，两个文本框的正文保持原样。键盘在收到宿主变更通知时立即清理候选，并在实际写入前复核文档 ID、选区和左右文。[Apple 自定义键盘文本交互](https://developer.apple.com/documentation/uikit/handling-text-interactions-in-custom-keyboards)

另一个可复现的边界会阻止 iOS 正式放量。若宿主在同一字段直接给 `UITextView.text` 赋值，把“努力”改成等长的“改动”，UIKit 仍可能向键盘返回“努力”。在 iPhone 15 Pro 上点击旧的“学习”得到“改动学习”。通过文本范围把原文改为“粘贴”且缺少有效通知时，旧点击同样得到“粘贴学习”。公开的 UITextDocumentProxy 只提供系统传来的上下文和写入方法，缺少“左文仍等于预期值才插入”的原子操作。当前开发开关可供验证。在这个用例可靠通过前，iOS 保持默认关闭。[Apple 文档代理](https://developer.apple.com/documentation/uikit/uitextdocumentproxy) · [双字段回归宿主](../../ios/app/Host/AppDelegate.swift)

## 性能

| 测量 | 样本与结果 |
|---|---|
| Mac socket 上屏观察至返回候选 | 1,000 次，P95 0.29 ms，自引擎选词起算 P95 1.68 ms |
| Mac 实际 AppKit 候选窗 | 1,000 次，宿主完成插入到候选可点 P95 21.45 ms，按空格选词至可点 P95 23.19 ms。强制绘制完成 P95 22.15 ms。本次进程启动后的第一次，插入至可点为 9.62 ms，选词至可点为 18.76 ms。 |
| Mac 普通拼音 | 原版 `7517eae`、新版关闭、新版开启并忽略，各回放 55 句、1,519 键。三组的文本、选中项、逐键候选列表、Tab 补全和提交逐项相同。逐键 P95 依次为 67.19、61.21、55.90 ms，均在同一设备上测得。 |
| iPhone 15 Pro 日常键盘 | 350 轮、1,050 次候选更新。观察到候选栏更新 P95 4.16 ms，选词至更新 P95 5.54 ms。扩展启动后的首个样本分别为 1.97、3.36 ms。每轮正文均为“努力学习方法”。 |
| iPhone 15 Pro 普通拼音，关闭字符模型 | 开关各 100 轮、各 1,200 个字母。关闭与开启并忽略时，松键至候选栏更新 P95 分别为 14.37、14.25 ms。两组正文均为“努力明天”。 |
| iPhone 15 Pro 普通拼音，使用日常键盘的字符模型 | 每个拼音键按下 55 ms 后抬起，按下时开始计算候选。关闭联想与开启后忽略各 100 轮、各 1,200 个字母，松键至候选更新 P95 分别为 3.25、3.22 ms。200 轮正文均为“努力明天”。 |
| Mac 持续运行 | 1,802 秒、6,360 轮。helper RSS 的首、末五分钟中位数分别为 29.67、29.58 MiB，最高采样 72.03 MiB。 |
| iPhone 15 Pro 持续运行 | 1,802 秒、966 轮连续选择后立即手动续输。每轮正文均为“努力学习明天”。扩展内存首末五次分钟采样中位数分别为 14.95、19.16 MiB，全程峰值 19.56 MiB。约第 12 分钟有一次台阶式上升，末 15 次分钟采样为 18.95～19.19 MiB。 |
| iOS 模拟器持续运行 | 1,801 秒、1,793 轮、5,379 次候选更新，正文全部为“努力学习方法”。第 5 至 30 次分钟采样为 20.08～20.28 MiB，峰值 20.63 MiB。进程结束前的 `leaks` 检出 1 处 32 字节。 |

首次模拟器长测发现引擎线程每次出队都会留下 Swift 闭包。旧版 25 轮后有 825 处泄漏，30 分钟后有 66,285 处。改为在同一引擎线程执行 `DispatchWorkItem` 后，25 轮和 30 分钟结束时各只检出 1 处 32 字节。分钟采样仍包含测试期间保存耗时样本所占的内存。

AppKit 测量使用实际可点的面板，iOS 测量截止于主线程应用候选视图。模拟器与真机的内存数据各自取自同一进程。测量时使用临时数据库或关闭学习。iPhone 15 Pro 的联想耗时和 30 分钟长测关闭字符模型，以测量词库联想和键盘本身的开销。普通拼音另测了日常键盘在字符模型就绪、按下时开始计算候选的路径。

## 复现

在仓库根目录构建好 macOS 引擎和基础词库后运行以下命令。AppKit 脚本会创建和清理独立的 helper、socket 和用户数据库。协议脚本也只使用临时目录。评测的 `--ballot` 可导出空白评分表。

```sh
macos/tools/bench/prediction_appkit.sh 1000
python3 macos/tools/bench/prediction_protocol.py --engine macos/build/arm64/bin/cassotis-engine macos/build/dictionaries/dict_sc.db
python3 macos/tools/bench/prediction_quality.py --boundaries macos/build/dictionaries/dict_sc.db
```

在已开启“中文持续联想”、选择全拼和简体词库的 Mac 测试账户上，可运行 `macos/tools/bench/prediction_appkit.sh --system` 检查注册的输入法。这个用例创建三个临时文本框，经系统输入法进行普通选词，沿用该账户的学习设置。运行时若切换窗口或点击其他位置，候选也会按日常使用规则撤下。IMK 会在后台请求菜单数据，输入法在菜单真正跟踪操作或用户点击时收起联想。[Apple 输入法菜单](https://developer.apple.com/documentation/inputmethodkit/imkinputcontroller/menu%28%29)

iOS 的 `mode=type` 接受 `prediction`、`scheme`、`expect`、`cycles` 和 `soak`（秒）。以下命令限定 iPhone 15 Pro（`iPhone16,1`）。同时连接多台手机时，型号匹配失败会退出。已设置 `CASSOTIS_DEVICE` 的环境使用指定设备 ID。耗时记录在报告的 `observation_to_draw_ms` 和 `selection_to_draw_ms`。`prediction=0` 可做普通输入对照。[设备与模拟器运行说明](../../ios/README.md)

```sh
unset CASSOTIS_DEVICE
export CASSOTIS_DEVICE_MODEL=iPhone16,1
ios/scripts/device_keyboard.sh swiftui prediction_chain 'mode=type prediction=1 lm=0 learning=0 keys=nuli_#1#1 expect=努力学习方法'
ios/scripts/device_keyboard.sh uikit prediction_manual 'mode=type prediction=1 lm=0 learning=0 keys=nuli_mingtian_ expect=努力明天'
```

复测日常键盘的普通按键耗时时，使用 `mode=type learning=0 lm=1 taps=1 hold=55 pace=60 keys=nuli_mingtian_ cycles=100 expect=努力明天`，分别指定 `prediction=0` 和 `prediction=1`。每轮从同一个空输入框开始，字符模型在首个按键前就绪。

在同一真机命令中使用 `pace=600 hostedit=focus keys=nuli_#1` 可复现双框测试。把 `focus` 换成 `selection`、`paste`、`undo`、`redo` 或 `notified` 测试正常宿主操作。`replace` 与 `range` 可复现未通知的程序化替换。测试宿主独立记录旧点击前后两个文本框的实际正文，发生额外写入时命令返回失败。
