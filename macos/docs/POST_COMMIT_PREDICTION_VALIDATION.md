# 中文持续联想开发验证

2026-12-04 在 Apple M1 Pro、macOS 27.2.1、iOS 27.2 模拟器和 iPhone 15 Pro（iOS 27.2.1）验证。下文的首次验收使用手动开启联想的构建。当前版本在两端默认开启“中文持续联想”，升级保留手动关闭的选择。macOS 可在输入菜单的“设置… → 常规”调整，iOS 可长按日常键盘的 `123` 打开“言泉设置”调整。词库随包分发，全程可以离线使用。[开发计划](POST_COMMIT_PREDICTION.md)

默认开启的安装验证使用 Mac 版 2.6.0（构建 8）和 iPhone 15 Pro 上的 iOS 版 0.1（构建 2）。运行中的 Mac 输入法和 iPhone 日常键盘均读回“开启”。Mac 系统输入法、iOS 日常键盘和测试键盘都在未传联想开关的情况下输入了“努力学习方法”，两端忽略候选后都得到“努力明天”。用上一构建创建三份隔离词库升级，原先未设置、手动关闭、手动开启的结果依次为开启、关闭、开启。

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

七条句末误展示出现在“这场讨论到此结束”“他只回了一个字”“我把你写的备注看完了”“收到，谢谢提醒”“对方轻声说好”“她选中了表格里的零”“那页的页脚印着完”。例如末尾“零”仍返回“排放”。此时句号尚未输入，用户可以继续打标点。维护者后续评估建议是否顺畅，人工通顺度评分和双端用户试用留待维护者后续评估。

## 写入与兼容

| 用例 | 观测 |
|---|---|
| macOS AppKit | 在真实 `NSTextView`、候选窗和 socket 会话中验证三轮续选、↓ 加回车、忽略后自行输入、数字直选、列表边界、被动按键、Esc、非空选区、光标移动、替换、不可读文档与失焦。在长段落中间插入“努力学习”时，两侧的 emoji 和原文均保留。光标右侧被等长替换后，旧候选失效。 |
| macOS 注册的系统输入法 | 已安装的签名输入法经系统 InputMethodKit，实际在标准 `NSTextView` 中输入“努力学习方法”和“努力明天”。切到内容相同的另一个文本框后按 ↓、回车，新框按自己的规则换行，旧框保留“努力”。测试覆盖系统后台刷新输入菜单时的连续选词。 |
| macOS 外部应用 | 构建 9 在 ChatGPT 桌面 App 的消息草稿、备忘录正文空白新行和文本编辑临时文稿中通过真实按键与鼠标点选验证，结果见下节。早期在 Chrome 本地文本框的测试只收到拉丁字母，未验证 Chrome 的中文输入。 |
| iOS 两种键盘 | 模拟器及真机覆盖日常键盘的连续选择、UIKit 测试键盘的手动续输。真机全拼和小鹤双拼均得到“努力学习方法就是”。双击只写一次。 |
| iPhone 15 Pro 日常操作 | 切到数字页或表情面板后再点旧候选，正文仍是“努力”。数字页的 `3` 写成“努力3”。字符模型就绪时可连续点出“努力学习方法”。逐字按下并抬起拼音键得到“努力明天”，长按取消一个字母后继续打字也得到相同正文。 |
| 快速按键 | 点选后立即开始 `mingtian` 得到“努力学习明天”。人为延迟引擎 180 ms 时，100 ms 的写入期限生效，正文为“努力明天”。 |
| iOS 文档边界 | 在有 96 个汉字的重复文本后提交“努力”不会展示联想。方向键、空格轨迹板移动及选区变化收窗。初始为空的短字段可以持续联想。 |
| 协议与偏好 | 新旧客户端和服务的四种组合保留普通打字。一个新服务同时接入新旧客户端。两个新客户端即便使用相同的外部 context 编号也不能互选。短语省略、显式清空、开关重启、非法载荷、错误版本、重复选择、重复观察和嵌入响应缩容重取均有独立夹具。 |
| 词库写入与降级 | 在正常“努力”提交后对隔离的用户数据库取完整逻辑快照。展示、选择、确认、取消后内容相同，随后手动选“明天”产生正常学习记录。移除测试词库的后继表、禁用模型后，普通拼音仍可输入。 |

### macOS 真实应用验证与新编辑器首词回归

在 macOS 27.2.1 安装签名的言泉 2.6.0（构建 9），选用系统注册的言泉输入法。每款应用分别输入 `nuli`，用鼠标选择“努力”。第一轮继续点“学习”和“方法”，第二轮看到“学习”后直接键入 `mingtian`，按空格确认“明天”。每次都核对了候选窗和编辑框的实际正文。

| 应用与输入位置 | “努力”后的候选 | 连选两次的正文 | 忽略推荐的正文 |
|---|---|---|---|
| ChatGPT 26.1123.101703，未发送的消息草稿 | 学习、提高、工作、奋斗、做到 | 努力学习方法 | 努力明天 |
| 备忘录 4.13，新笔记的空白新行 | 学习、提高、工作、奋斗、做到 | 努力学习方法 | 努力明天 |
| 文本编辑 1.21，临时文稿 | 学习、提高、工作、奋斗、做到 | 努力学习方法 | 努力明天 |

ChatGPT 和备忘录的输入框可返回光标位置和精确区间的文字，同时将文档总长度报为零。空段落还会在上屏过程中更新末尾的换行。输入法在自身组合结束后核对绝对光标和已写入的文字，确认右侧边界才展示联想。在文本编辑中让宿主把“努力”替换成“测试”，光标仍在第二个字后。点击此前“学习”的屏幕位置，正文保持“测试”。

构建 9 在 ChatGPT 新聊天里用空格确认“努力”时，曾有一次未显示联想，再试可见“学习、提高、工作、奋斗、做到”。系统输入法日志显示，未出候选的那次在第一键请求光标前文时就未能建立有效基线。构建 10 为这个首词场景增加了回归用例。测试输入框起初报告超出正文的旧光标，组合开始后才给出真实位置。只有同一客户端的言泉拼音确实从绝对位置零开始、选区为空，并能读回上屏的完整词时，才允许建立新基线。该用例在构建 9 上复现失败，在构建 10 上可连续选出“努力学习方法”。在已有正文中间遇到相同的首次读取失败、在等待中换框再返回、右侧出现普通文字或第三个换行时，旧候选均失效。

### iOS 宿主主动改写正文

iPhone 15 Pro 上的构建 2 可以稳定复现两种误写。应用把 `UITextView.text` 从“努力”改成“改动”，点击原来的“学习”得到“改动学习”。通过 `replace(_:withText:)` 把同一段替换成“粘贴”，旧点击得到“粘贴学习”。两种操作都没有额外通知键盘，重复读取文档代理仍能读到旧的“努力”。

构建 3 在准备联想列表和处理点选时，通过 `adjustTextPosition(byCharacterOffset:)` 请求位于文首之前的位置。实测的原生和网页输入框都保留了原有光标。键盘根据当前文档的回调方式复核正文。单次回报的输入框需要分别回应两次请求。网页输入框可能先回报 UIKit 缓存，再回报页面正文，因此同一次请求的两次回报都必须吻合。每次校验都核对文档标识、光标左侧完整预期文本、空右文和空选区。超出点击后的 100 ms、焦点或选区变化、正文不符时，取消点选并放行后续按键。普通拼音按键直接走原有路径。[键盘实现](../../ios/app/Keyboard/CommandKeyboardController.swift) · [Apple 文本位置](https://developer.apple.com/documentation/uikit/uitextinput/position(from:offset:))

回归宿主在键盘扩展之外读取两个真实输入框的正文和选区。相同设备上的构建 3 对上述两种旧点击分别保留“改动”和“粘贴”，光标均停在第二个字后。覆盖的改写还包括清空、缩短、改变光标右侧、在原词前加整段文字，以及直接修改 `textStorage`。选中文字、切换到内容相同的另一个框、系统粘贴、撤销和重做也检查实际正文和选区。单独让宿主主线程在点击期间忙碌 400 ms，恢复后旧点击仍未写入。[双字段回归宿主](../../ios/app/Host/AppDelegate.swift)

在同一部手机的独立测试应用中，`UITextField`、网页 `input` 和 `textarea` 均实际连选出“努力学习方法”。网页通过 JavaScript 给 `value` 赋值后，点击旧“学习”保留“改动”。页面在改写后把光标移到文首并忙碌，恢复后正文和光标都保持原样。仓库中的网页回归用例直接读取 DOM 的 `value`、`selectionStart` 和 `selectionEnd`。Apple 的文档代理分别提供上下文读取和插入，最后一次复核与写入之间没有跨进程原子保证。[网页回归用例](../../ios/app/Host/PredictionField.html) · [Apple 文档代理](https://developer.apple.com/documentation/uikit/uitextdocumentproxy)

### iOS 备忘录的空白新行

在 iPhone 15 Pro（iOS 27.2.1）的系统备忘录里，构建 3 在笔记首行可以联想，新笔记先回车或已有标题后另起一行时，选中“努力”后候选栏为空。换行符和上一段已经属于输入框正文，旧版只在整个输入框为空时记录联想起点。

构建 4 在开始拼音输入时记录文档标识、选区和光标两侧的可见文字。键盘自己上屏后，备忘录有时只返回当前段落。键盘在展示联想前重新读取上下文，要求已上屏的词链完整、剩余前文与原文末尾吻合、右侧可见文字相同。点选仍须在 100 ms 内得到宿主复核。新笔记先换行、已有标题后换行，以及 252 个 UTF-16 单元的前文后另起一行，均能从“努力”连续选出“学习”“方法”。点选普通候选和按空格上屏各自通过，忽略候选另打 `mingtian` 得到“努力明天”。

另建一条有标题和正文的测试笔记，保存后重新打开。在空白新行从系统拼音切回言泉时，备忘录起初只给键盘一个换行符，随后又返回较长的前文。键盘只在自己上屏后的宿主回报中扩展已知前文，要求新窗口完整保留原来看到的末尾。真机上点“学习”后仍会出现“方法”，再点一次，正文为“努力学习方法”。

在另一条空白新行点第三项“工作”，正文为“努力工作”，下一轮显示“人员、经验、环境、计划”等词。原生输入框自动回放了 40 轮换行后连选、50 轮忽略联想直接打字、50 轮点选时立即按下下一个拼音首字母，三组正文均无差错。临时关闭联想后点旧位置，正文保持“努力”。

同一部真机使用“言泉 · 中文”日常键盘，在以下 App 的实际界面点按字母与候选。每处分别检查候选栏、连续点选后的正文，以及放弃联想后自行输入的正文。

| App 与输入位置 | “努力”后的候选 | 连选两次 | 直接打 `mingtian` |
|---|---|---|---|
| Safari 离线网页的多行文本框 | 学习、提高、工作等 | 努力学习方法 | 努力明天 |
| 信息，新信息正文，收件人留空 | 学习、提高、工作等 | 努力学习方法 | 努力明天 |
| 日历，新日程的多行备注，先回车 | 学习、提高、工作等 | 努力学习方法 | 努力明天 |
| Chrome，“在网页中查找”单行搜索框 | 学习、提高、工作等 | 努力学习方法 | 努力明天 |

信息草稿未发送，日程已取消。Chrome 的页内查找框较窄，另在点按结束后通过日常键盘的文档代理核对了两次完整文本、空右文和空选区。

构建 4 还通过了 19 项真机宿主回归，每项都核对宿主保存的正文与选区。原生输入框改写“努力”、改写可见前后文、改变选区或切换输入框后，点旧词均未追加文字。网页改写和推迟响应时也保留了改写后的正文和光标。原生与网页正常连选、忽略联想继续打字均得到预期正文。

`UITextDocumentProxy` 的可见范围也决定了能识别哪些静默改写。在原生多段输入框中，单独改写光标后下一段时，iOS 27.2.1 返回的右文仍为空。此时若光标和“努力”保持原样，旧列表仍可能在这个原位置追加“学习”。宿主回归单独核对了改写后的下一段和实际选区。当前段落的词、可见左右文本以及选区变化另有独立的拒绝写入用例。

## 性能

构建 3 在同一部 iPhone 15 Pro 上使用日常键盘、启用字符模型，以 85 ms 的按键间隔连续回放 100 轮。每轮均得到“努力学习方法”。300 次候选更新中，从观察到提交至候选栏更新的 P95 为 2.89 ms，从选词至候选栏更新的 P95 为 39.07 ms。冷启动第一笔分别为 59.53 和 60.77 ms。

点“学习”的同时按下 `mingtian` 的首字母，100 轮均为“努力学习明天”。忽略联想直接打字，以及关闭联想后直接打字，各 100 轮均为“努力明天”。这两组各记录了 1,200 个拼音字母，松键至候选更新的 P95 分别为 3.26 ms 和 3.22 ms。

下表保留首次验收构建的数据，包含修复前 iPhone 15 Pro 的基线。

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

```sh
ios/scripts/device_keyboard.sh swiftui prediction_chain_100 'mode=type learning=0 lm=1 pace=85 keys=nuli_#1#1 cycles=100 expect=努力学习方法'
ios/scripts/device_keyboard.sh swiftui prediction_picktype_100 'mode=type learning=0 lm=1 pace=90 keys=nuli_{picktype}ingtian_ cycles=100 expect=努力学习明天'
```

复测多段正文时，以下命令把光标放在预置文本中，分别验证连续点选、直接打字和宿主改写。首次 `#1` 是普通拼音选词，后续 `#1` 点击当前联想栏的首项。报告取自宿主文本框，正文或选区不符合预期时脚本会返回失败。

```sh
(
  set -e
  for edit in note-chain note-manual note-anchor note-left note-right note-hidden-right
  do
    case "$edit" in
      note-chain) keys='nuli#1#1#1' ;;
      note-manual) keys='nuli#1mingtian_' ;;
      *) keys='nuli#1#1' ;;
    esac
    ios/scripts/device_keyboard.sh swiftui "$edit" "mode=type learning=0 lm=0 pace=600 hostedit=$edit keys=$keys"
  done
)
```

以下命令从空输入框开始，覆盖替换、粘贴、撤销、失焦和延迟响应等场景。

```sh
(
  set -e
  for edit in replace range storage empty short longer middle trailing longleading longtrailing farend paragraph selection focus notified paste undo redo busy unchanged
  do
    ios/scripts/device_keyboard.sh swiftui "prediction_$edit" "mode=type learning=0 lm=0 pace=600 hostedit=$edit keys=nuli_#1"
  done
)
ios/scripts/device_keyboard.sh swiftui prediction_host_chain 'mode=type learning=0 lm=0 pace=600 hostedit=chain keys=nuli_#1#1'
ios/scripts/device_keyboard.sh swiftui prediction_host_manual 'mode=type learning=0 lm=0 pace=600 hostedit=manual keys=nuli_mingtian_'
ios/scripts/device_keyboard.sh swiftui prediction_host_retype 'mode=type learning=0 lm=0 pace=600 hostedit=retype keys=nuli_{picktype}ingtian_'
```

在这些命令中把 `hostedit` 设为 `web-replace`、`web-trailing`、`web-busy`、`web-busystart` 或 `web-earlybusy` 可复测网页改写及延迟回报。取 `web-chain`、`web-manual`、`web-retype` 时，分别沿用上面三个宿主命令的按键序列。
