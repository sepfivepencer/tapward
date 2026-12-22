# tapward spike：分清「谁」在点鼠标、打字

> **实验已经跑过（2026-12-21，macOS 27.3），结果见[实验结果](#实验结果)。** 简单说：
> 键鼠事件能认出是哪个进程发的，发送方伪造不了；但很多 agent 打字走辅助功能，根本不产生键鼠事件。

## 这个 spike 要回答什么问题

tapward 想当 Mac 上 AI agent 的「行车记录仪」。最关键的问题是：

1. **键鼠事件能不能分出来源？** 每个键盘/鼠标事件里有一个「发送进程」字段
   (`kCGEventSourceUnixProcessID`)。真人敲键盘和 agent 模拟的事件，这个字段是不是不一样？
2. **后台 agent 看得见吗？** 很多 agent 不走全局键鼠，而是把事件直接发给某个 App
   (`CGEventPostToPid`)，或者用辅助功能 (Accessibility, 辅助功能接口) 直接改界面。
   全局的 event tap (事件监听点) 能看到这些吗？
3. **看不见的时候，靠「界面变化 + 当时有没有人碰键鼠」能猜对多少？**

苹果没有官方保证的办法，所以只能实测。

## 程序做什么

`tapward-spike` 是一个命令行小程序，有三个功能：

| 命令 | 作用 |
|---|---|
| `check` | 看看终端有没有拿到需要的权限 |
| `watch` | **只听不改**。打印每个键鼠事件的来源进程；同时监听一个 App 的界面变化，并猜是谁造成的 |
| `post type` / `post ax-insert` | 一个**假 agent**，用来做对照实验：用不同方式打字，看 `watch` 能不能认出来 |

`watch` 用的是 listen-only event tap (只监听的事件钩子)：它不会拦截、修改或延迟任何事件。

## 编译

需要 Xcode 或 Command Line Tools（终端里能运行 `swift --version` 就行）。

```bash
git clone https://github.com/sepfivepencer/tapward
cd tapward
git checkout claude/spike-event-tap
cd spike
swift build -c release
./.build/release/tapward-spike help
```

可选：在仓库根目录运行 `./scripts/test.sh`，跑纯逻辑部分的单元测试（参数解析、来源判断、汇总表）。用的是 Swift Testing，只装 Command Line Tools 就能跑。

## 权限

macOS 把权限给的是**启动程序的终端 App**（Terminal、iTerm、Ghostty、VS Code 等），不是这个程序本身。

在「系统设置 → 隐私与安全性」里给你的终端打开：

- **输入监控 (Input Monitoring)**：event tap 需要，否则看不到键盘事件。
- **辅助功能 (Accessibility)**：监听界面变化、以及假 agent 发事件需要。

改完之后**完全退出终端再打开**，权限才生效。然后运行：

```bash
./.build/release/tapward-spike check
```

测试做完后，如果不想留着，可以在同一个地方把这两个权限关掉。

## 怎么看输出

一行键鼠事件大概长这样：

```
11:02:03.123 [session] keyDown   SYNTHETIC  src=tapward-spike(4321) < zsh(4100) < Terminal(400)  state=hid  target=TextEdit(700)  front=TextEdit  key=0  user_data=0x74617077
```

- `[session]`：哪个监听点看到的（`hid` 最靠近硬件，`session` 是大多数 App 的入口，`annotated` 是窗口服务器已经决定发给谁之后）。
- `HARDWARE / SYNTHETIC / UNKNOWN`：程序的**猜测**（真硬件 / 程序模拟 / 不知道）。规则见下面「判断规则」。
- `src=`：发送进程，以及它的父进程链（agent 常常从 helper 子进程发事件）。
- `state=`：事件来源状态 (event source state)。`hid` = 硬件状态，`combined` = 合并会话状态，`private(n)` = 私有来源。
- `target=`：事件要发给的进程。
- `user_data=`：发送方可以自己写的标记。假 agent 会写 `0x74617077`（"tapw"）。

一行界面变化大概长这样：

```
11:02:03.140 [ax] AXValueChanged  AXTextArea value="hello"   hw=4.1s syn=17ms(tapward-spike)  -> agent:tapward-spike (likely)
```

- `hw=` / `syn=`：离上一次「硬件输入」/「模拟输入」过了多久。
- `->` 后面是猜测：`you`（你）、`agent:名字`、`no-input`（这一刻没看到任何输入，可能是辅助功能操作、直接发给 App 的事件、或 App 自己在更新），以及把握程度 `likely` / `unsure` / `unknown`。

按 **Ctrl-C** 停止，会打印一张汇总表：每个来源进程在每个监听点被看到多少次，以及界面变化各被猜成谁多少次。

想存下来以后看：

```bash
./.build/release/tapward-spike watch --app TextEdit --tap all | tee spike-run1.log
./.build/release/tapward-spike watch --app TextEdit --tap all --json > spike-run1.jsonl
```

（这两种文件名已经在 `.gitignore` 里，不会被误提交。）

### 判断规则（需要你用测试 1 来校准）

- 发送进程 pid > 0：如果名字在 `--hardware-names` 里（默认只有 `WindowServer`）→ 硬件，否则 → 模拟。
- 发送进程 pid = 0 且 state = hid → 硬件。
- 其他 → 不知道。

**如果测试 1 里你自己打字被标成 SYNTHETIC**，记下 `src=` 显示的名字，下次加上
`--hardware-names WindowServer,那个名字`。

注意：`state=hid` **不能**证明是真硬件，因为很多 agent 也用 hid 状态来发事件。

## 测试计划

准备：打开 **TextEdit**，新建一个空白文档。开两个终端窗口：

- 终端 A：`./.build/release/tapward-spike watch --app TextEdit --tap all`
- 终端 B：用来跑假 agent

每做完一个情况，在终端 A 按 Ctrl-C 看汇总，把结果填进下面的表，再重新开始 watch。

| # | 情况 | 怎么做 | 想知道什么 |
|---|---|---|---|
| 1 | **你自己** | 在 TextEdit 里打几个字、点几下 | 真硬件事件长什么样（基准） |
| 2 | 假 agent，全局 hid | B：`tapward-spike post type --text hello`，3 秒内点回 TextEdit | 最常见的模拟方式能不能认出来 |
| 3 | 假 agent，私有来源 + session | B：`post type --text hello --private-source --level session` | state 和监听点会不会不同 |
| 4 | 假 agent，**直接发给 App** | B：`post type --text hello --to-app TextEdit`（不用点回去） | **关键**：全局 tap 还能不能看到？哪个监听点看到？ |
| 5 | 假 agent，**伪造 pid** | B：`post type --text hello --spoof-pid 0` | 发送方能不能把自己伪装成硬件？ |
| 6 | 辅助功能操作 | 先在 TextEdit 里点一下光标位置，B：`post ax-insert --app TextEdit --text hello` | 完全没有键盘事件时，猜测是不是 `no-input` |
| 7 | AppleScript | B：`osascript -e 'tell application "System Events" to keystroke "hi"'`，3 秒前先点回 TextEdit（可在前面加 `sleep 3;`） | 来源显示成 System Events 还是 osascript？ |
| 8 | **Claude 电脑操作，前台** | 让 Claude（Claude Duet 的 Mac 电脑操作，接管整个屏幕的模式）在 TextEdit 里输入 hello | 真实 agent 的来源进程是谁 |
| 9 | **Claude 电脑操作，后台** | 让 Claude 用「只操作一个 App、不动你鼠标」的模式在 TextEdit 里输入 hello | **关键**：后台 agent 能不能被看到 |
| 10 | 你的原型 | 用你自己的 Mac agent 原型做一次打字/点击 | 你自己的代码走哪条路 |
| 11 | 其他 agent（可选） | 如果装了 Skydive 之类的，同样测一次 | |

第 5 项的输出里会多一行 `Tried to forge the source pid`，看 watch 里 `src=` 显示的是 0 还是真实 pid。

### 实验结果

macOS 27.3，Apple 芯片，目标 App 是 TextEdit。用一个单独的探针同时在四个位置监听：三个全局监听点，加上只盯 TextEdit 的
`CGEventTapCreateForPid`。后两个每次看到的都一样，所以不列后者。每种方式只跑了一两次。

| # | 操作方式 | hid | session | annotated | 发送进程 | state | 界面变化 |
|---|---|---|---|---|---|---|---|
| 1 | 你自己（只测了点击和滚动，没测打字） | 有 | 有 | 有 | 0 | hid | 有 |
| 2 | 全局 hid | 有 | 有 | 有 | 真实进程 | hid | 有 |
| 3 | 私有来源，session 层 | — | 有 | 有 | 真实进程 | private | 有 |
| 4 | 直接发给 App，前台和后台都测了 | — | — | **有** | 真实进程 | hid | 有 |
| 5 | 伪造 pid 为 0 | 有 | 有 | 有 | **仍是真实进程** | hid | 有 |
| 6 | 辅助功能改文字，前台和后台都测了 | — | — | — | — | — | **只有这个** |
| 7 | AppleScript | — | 有 | 有 | System Events，不是 osascript | combined | 有 |
| 8 | Claude 电脑操作，接管屏幕 | 没测 | | | | | |
| 9 | Claude 电脑操作，后台：打字 | — | — | — | — | — | **只有这个** |
| 9 | Claude 电脑操作，后台：方向键 | — | — | **有** | `app-cu-helper`，父进程是 Claude | hid | 有 |
| 10 | Freefall 原型的打字代码 | 有 | 有 | 有 | 真实进程 | hid | 有 |
| 11 | Skydive | 没测 | | | | | |

**得到的结论**

- **监听 annotated 就够了。** 直接发给某个 App 的事件只在这里出现，不需要另外盯住每个 App。
- **发送进程可信。** 自己写进去的 pid 会被系统改回真实的。
- **AppleScript 会藏起真正的发起者**，只看得到 System Events。
- **辅助功能操作没有任何键鼠事件。** Claude 的后台打字就是这样，只能靠 agent 自己的日志来认。
- **"最近谁动过键鼠"会冤枉人。** 辅助功能改文字的那一刻，用户正好在滚动，就被判成了用户。滚动和发给别的 App 的输入，都不该算作文字变化的原因。
- **日志的时间不等于动手的时间。** Claude 一次写下好几步再逐个执行，有一步晚了 7.9 秒。要从"开始调用"一直算到"返回结果"。

`app/` 已经按这些结论改好。spike 的 `watch` 还是老规则：用 `--tap all` 时它只拿第一个监听点来猜，所以请用 `--tap annotated`。

### 怎么读结果

- 如果 **8、9、10 的 src 都能指到对应 agent 的进程**：attribution (归因) 可以靠 event tap 做，tapward 的价值很高。
- 如果 **4 和 9 在所有监听点都看不到**：后台 agent 只能靠「界面变化 + 当时没有硬件输入」来猜，记录里要标「可能」。
- 如果 **5 能伪造成功**：pid 字段只能防「不小心」，不能防「故意伪装」，产品描述里要说清楚。

## 其他选项

```
watch --pid 700            按 pid 选 App
watch --no-tap --app X     只看界面变化
watch --moves              也打印鼠标移动和拖动（很多）
watch --keys               打印实际字符（默认不打印，因为这等于键盘记录）
watch --enhanced           让 Electron / Chrome 类 App 打开完整的辅助功能树
watch --all-notes          也监听很吵的界面通知（布局、创建、移动……）
watch --window 800         把「最近输入」的时间窗口改成 800ms（默认 500）
```

## 已知限制

- `hid` 监听点在有些系统版本上可能创建失败，程序会打印提示，其他监听点照常工作。
- 界面变化只监听一个 App，而且是注册在 App 根元素上；有些 App 不发某些通知，启动时会列出来。
- App 自己的更新（比如时钟、动画）也会产生界面变化，会被猜成 `no-input` 或误归到最近的输入上。
- 密码框 (`AXSecureTextField`) 的内容永远不读。

## 代码结构

```
spike/
  Package.swift
  Sources/SpikeCore/        纯逻辑：参数解析、来源判断、归因猜测、汇总表（可单元测试）
  Sources/tapward-spike/    macOS 部分：EventTapper（event tap）、AXWatch（界面监听）、
                            Watcher（把两者合起来）、Poster（假 agent）、ProcessNames（pid → 名字）
  Tests/SpikeCoreTests/
```
