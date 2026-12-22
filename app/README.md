# tapward 第一版：一个窗口看所有 agent

Claude Code、Codex、ChatGPT（含 Skydive）、freefall……不管哪个 agent 在你的 Mac 上做了什么，都汇总到这一个窗口里：谁做的、在哪个 App、做了什么、tapward 是怎么判断的，以及能不能撤回。

![tapward 主窗口（演示数据）](docs/window.png)

## 三层一起看

| 层 | 看什么 | 来源 |
|---|---|---|
| **日志层** | agent 自己说做了什么 | Claude Code、Codex、freefall、computerMCP 写在本机的日志 |
| **键鼠层** | 键盘鼠标事件是谁发的 | 只监听的事件钩子，看每个事件的"发送进程"字段 |
| **界面层** | 屏幕上什么变了 | 辅助功能通知，跟着前台 App 走 |

界面一变，tapward 按这个顺序判断是谁做的：

1. 变化前 0.6 秒内有**程序模拟的键鼠输入**：算发送它的程序（能认出属于哪个 agent，连 helper 子进程也算）；
2. 有**真实的键鼠输入**：算你；
3. 没有键鼠输入，但某个 **agent 的日志**在前后几秒记了一次界面操作：算那个 agent（直接用辅助功能操作的 agent 不产生任何键鼠事件，只能这样认）；
4. 都没有：标成**无人认领**。如果附近也没有任何 agent 在活动，多半是 App 自己在更新，这类不显示在「全部」里。

TextExpander、Raycast、Keyboard Maestro 这类你自己用的工具发出的模拟输入，算你，不算 agent。

## 读哪些日志

| agent | 位置 | 说明 |
|---|---|---|
| Claude Code | `~/.claude/projects/*/*.jsonl` | 每次工具调用和你发的指令；电脑操作和浏览器操作会标成界面动作 |
| Codex | `~/.codex/sessions/YYYY/MM/DD/*.jsonl` | 会话开始、每次工具调用、你发的指令 |
| freefall | `~/.freefall/runs/*.jsonl` | freefall 默认不写日志，要用 `--runs-dir ~/.freefall/runs` 启动 |
| computerMCP | `~/.local/state/computer-mcp/audit.jsonl` | 每次操作和它是否被允许 |

ChatGPT（含 Skydive）、Claude 桌面版、Cursor 会被认出"正在运行"。它们没有可读的本地操作日志，所以它们做了什么要靠键鼠层和界面层来看。

## 隐私

- **不录屏、不截图、不调用任何 AI 模型**：记录全靠系统接口，不花 token。
- **不读你按了哪个键。** 键鼠层只记数量和发送进程。界面层只读元素类型和标题，从不读内容，密码框什么都不读。
- **agent 打的字只留指纹**（字数加一段加盐哈希），学自 computerMCP。命令和网址里的密钥、令牌、密码、卡号先打码再显示。
- **你自己的操作只在窗口里显示，不写进硬盘。** 写进硬盘的只有 agent 的动作和无人认领的界面变化，位置在 `~/Library/Application Support/tapward/timeline/`，按天一个文件，只有你能读。
- **每行带一个链式哈希。** 事后改动或删掉某一行，从那一行起校验就会失败（无窗口模式结束时会自动校验当天的文件）。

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
swift test
```

23 个测试，覆盖四种日志解析、打码、风险规则、归因和记录的链式哈希。用的是 Swift Testing，只装 Command Line Tools 就能跑。

## 借鉴了谁

| 来源 | 借了什么 |
|---|---|
| [agent-sessions](https://github.com/jazzyalex/agent-sessions)（MIT） | Claude Code 和 Codex 日志的字段格式。它的解析器依赖太多内部类型，没有直接搬代码 |
| [computerMCP](https://github.com/agent360dev/computerMCP)（MIT） | 打的字只存加盐指纹；日志每行带链式哈希 |
| [RawTrail](https://github.com/RawTrail/RawTrail)（MIT） | "agent 日志说的"和"系统实际看到的"并排对照；凭据文件要标红 |
| [screenpipe](https://github.com/screenpipe/screenpipe)（商业许可，只借思路） | 键鼠钩子的处理函数必须快，否则系统会关掉它，你的输入会被攒起来一起涌出 |
| Freefall 原型 | 界面监听在独立线程上跟着前台 App 走；高风险词（含中文） |
| `spike/` | 按发送进程判断硬件还是模拟；进程名和父进程链 |

## 已知限制

- **直接发给某个 App 的事件**，全局监听可能看不到，还要等 `spike/` 的实验结论，再决定要不要加"盯住某个 App"的监听点。
- **界面层只看前台 App。** 后台 App 里发生的变化看不到。
- **启动时每个日志文件最多读最后 16 MB。**
- **Claude 桌面版聊天里的电脑操作**目前读不到（找不到它的本地日志）；Claude Code 里的电脑操作能读到。
- **"撤销"还没做。** 第一版只记录、标红高风险动作。
