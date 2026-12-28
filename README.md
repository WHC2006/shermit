# shermit

A tiny pure-Bash coding agent for DeepSeek, plus `bashidown` — a pure-Bash port of
sashidown's ANSI Markdown renderer.

- Agent loop and tool-calling model mimic **[hermit](https://github.com/WHC2006/hermit)** (minimal `tool_calls` loop, step budget, `ask`/`auto`/`yolo` approvals, `.agent` sessions).
- Project layout, CLI/config conventions and styling follow **miaur**: entry script + `lib/*.sh`, `Key = Value` config, pacman-like stderr messages.

No compilation, no Python/Node. Only `bash` (plus `curl`, `jq` for the agent) is needed.

## Install

One line (user install to `~/.local`, no sudo):

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/WHC2006/shermit/main/install.sh) --user
```

From source:

```bash
git clone https://github.com/WHC2006/shermit.git
cd shermit
./install.sh          # system install to /usr/local (uses sudo), installs curl & jq via pacman if missing
./install.sh --user   # user install to ~/.local (no sudo)
./install.sh --user --uninstall
```

You can also run `./shermit` and `./bashidown` directly from a checkout without installing.

## bashidown: Bash ANSI Markdown renderer

`lib/markdown.sh` ports `render_ansi.c` (block scanning, GFM tables, HTML start
classification, CommonMark flanking rules, LaTeX blocks, color and plain themes) to
pure Bash with no per-fragment subshells.

```bash
bashidown README.md             # render file to terminal with colors
bashidown --plain README.md     # monochrome (attribute-only) theme
cat notes.md | bashidown        # render from stdin
source lib/markdown.sh
markdown_render_ansi '# Hi'     # or use markdown_render_ansi_plain
```

### Sashidown parity notes

ANSI codes for both themes match `ansi_style.c`, and standard Markdown renders
byte-identically to sashidown's `--format=ansi` / `ansi-plain` (verified in tests).
A few intentional cleanups differ from C quirks:

- ATX headings omit trailing closing `#` and trailing blanks (`## Title ##` -> `Title`).
- Line endings strip trailing `\r`; paragraph/list/blockquote text strips trailing whitespace.
- Links and images are parsed within the current line/cell rather than scanning across the whole document.

## shermit: DeepSeek agent

Export a DeepSeek API key first (from <https://platform.deepseek.com/api_keys>):

```bash
export DEEPSEEK_API_KEY=sk-...
shermit                        # interactive REPL (replies rendered with bashidown)
shermit -p 'explain this repo'  # one turn, raw Markdown answer on stdout (pipeable)
shermit find and fix the typo   # positional prompt words also run one turn
shermit -c -p 'and test it'     # continue last session in this workspace
shermit -A ask -p 'fix the build' # optional: confirm first (default yolo runs all automatically)
```

Useful flags (`shermit -h` for the full list):

| Flag | Meaning |
|---|---|
| `-p, --headless TEXT` | Run one prompt and print final text to stdout |
| `-m, --model NAME` | Model name (default `deepseek-flash`; `deepseek-chat` is retired upstream) |
| `-w, --workspace DIR` | Workspace root (default current directory) |
| `-A, --approval MODE` | `ask`, `auto` or `yolo` (default `yolo`) |
| `-y, --yolo` | Shortcut for `-A yolo` |
| `-c` / `-N` | Continue last session / start new session |
| `-n, --max-steps N` | Per-turn model step budget (default 30) |
| `-b, --api-base URL` | Default `https://api.deepseek.com/v1` |
| `--no-md` | Disable Markdown ANSI rendering in the REPL |

### Tools and approvals

Five built-in tools: `read_file`, `list_dir` (READ, never ask), `write_file`,
`edit_file` (WRITE), and `run_shell` (SHELL).

- `yolo` (default): approves and runs everything automatically without prompts. Only use in a workspace you trust.
- `auto`: file writes proceed (backed up for `/undo`); shell commands run
  without asking only when they are simple read-only whitelist commands (`ls`, `cat`,
  `grep`, `git status`, `git diff`, ...) with no shell metacharacters (`; & | > < ...`).
- `ask`: asks before every write and shell command.

Paths are confined to the workspace root, and `.agent/` is off-limits to file tools.
Sessions are stored as JSONL under `<workspace>/.agent/sessions/`.

### Slash commands in REPL

`/help`, `/clear` (`/new`), `/model [name]`, `/approval [mode]`, `/undo`, `/status`,
`/exit` (`/quit`, `/q`).

## Configuration

Optional config file: `~/.config/shermit/shermit.conf` (see
`config/shermit.conf.example`). Parsed line-by-line (`Key = Value`), never
sourced as shell code. Full-line `#` comments and whitespace-separated inline `#`
comments are supported (`ApiKey = abc#def` keeps the `#`; quotes also protect `#`).
Precedence: defaults < config file < environment variables < CLI flags.

Approval prompts always read stdin (so `< /dev/null` and pipes are respected and
never secretly read `/dev/tty`). Non-tty stdin times out after 5s by default; set
`SHERMIT_CONFIRM_TIMEOUT` to change or disable (0) that bound.

| Key | Default | Environment variable |
|---|---|---|
| `ApiKey` | empty | `DEEPSEEK_API_KEY` |
| `ApiBase` | `https://api.deepseek.com/v1` | `SHERMIT_API_BASE` |
| `Model` | `deepseek-flash` | `SHERMIT_MODEL` |
| `Approval` | `yolo` | `SHERMIT_APPROVAL` |
| `MaxSteps` | `30` | `SHERMIT_MAX_STEPS` |
| `Thinking` | `false` | — (config only) |
| `Markdown` | `true` | — (config only, or `--no-md`) |

Workspace `AGENTS.md` or `CLAUDE.md` (up to 16 KiB) is appended to the system prompt.

## Tests

```bash
bash tests/run.sh              # agent unit tests + full loop via fake curl (no API key needed)
bash tests/test_markdown.sh    # renderer assertions + optional C sashidown byte-diff
```

`tests/test_markdown.sh` cross-checks against the C `sashidown` binary when
`SASHIDOWN_ORACLE` (binary path) or `SASHIDOWN_SRC_DIR` (source checkout with `gcc`)
is available, and skips that extra check otherwise.

## Limitations

Demo project: non-streaming responses only, DeepSeek provider only, no sandboxing
(only approval rules and workspace path checks), no fullscreen TUI. Because responses
are non-streaming, nothing prints while the model generates its full reply; progress
is shown on stderr (`waiting for ...`, live elapsed timer on a tty, and total request
seconds once done). Per-request HTTP timeout defaults to 120s and can be changed with
`SHERMIT_TIMEOUT` (e.g. `export SHERMIT_TIMEOUT=240`). Non-streaming timeouts
fail immediately instead of retrying repeatedly; Ctrl-C cancels an in-flight request. Keep
`DEEPSEEK_API_KEY` exported in your shell startup file if non-interactive shells
cannot see it.

## Credits & License

- Agent loop inspired by hermit (MPL-2.0); CLI/config/install style modeled on miaur (MIT).
- `lib/markdown.sh` is a Bash port of sashidown's ANSI renderer (MIT, sashidown contributors).

MIT, see `LICENSE`.
