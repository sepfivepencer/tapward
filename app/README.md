# tapward 第一版：一个窗口看所有 agent

Claude Code、Codex、ChatGPT（含 Skydive）、freefall……不管哪个 agent 在你的 Mac 上做了什么，都汇总到这一个窗口里：谁做的、在哪个 App、做了什么、tapward 是怎么判断的，以及能不能撤回。

![tapward 主窗口（演示数据）](docs/window.png)

## 三层一起看

| 层 | 看什么 | 来源 |
|---|---|---|
| **日志层** | agent 自己说做了什么 | Claude Code、Codex、freefall、computerMCP 写在本机的日志 |
| **键鼠层** | 键盘鼠标事件是谁发的 | 只监听的事件钩子，看每个事件的"发送进程"字段；直接发给后台 App 的也看得到 |
| **界面层** | 屏幕上什么变了 | 辅助功能通知：前台 App，加上 agent 最近两分钟操作过的后台 App |

界面一变，tapward 按这个顺序判断是谁做的：

1. 变化前 0.6 秒内，**同一个 App** 收到过按键或点击：算发送它的人。程序模拟的算那个程序（能认出属于哪个 agent，连 helper 子进程也算），真实的算你；
2. 没有，但某个 **agent 的日志**写着当时正在操作这个 App：算那个 agent。直接用辅助功能操作的 agent 不产生任何键鼠事件，只能这样认。从"开始调用"算到"返回结果"；
3. 只有**较弱的线索**（滚动、发给别的 App 的输入、没写是哪个 App 的日志）：标"不确定"。如果是输入框里的文字变了，滚动和发给别的 App 的输入直接不算；
4. 都没有：标成**无人认领**。文字变了却无人认领的一定会显示；其他变化如果附近没有 agent 在活动，多半是 App 自己在更新，不显示在「全部」里。

这些规则是按[实验结果](../spike/README.md#实验结果)定的。

TextExpander、Raycast、Keyboard Maestro 这类你自己用的工具发出的模拟输入，算你，不算 agent。

## 读哪些日志

| agent | 位置 | 说明 |
|---|---|---|
| Claude Code | `~/.claude/projects/*/*.jsonl` | 每次工具调用和你发的指令；电脑操作和浏览器操作会标成界面动作 |
| Codex | `~/.codex/sessions/YYYY/MM/DD/*.jsonl` | 会话开始、每次工具调用、你发的指令 |
| freefall | `~/.freefall/runs/*.jsonl` | freefall 默认不写日志，要用 `--runs-dir ~/.freefall/runs` 启动 |
| computerMCP | `~/.local/state/computer-mcp/audit.jsonl` | 每次操作和它是否被允许 |

ChatGPT（含 Skydive）、Claude 桌面版、Cursor 会被认出"正在运行"，但这一版不读它们的日志，做了什么只能靠键鼠层和界面层来看：

- **Cursor** 有本地日志（`~/.cursor/projects/*/agent-transcripts/` 和 `~/.cursor/chats/`），还没接。
- **ChatGPT（含 Skydive）和 Claude 桌面版** 有没有能读的本地操作日志，还没查证。

## 隐私

- **不录屏、不截图、不调用任何 AI 模型**：记录全靠系统接口，不花 token。
- **不读你按了哪个键。** 键鼠层只记数量和发送进程。界面层只读元素类型和标题，从不读内容，密码框什么都不读。
- **agent 往屏幕上打的字只留指纹**（字数加一段加盐哈希），学自 computerMCP。freefall 的日志会记下整行命令，tapward 只显示坐标、元素编号、快捷键、App 名和网址域名，其余（包括写错的命令）都转成指纹。单个字符也算打字，不算快捷键。
- **终端命令、文件路径、搜索词和你发的指令会显示出来**，其中认得出的密钥、令牌、密码、卡号先打码。这些只在窗口里显示，tapward 不另存。
- **你自己的操作只在窗口里显示，不写进硬盘。** 写进硬盘的只有 agent 的动作和无人认领的界面变化，位置在 `~/Library/Application Support/tapward/timeline/`，按天一个文件，只有你能读。
- **记录被改动能查出来。** 每行带一个链式哈希，中间的行被改或被删，从那里起校验就会失败。旁边的 `.anchor` 文件记着行数和最后一行的哈希，所以末尾被删也能查出来。无窗口模式结束时会校验当天的文件。它防的是损坏和随手改动，防不住一个以你的身份运行、把记录和 `.anchor` 一起重写的程序。

## 构建和运行

需要 macOS 14 以上和 Command Line Tools（不需要 Xcode）。

```bash
cd app
./scripts/build-app.sh
open build/tapward.app
```

第一次打开时，窗口顶部会提示去「系统设置 → 隐私与安全性」给 tapward 打开「输入监控」和「辅助功能」。没开也能用，只是只看得到日志层。

> 这一版用的是临时签名（ad-hoc），每次重新构建后 macOS 可能要求重新授权。正式发布需要开发者证书签名和公证。

### 无窗口模式

```bash
.build/release/Tapward --headless --seconds 30            # 把时间线打印到终端
.build/release/Tapward --headless --selftest --no-store   # 自测：发一个不产生任何效果的带标记事件，看能否认出发送进程
.build/release/Tapward --snapshot window.png              # 用演示数据把窗口画成图片
```

其他选项：`--no-logs`、`--no-input`、`--no-ui`、`--history-hours H`、`--store DIR`、`--show-history N`。

### 测试

```bash
../scripts/test.sh
```

37 个测试，覆盖四种日志解析、打码、打字内容不外泄、风险规则、归因和记录的校验。`spike/` 的 15 个测试会一起跑。用的是 Swift Testing，只装 Command Line Tools 就能跑。

> 直接用 `swift test` 有时会报 `plugin for module 'TestingMacros' not found`：只装 Command Line Tools 时，它时不时漏传测试插件的路径。脚本会补上这个路径。

## 借鉴了谁

| 来源 | 借了什么 |
|---|---|
| [agent-sessions](https://github.com/jazzyalex/agent-sessions)（MIT） | Claude Code 和 Codex 日志的字段格式。它的解析器依赖太多内部类型，没有直接搬代码 |
| [computerMCP](https://github.com/agent360dev/computerMCP)（MIT） | 打的字只存加盐指纹；日志每行带链式哈希，另存末行标记 |
| [RawTrail](https://github.com/RawTrail/RawTrail)（MIT） | "agent 日志说的"和"系统实际看到的"并排对照；凭据文件要标红 |
| [screenpipe](https://github.com/screenpipe/screenpipe)（商业许可，只借思路） | 键鼠钩子的处理函数必须快，否则系统会关掉它，你的输入会被攒起来一起涌出 |
| Freefall 原型 | 界面监听在独立线程上跟着前台 App 走；高风险词（含中文） |
| `spike/` | 按发送进程判断硬件还是模拟；进程名和父进程链 |

## 已知限制

- **有一种情况完全看不到：** agent 没有可读的日志，又在后台用辅助功能改界面。它不产生键鼠事件，tapward 也不知道该去看哪个 App。
- **AppleScript 只能认到 System Events**，看不出是谁让它做的。
- **agent 一次写下好几步时，** 排队中的步骤也算"正在操作"。这期间同一个 App 里无人认领的变化，可能会错算给它。
- **启动时每个日志文件最多读最后 16 MB。**
- **Claude 桌面版聊天里的电脑操作**还没接；Claude Code 里的电脑操作能读到。
- **真实 agent 只验证过 Claude 的后台电脑操作**，而且只在 TextEdit 里试过。Skydive 还没测。
- **不要同时开两个 tapward 写同一份记录**（比如窗口版和无窗口模式一起跑），否则校验会报错。无窗口模式可以加 `--no-store`。
- **"撤销"还没做。** 第一版只记录、标红高风险动作。
