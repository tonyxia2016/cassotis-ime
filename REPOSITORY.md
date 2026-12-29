# 仓库结构

本仓库（`tonyxia2016/cassotis-ime`）统一管理言泉输入法的 Windows、macOS、iOS 三端和词库。所有开发都在 `master` 分支完成，不再另建兄弟目录或单独的仓库。

| 目录 | 内容 | 来源 | 构建入口 |
|---|---|---|---|
| 根目录（`src/`、`out/`、`installer/` …） | Windows 版，Delphi + TSF | fork 自 [shenmin/cassotis-ime](https://github.com/shenmin/cassotis-ime)，`upstream` 远程 | [BUILD.md](BUILD.md) |
| `macos/` | macOS 版，Free Pascal 引擎 + InputMethodKit / AppKit 前端 | [shenmin/cassotis-ime-mac](https://github.com/shenmin/cassotis-ime-mac) v2.6.0 快照 | [macos/BUILD.md](macos/BUILD.md) |
| `ios/` | iOS 键盘扩展（第 0 阶段已通过；字符模型经 Core ML 运行） | 本仓库自有 | [ios/README.md](ios/README.md) |
| `lexicon/` | 词库构建产物与脚本 | [shenmin/cassotis-lexicon](https://github.com/shenmin/cassotis-lexicon) v2.6.0 快照 | [lexicon/README.zh-Hans.md](lexicon/README.zh-Hans.md) |

## 各部分的关系

- **引擎：** Windows 版的引擎在根目录 `src/engine`。macOS 版移植时已经分叉（37 个引擎单元里多数有差异），所以 `macos/src` 单独保留。iOS 不带自己的副本，直接编译 `macos/src`；嵌入用的 C ABI 在 `macos/src/embed/`，只在定义 `CASSOTIS_EMBEDDED` 时参与编译，macOS 构建不受影响。
- **词库：** Windows 的 `out/rebuild_dict.ps1` 和 macOS 的 `macos/scripts/build_dictionaries.py` 默认读取 `lexicon/`，找不到时才用旁边的 `../cassotis-lexicon` 检出。iOS 用 macOS 构建出的 `macos/build/dictionaries/dict_sc.db`。
- **模型：** 根目录 `data/models/char_lm` 与 `macos/data/models/char_lm` 的四个模型分片是同一批 git blob，只存一份。macOS 和 iOS 还可以用同一个模型的 Core ML 形式：`macos/scripts/build_coreml_model.sh` 把 `char_lm.onnx` 转成 `macos/build/coreml/char_lm.mlmodelc`，转换结果不入库。

## 与上游 v2.6.0 的差异

`macos/` 和 `lexicon/` 都按上游 `v2.6.0` 标签逐字节导入（macOS 提交 `a56d9ef`，词库提交 `bbf3ae3`）。之后在本仓库里的改动：

- **macOS 加固：** 删除了 `CASSOTIS_RUNTIME_LIBRARY`、`CASSOTIS_SQLITE_LIBRARY`、`CASSOTIS_SOCKET`、`CASSOTIS_ENGINE_EXECUTABLE` 四个环境变量，它们能改写引擎加载的动态库、输入法连接的 socket 和启动的引擎。
- **引擎：**
  - 支持嵌入 iOS 键盘扩展。
  - 新增内存旋钮，默认值等于 macOS 原值。
  - 修复 FPC 3.2.2 `TQueue` 无界增长，给几张原来没有上限的表加了界。这两项修复对 macOS 也生效。
  - 用回放语料核对过：缓存 100% 时，候选与原始引擎逐键相同。
- **构建：** 两端默认读取仓库内的 `lexicon/`。
- **Core ML 推理：** 新增 `macos/src/host/native/nc_char_lm_coreml.mm`，与 ONNX Runtime 桥接库导出同一组 `nc_lm_*` 函数，共用 `nc_char_lm_ort.inc` 里的全部算法，在神经网络引擎上运行。`macos/src/host/nc_lm_runtime.pas` 负责选择后端：macOS 有 Core ML 模型时优先用它，否则用 ONNX Runtime；iOS 只有 Core ML，并且直接静态链接。嵌入构建因此重新编进了字符模型和整句纠错两个宿主，可用 `char_lm` 选项关闭。
- **延后排序：** `char_lm_deferred` 打开时，按键先只按词库排序并立即返回，前端轮询时再用模型重建候选。新的拼音字母或退格会打断正在进行的重建；空格、回车、选候选等它做完，上屏的是模型排好的结果。iOS 键盘（嵌入构建）默认打开，用 `cassotis_core_interrupt` 在进程内打断。macOS 输入法从 2026-11-08 起也默认打开，`cassotis-engine --no-char-lm-deferred` 可关闭。macOS 的引擎是独立进程，打断这样做：
  - 轮询期间，`nc_unix_socket_server.pas` 里的一个线程窥探（`MSG_PEEK`）客户端 socket，看到这类按键就打断重建。
  - 轮询开始前，这类按键已经读进服务端缓冲区的话，这次轮询直接返回（`SkipNextPoll`）。
  - 前端 `EngineClient` 的轮询改为先发出，在之后的定时器里取回，按键不再等轮询。
  - Tab 续写和一键重排（`char_lm_async`，在后台用模型）不在按键时排进后台，而是在轮询用模型重建、整理好显示的一页之后再排，与按键里排序时的次序相同。按键时就排的话，它们按词库排序算，回来后对不上模型排好的状态，大多被丢掉，Tab 续写少了七成，而且前端会因此提前停止轮询。
- **用过的词排在最前面：** 上游的学习只调整同一个输入内的排序，首字母查不到用户词，自定义短语只进 Tab 补全区。这里改成：
  - 学过的用户词和用过的词库词（`dict_user`、`dict_user_stats`），打全拼或缩写都排在候选最前面，自定义短语在它们之前。这是生成一页候选的最后一步（`apply_personal_candidates`），后面没有排序阶段能把它们换下去。引擎排第一的词是其中之一时仍排第一，语言模型的选择因此保留；其余按用过的次数。
  - 缩写按音节匹配（`nc_pinyin_letters_spell_word`）：每个音节至少打第一个字母（`mmd`、`mmda`、`memd` 都拼 `memeda`）。输入本身是完整拼音时不当缩写。
  - 用 Tab 接受的词也学习。上游不学（注释写着预测的后缀和拼接的词都不进用户词），拼接的词（`么么` + `哒`）选多少次也进不了候选。
  - 用缩写选中的词同时记到词自己的读音下，全拼和别的缩写都能找到它。
  - 上屏的每个词都记一次（`record_words_used`）：整句一次上屏时按句子的分词切开读音，句子里两个字以上的词各记一次；分段选词时先选的词也记，缩写拼出来存成缩写词的也一样。上游只记整个输入和最后一段，先选的词只记在本次会话里。
  - 英文识别不再和缩写抢位置（用户原话：输入法可以不怎么考虑英文）：有中文读法的输入，只有用户按字母上屏过才默认选中字母；有用过的词时，按字母上屏过也不选中。没有中文读法的纯英文、Shift 打的大写和手动选中的不变。
- **iOS 导入自定义短语（嵌入接口新函数 `cassotis_core_parse_phrases`）：** 键盘从剪贴板导入 macOS 导出的短语 JSON，用 macOS 设置导入文件时的同一个函数 `nc_parse_custom_phrases` 解析，接受和拒绝的与 macOS 完全相同。不用 Apple 的 JSON 解析器，因为它放过方括号前多余的逗号，而 macOS 的严格解析拒绝。函数只在 `CASSOTIS_EMBEDDED` 时编译，macOS 构建不受影响。
- **只读候选页（IPC 新请求 `imt_candidate_pages`）：** 按候选版本号读取之后最多三页候选，引擎的当前页和选择不动。iOS 键盘的候选列表靠它边滚动边加载；改用翻页键的话会被当成用户翻页，延后排序就不再生效。新类型追加在枚举末尾，不影响已有消息；macOS 客户端不发这个请求。
- **多音字词库**按字形收录 Unihan 现代汉语字典中的各个读音，整词沿用词条的读音。macOS 和 iOS 分段组词时可以翻页选到首音节对应的单字。
- **全拼的单字和整词同页显示。** macOS 和 iOS 输入 `yue` 时，除“月、越、约”等单字外，还可以选 `yu'e` 对应的“余额”。`xian` 的“西安”、`jie` 的“饥饿”和 `qie` 的“企鹅”沿用同一规则。引擎按两个完整音节查词，只补入词库命中的整词。默认将第一个词放在第 4 位，每页只有 3 项时放在第 3 位，其他同音词从下一页开始。自定义短语和用过的词仍按原规则优先。手动输入隔音符时沿用指定的音节边界。

## 与上游同步

- **Windows 部分：** `git fetch upstream` 后合并 `upstream/master`。`macos/`、`ios/`、`lexicon/` 不在上游里，合并不会冲突。
- **macOS 和词库：** 上游发布新版时，用 `git archive <标签>` 导出，覆盖到对应目录，再把上面列出的本地差异重新核对一遍。每次单独提交，提交说明写明上游提交号。

## 许可

- 输入法代码（根目录、`macos/`、`ios/`）：GPL-3.0。
- `lexicon/` 的数据：CC BY-SA 4.0，附 THUOCL 与 chinese-poetry 的许可，见 `lexicon/LICENSE` 和 `lexicon/attribution/`。
