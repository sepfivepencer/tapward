# tapward

An activity recorder for computer-use AI agents on macOS: it records what each agent clicks,
types and changes, so you can review it later and undo what can be undone.

Status: early research. The first experiment is in [`spike/`](spike/README.md): a listen-only
program that checks whether macOS lets us tell an agent's input apart from yours.

The first version of the app is in [`app/`](app/README.md): one window that shows what every agent on
your Mac did (Claude Code, Codex, ChatGPT/Skydive, freefall...), from their own logs, the keyboard and
mouse events they send, and the changes they make on screen.
