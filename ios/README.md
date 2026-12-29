# 言泉输入法 iOS 版

iOS 键盘扩展。第 0 阶段验证了 Pascal 引擎能放进键盘扩展，结论和实测数字见 [REPORT.md](REPORT.md)：四条通过标准在 iPhone 15 Pro 上都已达到。第 1 阶段让键盘扩展用上与 macOS 相同的字符模型：模型经 Core ML 在神经网络引擎上运行，见 [REPORT-MODEL.md](REPORT-MODEL.md)。

引擎不在本目录：iOS 与 macOS 编译同一份 `../macos/src`，嵌入用的 C ABI 在 `../macos/src/embed/`。词库数据来自 `../lexicon/`，经 macOS 的构建脚本生成 `dict_sc.db`。

输入 `dan`、`shan` 或 `chan` 都可以选到“单”。输入整词拼音时，既可以直接选“单独”“单县”“单于”，也可以在候选栏先选“单”，再选后面的字。其他多音字同样按各自收录的读音选字。分段时，第二个字一出现就可以点。候选栏和展开的候选表都会记住手指按下时的词条，后台调整顺序后仍按点中的字上屏。

“中文持续联想”默认开启。在备忘录里另起一行，输入 `nuli` 并选中“努力”，候选栏会显示“学习”“工作”等词。轻点空格即可选中第一项“学习”，下一轮联想出现后再点空格可选中“方法”。也可以点选其他联想词，或直接输入下一段拼音。选词时，键盘会向当前输入框复核正文和光标位置。应用改写了光标附近的可见文字、改变了选区，或未及时返回可核对的上下文时，这次选择会取消。若当前使用的是系统拼音，可长按地球键切换到“言泉 · 中文”。长按言泉键盘的 `123` 可在设置中关闭联想，升级会保留已保存的选择。[实现与真机验证](../macos/docs/POST_COMMIT_PREDICTION_VALIDATION.md)

## 需要什么

- macOS、Xcode、Homebrew 的 `fpc`（3.2.2）、Python 3.11+
- 一个装有 numpy、onnx、coremltools 的 Python 环境，用来把字符模型转成 Core ML（见 `../macos/BUILD.md` 的 Core ML 一节），用 `CASSOTIS_COREML_PYTHON` 指向它
- 手机要 iOS 18 及以上：这是项目的最低版本，不为更老的系统写兼容代码。`CASSOTIS_MIN_IOS` 可改运行库和引擎的目标版本，默认 18.0
- 运行模型还要神经引擎至少 16 核（A14 及以后）。iPhone 12 Pro Max（A14）实测可用，见 REPORT-MODEL.md 第 7 节；iPhone XS Max（A12）等机型上，键盘照常工作，只是不用模型，见第 6 节
- 真机开发需要 Apple Development 证书和覆盖目标设备的描述文件。主 App `com.hustmobile.cassotis` 和日常使用的键盘 `com.hustmobile.cassotis.keyboard` 需要同一个 CloudKit 容器和 App Group。测量用的 `com.hustmobile.cassotis.testkeyboard` 使用通配描述文件。
- 默认开发团队为 `TR78TGFZDE`。开发者账户已在 Xcode 登录时，`python3 ../macos/scripts/provision_icloud.py ios ioshost` 可以更新两个开发描述文件。日常构建在本机选取证书和描述文件，可通过 `CASSOTIS_IDENTITY` 和 `CASSOTIS_PROFILE` 指定开发身份和通配描述文件。

## 从零构建

以下命令都在 `ios/` 下执行。先让 macOS 部分生成词库：

```bash
(cd ../macos && ./scripts/build_fpc.sh && python3 scripts/build_dictionaries.py)
```

再构建 iOS：

```bash
./scripts/build_toolchain.sh          # 拉 FPC 3.2.2 源码，交叉构建 iOS 运行库，约 2 分钟
CASSOTIS_COREML_PYTHON=/path/to/coreml-venv/bin/python \
  ./scripts/setup_resources.sh        # 取 dict_sc.db，生成 build/res/char_lm（Core ML 模型，约 170 MB）
python3 scripts/gen_xcodeproj.py
CASSOTIS_FPC_DEFINES=-dCASSOTIS_CMEM ./scripts/build_engine.sh ios
./scripts/build_app.sh                # Release，真机，签名
```

安装到指定 iPhone 时，通过迁移脚本保留该机以前的键盘数据。先用 `xcrun devicectl list devices` 查看设备标识，每部手机使用独立的备份名。

```bash
CASSOTIS_DEVICE="<该机的设备标识>" ./scripts/migrate_keyboard_data.sh iphone-1 \
  --install build/dd/Build/Products/Release-iphoneos/CassotisPOC.app
```

模拟器：FPC 3.2.2 没有 aarch64-iphonesim，`scripts/sim-clang-wrapper.sh` 让汇编器把目标平台改成模拟器即可，不用换编译器：

```bash
CASSOTIS_SIMULATOR=1 ./scripts/build_toolchain.sh
CASSOTIS_FPC_DEFINES=-dCASSOTIS_CMEM ./scripts/build_engine.sh ios-sim
```

`scripts/build_sim.sh` 构建并安装到 `build/sim.udid` 记录的模拟器。新建一台测试用模拟器，并在它的设置里加上两个键盘（只改这台模拟器）：

```bash
UDID=$(xcrun simctl create "Cassotis Test" com.apple.CoreSimulator.SimDeviceType.iPhone-17 com.apple.CoreSimulator.SimRuntime.iOS-27-2)
echo "$UDID" > build/sim.udid && xcrun simctl boot "$UDID"
xcrun simctl spawn "$UDID" defaults write -g AppleKeyboards -array "en_US@sw=QWERTY;hw=Automatic" \
  "com.hustmobile.cassotis.keyboard" "com.hustmobile.cassotis.testkeyboard"
./scripts/build_sim.sh
```

模拟器没有神经网络引擎，键盘在模拟器里不用模型。以下回放中，第一个空格确认拼音，后两个空格分别选择当轮联想的第一项。宿主输入框检查正文为“努力学习方法”，并核对光标位置。

```bash
./scripts/sim_keyboard.sh swiftui 'mode=type prediction=1 learning=0 lm=0 pace=600 keys=nuli___ hostedit=chain'
```

括号内连续选词的回归用例先输入一对括号，再左移一格，点选“努力”后继续打拼音，用空格确认“明天”。原生输入框和网页分别核对两次上屏后的正文与光标，预期为 `（努力|）`、`（努力明天|）`，半角括号同样处理。`|` 表示光标。保持 `pace=600`，以便宿主在下一次输入前检查选区。

```bash
for host in '' web-; do
  ./scripts/sim_keyboard.sh swiftui "mode=type prediction=1 learning=0 lm=0 pace=600 hostedit=${host}pair-full keys={sym:（}{sym:）}{left}nuli#1mingtian_"
  ./scripts/sim_keyboard.sh swiftui "mode=type prediction=1 learning=0 lm=0 pace=600 hostedit=${host}pair-half keys={sym:(}{sym:)}{left}nuli#1mingtian_"
done
```

## iCloud 自动同步

「言泉」App 和键盘内长按 `123` 打开的设置面板都有「iCloud 自动同步」开关，初始为开启，关闭只影响这部设备。键盘需要系统授予新版「言泉」完全访问权限才能联网。键盘打字、学习和保存短语可离线使用。系统为每个键盘扩展分别保存启用状态和权限。[Apple 自定义键盘文档](https://developer.apple.com/library/archive/documentation/General/Conceptual/ExtensibilityPG/CustomKeyboard.html)

在各台 iPhone 和 Mac 的系统设置中登录同一个 iCloud 账户，即可使用同一份私有词库。CloudKit 根据系统 iCloud 身份选择私有数据库，App Store 的「媒体与购买项目」可以使用独立账户。开发版和正式版连接各自的 CloudKit 环境。[Apple 私有数据库文档](https://developer.apple.com/documentation/cloudkit/ckcontainer/privateclouddatabase)

同步包括自定义短语、用户词、选词频次、最近选择、上下文、模糊音和补全反馈。键盘使用时检查距上次尝试是否已有 60 分钟。宿主 App 也会申请最早一小时后的后台刷新，系统决定实际唤醒时间。键盘收起期间，宿主可代传 App Group 中的压缩变更。键盘再次打开时在后台合并下载的记录并刷新引擎。传输通过 CloudKit 的 TLS 连接，包含词句的批次和快照使用加密字段。关闭开关会保留本机词库。[Apple 后台调度文档](https://developer.apple.com/documentation/backgroundtasks/bgtaskrequest/earliestbegindate)

## 更换 App ID 时迁移词库

- **连接开发机的 iPhone** 使用上面的安装命令。脚本在 `build/migration/<备份名>/install-*/` 中分别保留旧键盘和已安装新版的备份，纳入 SQLite 的 WAL，校验完整性，并从手机读回暂存文件核对 SHA-256。新版键盘打开词库时在事务里导入，成功后记录迁移来源。显示 `import pending` 表示快照已到设备，键盘首次实际运行时会继续。
- **已有新词库** 会保留已有短语顺序，追加旧版独有的短语。相同学习记录的历史计数取较大值，避免对早期开发版已复制的使用次数重复计数。两份库中各自独有的学习记录都会保留。
- **面向商店分发** 时，旧版也需要先发布一次带同一 App Group 的过渡更新。旧键盘在用户启用完全访问并使用后，把一致的 SQLite 快照保存在 `group.com.hustmobile.cassotis`。新版第一次读取共享快照后将它合入本机。为过渡构建指定旧的 `CASSOTIS_HOST_ID=com.hustmobile.cassotis.poc`、`CASSOTIS_KEYBOARD_ID=com.hustmobile.cassotis.poc.swiftui` 和 `CASSOTIS_TEST_ID=com.hustmobile.cassotis.poc.keyboard`，并为旧宿主和旧键盘配置该共享组的签名权限。旧版的私有容器仅由旧键盘或已配对的开发机读取。应在迁移完成后再移除旧 App。

## 在 Mac 上回放

同一份引擎、语料和回放代码，在 Mac 上跑得快，用来比较内存策略和候选：

```bash
CASSOTIS_VARIANT=macos-cmem CASSOTIS_FPC_DEFINES=-dCASSOTIS_CMEM ./scripts/build_engine.sh macos
./scripts/build_replay_macos.sh macos-cmem
./scripts/sweep_macos.sh macos-cmem "base:cache_percent=100" \
  "tuned:cache_percent=6 sqlite_cache_kib=2048 sqlite_mmap_mib=320 query_path_on_demand=1 prewarm_short_lookups=0"
```

回放会给每次运行算一个候选摘要。语料前 300 句在缓存 100% 时应得到 `24ca8ec5e807ec1e`，1 万键在 iOS 配置下应得到 `87b8ed8b46c2e479`，可以用来确认引擎改动有没有改变候选。这两个摘要是不加载模型时的：比较时加 `--option char_lm=0`。

带模型回放要让资源目录里有 `char_lm/`，并用 `--wait-model 秒数` 等模型就绪后再开始。要和键盘一样延后用模型，再加 `--option char_lm_deferred=1 --poll 1`。加 `--pace-us` 时，下一个键在上一个结果出来后隔这么久按下，延迟从按下时算起。例如：

```bash
./build/macos/replay --dictionary ../macos/build/dictionaries/dict_sc.db --resources build/res \
  --data /tmp/cassotis-data --corpus bench/corpus.tsv --wait-model 120 --output /tmp/coreml.json
```

## 真机测量

真机测量前，在「设置 → 通用 → 键盘 → 键盘 → 添加新键盘」中启用要测量的「言泉」或「言泉测试」。回放命令和报告经由宿主的输入框传递，普通测量可在关闭完全访问时运行。脚本默认选择第一台通过数据线连接的 iPhone，可用 `CASSOTIS_DEVICE` 指定设备。

```bash
./scripts/device_keyboard.sh uikit base-10k "keys=10000"
./scripts/device_keyboard.sh swiftui swiftui-10k "keys=10000"
CASSOTIS_TIMEOUT=2100 ./scripts/device_keyboard.sh swiftui soak-30min "keys=1000000 seconds=1800 pace=170000 loop=1 learning=1 context=1 every=1000"
CASSOTIS_TIMEOUT=720 ./scripts/device_keyboard.sh swiftui idle "mode=idle seconds=600"
./scripts/device_limit.sh swiftui limit 2      # 写满内存直到被系统终止
./scripts/device_selftest.sh selftest "keys=10000"   # 引擎跑在 App 进程里，不需要启用键盘
```

回放选项：`keys`、`seconds`、`pace`（微秒）、`every`、`context`、`learning`、`loop`、`ui`。内存策略选项：`cache`、`sqlite`、`mmap`、`ondemand`、`prewarm`。模型选项：

- `lm=0` 不加载字符模型。
- `defer=0` 让每个按键当场用模型排序。默认是延后：按键先返回只按词库排的候选，键盘空闲时再轮询，取回模型排好的候选。轮询还没结束时来了拼音字母或退格，就中断它；空格、回车、选候选则等它跑完。报告里的 `polls`、`polls_applied`、`polls_interrupted` 和 `poll_*_ms` 记录轮询的次数与耗时。
- `wait` 是回放前最多等模型就绪的秒数，默认 180；报告里的 `model_state`、`model_seconds` 记录结果。
- `det=1` 关掉引擎的时间预算。其他命令：`mode=whoami`、`mode=probe`、`mode=idle`、`mode=limit`、`mode=next`、`mode=exit`，以及 `mode=mltest`（直接用 Core ML 加载各长度函数，测加载时间、内存和单次推理时间；`units=ne|cpu|gpu|all`）。

`device_selftest.sh` 也接受 `mode=mltest`，以及 `mode=mlplan`（用 `MLComputePlan` 看算子派到哪个计算单元；`length` 指定函数）。它们在宿主 App 里跑，不需要先启用键盘。手机连了不止一台时，可用 `CASSOTIS_DEVICE` 指定设备标识。按型号筛选可设 `CASSOTIS_DEVICE_MODEL=iPhone16,1`，持续联想验收用这个值锁定 iPhone 15 Pro。

`mode=tabrows` 在宿主 App 里调用与日用键盘相同的 Core ML 续写入口。预热 3 次后，按固定顺序运行 530 个请求，记录返回文字、各字分数的 32 位值、每次调用时延、图数、转换行数，以及进程的 CPU 时间、能耗和内存。内存峰值包含本次进程加载模型的阶段。键盘扩展的占用和宿主上屏时延要用 `device_keyboard.sh` 另测。

从 `ios/` 构建时，在 `./scripts/build_engine.sh ios` 前设置 `CASSOTIS_LM_FULL_CONTINUATION_ROWS=1` 可取回全行转换，默认值 `0` 只转换续写需要的行。两版使用相同的其余构建选项、模型和词库。每次在同一台设备安装对应的签名包后采样，再比较两个 JSON。可按「基线、候选」顺序追加多对文件。

```bash
# 安装全行转换的签名包后运行
./scripts/device_selftest.sh full-rows "mode=tabrows"
# 换装末行转换的签名包后运行
./scripts/device_selftest.sh last-row "mode=tabrows"
python3 bench/lm/compare_tab_rows.py results/full-rows.json results/last-row.json
```

macOS 可用同一份探针和比较器。在仓库根目录，用 `macos/tools/bench/build_tab_rows.sh "$LIBDIR" "$RUNNER"` 将探针链接到要测的 Core ML 动态库目录，再运行 `"$RUNNER" "$MODEL_DIR" ios/bench/lm/tab_requests.tsv "$LABEL" > "$LABEL.json"`。`MODEL_DIR` 指向包含 `char_lm.mlmodelc` 的目录。将两版动态库放在独立目录，分别链接并保存两个探针。

模型在引擎打开后由后台线程加载，就绪前候选不使用模型。新装的模型第一次加载时，系统要为神经网络引擎编译，约 8 秒；之后每次进程启动约 0.2 秒。

## 按键测试

`mode=type` 让一串按键走和屏幕上点按相同的调用，最后报告输入框里的文字、剩下的拼音和候选、用户词库大小；加 `debug=1` 时还报告引擎排序用的上下文。模拟器用 `sim_keyboard.sh`，真机用 `device_keyboard.sh`：

```bash
./scripts/sim_keyboard.sh swiftui "label=context mode=type prefix=我们今天 keys=chifan debug=1"
./scripts/device_keyboard.sh swiftui type-check "mode=type keys=shuru#3#2 learning=0"
```

- `keys`：a–z、数字、`'` 和标点照原样输入；`_` 空格，`<` 退格，`~` 回车；`#N` 点列表里第 N 个候选（包括滚动读进来的），`+` 把候选列表滚到末尾，读入后面的页；`{tab}` 点补全行，上屏补全；`{en}`、`{zh}` 切换英文和拼音，`{reset}` 把拼音按第一个候选上屏，`{sym:X}` 是在数字或符号页点 X；`{left}` `{right}` 是光标键；`{set:N}` 是点设置里编号为 N 的项（见 `KeyboardSettings.swift`），导入短语是 `{set:400}`（读剪贴板），清空短语是 `{set:401}`。截图用：`{settings}` 打开设置，`{emoji}` 打开表情，`{close}` 关掉它们，`{page:numbers}`、`{page:symbols}` 换页，`{expand}` 展开候选。报告里有键盘视图的高度、当时的内存和峰值、补全行显示的补全，以及引擎当前的设置和自定义短语的条数；导入或清空过短语的，还有面板上显示的结果。设置和短语都存在用户词库里，`learning=0` 时改了也不会保存。
- `CASSOTIS_PASTEBOARD=文件`：两个脚本先把这个文件放进宿主 App 的 `Documents/`，宿主启动时把它的内容放进剪贴板，供 `{set:400}` 导入。`simctl pbcopy` 到不了 iOS 27 的模拟器，所以模拟器也这样做。真机上这会换掉手机剪贴板里原来的内容；导入要完全访问，模拟器要在它的设置里打开。
- `prefix`：先插入输入框的文字，当作之前打的内容（不能有空格）。
- `pace`：两键之间的毫秒数，默认 300，够模型的轮询跑完。
- `learning=0`：不打开用户词库。在自己的手机上测试时用它，免得测试内容被学进去。
- `taps=1`：每个字母当作一次按住 `hold` 毫秒（默认 80）的点按，按下时提前计算、抬起时显示；`spec=0` 关掉按下即算，用来对比。`{cancel:x}` 是按下 x 后被长按或滑动取消。报告给出字母从抬起到显示的时间（`release_ms`），以及模型轮询结果被采用和丢弃的次数。

正常打字时：

- **学习：** 用户词库是键盘扩展自己容器里的 `Library/Application Support/Cassotis/user_dict.db`，不需要 Full Access。每次上屏都直接写进 SQLite，扩展被系统结束也不会丢。两个键盘各有一份。测量回放默认不学习，`learning=1` 才打开。
  - 学过的用户词和用过的词库词，打全拼或缩写都排在候选最前面（`memeda`、`mmd` 都是 `么么哒`），点补全行接受的词、整句里打出的词也算用过。规则和 macOS 相同，见 `macos/CONFIGURATION.md`“用过的词排在最前面”。
- **自定义短语：** 用法和 macOS 相同（`macos/CONFIGURATION.md`“自定义短语”）：完整打出缩写，短语排在候选第一个，同时显示在补全行；空格、数字、点候选或点补全行都上屏原文；缩写本身是全拼的，也可以简写（`zhongguo` 用 `zg`、`zhg`）。跨设备自动同步开启时，Mac 的短语会同步到手机。也可以手动导入：
  - 在 Mac 的设置 → 自定义短语里导出，打开导出的文件全部拷贝（通用剪贴板把它带到手机上），再在键盘设置 → 自定义短语里点“从剪贴板导入短语”。读剪贴板要开完全访问，没开时面板里说怎么开，什么都不读。
  - 导入接在已有的后面；缩写和内容都相同的跳过，所以 Mac 上加了几条后整份再导入一次，只加新的。仅用剪贴板导入时，如需使列表与导出文件完全一致，可先清空再导入。
  - 和 macOS 导入文件一样整份检查：解析用的就是 macOS 的 `nc_parse_custom_phrases`（经嵌入接口 `cassotis_core_parse_phrases`），有一条不对、超过 1024 条或超过 16 MB 就一条也不导入，面板里说是第几条、哪里不对。
  - 短语和引擎设置一起存在用户词库里，重开键盘、清除学习记录后都还在。面板里显示条数，可以清空。
- **上下文：** 开始一段新输入前，键盘把光标前最多 1024 个 UTF-16 单位交给引擎，和 macOS 相同；输入框不提供时告诉引擎“没有上下文”，不沿用上一个输入框的。
- **标点和数字：** 标点按引擎的中文标点规则输出；光标前是数字时，句号保持为“.”。拼音还没上屏时按数字，先按第一个候选上屏，再输入数字：屏幕上的数字不用来选候选，只有用拼音转数字这类要读数字的模式除外。
- **中英文：** 设置里的“英文输入”在拼音和英文之间切换，空格键右下角显示“拼”或“英”；也可以用地球键换到系统的英文键盘。引擎不保存这个模式（macOS 由前端按应用记住），键盘自己记住上次的；测量回放总是从拼音开始。引擎不处理的按键（英文模式下的字母、空格等）由键盘直接输入，有拼音时先上屏。
- **界面：** 照 iOS 27 自带“简体拼音”键盘的样子，只放打字需要的东西：最上面一行补全，下面一条候选栏，再下面四行键（字母三行，最下一行是 `123`、表情、空格、换行）。颜色、键的尺寸和间距从系统键盘的截图量出来（键 33.5 × 43 pt，间隔 6 pt，行距 54 pt），宽度随屏幕缩放。数字和符号各一页。按下字母时弹出放大的字母，功能键按下变色。
- **声音和震动：** 每次按键都播放系统的键盘点击声（`playInputClick`，跟随系统设置里的键盘声音开关）。第三方键盘要有“完全访问”才能震动，所以开了完全访问才有轻微的按键震动。
- **手势：** 手指可以滑到别的字母上再抬起，以抬起时所在的键为准。长按空格进入触控板，左右拖动移动光标。按住退格连续删除，一段时间后加快。长按 `123` 打开设置。点 ⇧ 输入一个大写字母，连点两下锁定大写。
- **按下即算：** 手指按下拼音小写字母时就把它交给引擎，抬起时直接显示算好的结果；手指滑到别的键上，就用退格把原来的字母从引擎里撤回，它从没显示过。标点、空格等可能上屏的键仍等抬起。提前算的字母可能领先于屏幕，所以模型的轮询结果只有在查询串与屏幕上的一致时才采用。退格也排进引擎队列，保证落在之前的按键之后。
- **表情：** 第三方键盘调不出系统的表情键盘，所以做了一个简单的：按类别横向滚动，最近用过的排在最前。面板打开时才建，关掉就释放，每次打开都从“常用”开始：第一屏的彩色表情就有约 6 MB 位图，隐藏着也一样要画。设置面板也是用时才建。
- **设置：** 长按 `123` 打开：全角、中文标点、大写字母开始英文、英文输入及中文持续联想开关；输入方案（全拼和六种双拼）；模糊拼音逐条勾选，勾了任何一条就打开；自定义短语（从剪贴板导入、条数、清空）；清除学习记录和清空短语都要再点一次确认。长按面板也提供本机的 iCloud 自动同步开关和状态。主 App 可读写共享的同步开关。引擎把设置存在用户词库里，清除学习记录不会清掉它们；中英模式由键盘自己记住。iOS 版只做简体中文，不提供繁體。
- **换输入框和收起键盘：** 键盘显示时每 0.2 秒检查一次当前输入框，换了输入框就丢掉旧的拼音，不会打进新的输入框。键盘收起或换到别的键盘之前，先把拼音按第一个候选上屏，与 macOS 失去焦点时相同。
- **一键补全：** macOS 候选窗下面那一行 Tab 补全，在 iOS 上放在候选栏上方单独一行：更长的词、整句后面的续写、古诗的下一句，每次一个，点一下上屏。整句续写可能很长，放进候选栏会把别的候选挤出去，所以单独一行，键盘因此高 30 pt（横屏 24 pt）。引擎猜出来的部分用蓝色，只是把已打的词连起来时用普通颜色，和 macOS 相同。没在打字时这一行空着。点补全行时，键盘把引擎设置里的补全键（Tab 或 `）发给引擎，和在 macOS 上按这个键一样。
  - 模型在后台给补全重新排序、续写长句（`char_lm_async`，键盘默认打开，回放用 `async=0` 关掉）。结果靠轮询取回：键盘每 30 ms 问一次，最多 3 秒，与 macOS 的定时器相同；手指按着字母时不问。只有补全变了时不重画候选栏，正在滚动的列表不会跳回开头。
  - 延后排序下，这些后台任务由轮询在模型重排、整理好显示的那一页之后才排，与按键里排序时相同（详见 REPORT-MODEL.md 第 5 节）。
- **候选：** 打字时候选栏横向滚动，右边的箭头把候选展开成网格，盖住按键。两处是同一个能一直往下滚的列表。快滚到末尾时，键盘趁引擎空闲读取后面的页（`imt_candidate_pages`，只读），所以按空格仍上屏第一个，延后的模型排序也照常生效。点选后续页的字时，引擎核对按下时显示的词条，找到它在当前列表中的位置后直接选中。

## 目录

| 路径 | 内容 |
|---|---|
| `app/Host/` | 宿主 App：发命令、收报告、切换键盘、App 进程内自测 |
| `app/Keyboard/` | UIKit 最小键盘，两个键盘共用的命令通道和引擎线程，也放词库 |
| `app/KeyboardSwiftUI/` | 日常用的键盘“言泉”：照系统简体拼音键盘做的界面（目录名沿用旧名，保住已添加的键盘和学习记录） |
| `client/` | macOS 版的 `EngineClient`，传输层从 socket 换成函数调用 |
| `bench/` | 回放语料与代码、内存和延迟统计，Mac 与真机共用 |
| `scripts/` | 工具链、引擎、App、模拟器、真机测量脚本 |
| `results/` | 第 0 阶段的原始测量数据 |
| `toolchain/`、`build/` | 生成物，不入库 |

键盘界面不再用 fcitx5-ios 的面板（2026-11-08 起）。读取文档标识、轮询输入框等几处做法参照了 fcitx5-ios，它和本项目都是 GPL-3.0。
