# Herdr Rovo Dev Detector

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](./LICENSE)
[![Platform: macOS | Linux](https://img.shields.io/badge/platform-macOS%20%7C%20Linux-blue.svg)](#requirements)
[![Conventional Commits](https://img.shields.io/badge/Conventional%20Commits-1.0.0-informational.svg)](https://www.conventionalcommits.org)

A [Herdr](https://herdr.dev) plugin that detects [Rovo CLI and Rovo Dev CLI](https://www.atlassian.com/software/rovo) sessions and reports them as Herdr agents, so a running `rovo` (or legacy `acli rovodev run`) pane shows up in Herdr's sidebar `agents` list with a live status dot, just like Codex, Cursor Agent, and Claude Code.

Both CLIs are supported: the new **Rovo CLI** (`rovo`, state in `~/.rovo`) and the legacy **Rovo Dev CLI** (`acli rovodev run`, state in `~/.rovodev`).

The new **Herdr desktop app** (`herdr-app` + `hc`) is supported through a
standalone OSC 7501 bridge for the current `rovo` CLI. The existing Herdr TUI
plugin, install commands, and legacy CLI support remain unchanged.

## Why

Herdr can track terminal AI-agent sessions and show their live state (working, blocked, idle) in a single dashboard, but it has no built-in Rovo integration, so Rovo panes are invisible to the `agents` list. This plugin closes that gap: it spots panes running the Rovo CLI or Rovo Dev CLI, infers what the session is doing, and reports it back to Herdr, entirely through Herdr's public plugin and CLI APIs.

## What it does

This plugin uses Herdr's `pane report-agent` API to surface Rovo CLI and Rovo Dev CLI sessions.

It has two reporting paths, and **hooks always take priority** over scanning
once they are active for a pane:

1. **Rovo event hooks** for lifecycle state changes such as prompt submitted,
   tool permission requested, tool started, run completed, and session ended.
   These carry structured, semantic event names straight from Rovo's own
   lifecycle, so they are immune to any future wording/UI changes in the CLI.
   Rovo's config only ever records the path to a small, stable **launcher**
   script (`bin/rovo-herdr-hook-launcher`, installed to
   `~/.rovo/hooks/herdr-managed/rovo-herdr-hook`), never a path into the
   plugin's own install directory. The plugin's own directory is not a stable
   thing to reference: a fresh install briefly lives in an ephemeral temp
   checkout before Herdr relocates it, and it gets a new content hash on every
   upgrade after that. The launcher absorbs all of that churn by resolving the
   plugin's *current* location itself, at fire-time, through Herdr's public
   `plugin list` API, so the command recorded in Rovo's config never goes
   stale.

   Completion is reported synchronously from `on_complete`. An earlier
   implementation delegated this to a detached settling process, but Rovo's
   hook runner terminated that child before it could report, leaving sessions
   permanently marked `working`. Synchronous reporting makes completion
   delivery reliable; nanosecond event sequences prevent an older lifecycle
   report from overwriting a newer one.
2. **Pane scanning** as a fallback that only applies to panes with **no active
   hook pipeline yet** - e.g. already-running panes from before hooks were
   installed, or sessions where hooks are not (yet) firing for some other
   reason. It never re-derives or overwrites the state of a pane that hooks
   are already reporting for, so the two paths cannot fight over the same
   pane's status.

On each scan it:

1. Lists panes and inspects the foreground process of each one.
2. Detects Rovo when the foreground command is `rovo` (new Rovo CLI) or `acli rovodev run` / `atlassian_cli_rovodev run` (legacy Rovo Dev CLI). Non-interactive `serve` sessions (e.g. the IDE-embedded `atlassian_cli_rovodev serve`) are ignored.
3. If the pane already has an active hook pipeline (it has received at least
   one hook event and has not since had a clean `on_session_end`), skips
   straight to step 5 without touching its state - hooks are trusted as-is.
4. Otherwise, reads recent pane output and classifies the session state.
5. Reports/keeps the pane as the `rovo-dev` agent with that state.
6. Resets any previously-detected pane to `idle` once Rovo is gone (e.g. it
   exited), and forgets its hook-active marker so a later, unrelated session
   reusing the same pane id has to re-earn hook trust from its own first
   event.

### State classification

State is inferred from Rovo's visible output (best-effort heuristics):

| State     | Trigger examples                                                                                  |
|-----------|----------------------------------------------------------------------------------------------------|
| `working` | "Rovo is thinking" / "Rovo Dev is thinking", an active tool-call line, "Enter to queue, Ctrl+Enter to steer", "Esc to interrupt" |
| `blocked` | `[y/n]` prompts, "Do you want to...", "Waiting for input", approvals                               |
| `idle`    | interactive prompt present (`? for shortcuts`, `agent mode:`) and quiet                             |
| `unknown` | nothing recognizable                                                                                |

Note: the footer `? for shortcuts.` is shown by the Rovo CLI at all times, whether
or not a run is in flight, so the `working`/`blocked` checks are evaluated first
and take priority over the `idle` check.

Only a small slice near the *bottom* of the fetched output is pattern-matched,
not all of it - a pane's scrollback can still contain a stale "Rovo is
thinking" or tool-call line from an earlier, already-finished turn, and
matching against that would outvote a current, genuinely idle prompt. This only
applies to the scan fallback; lifecycle hooks provide authoritative state for
hooked panes.

The current Rovo `agent mode:` (e.g. `plan`) is reported as the agent's custom status.

### Semantic session titles

The plugin reads Rovo's generated or manually assigned title from the session's
`metadata.json` and publishes it as both Herdr's visible agent name and the
`session_title` sidebar token. It checks both current (`~/.rovo/sessions`) and
legacy (`~/.rovodev/sessions`) storage locations.

Title metadata uses the dedicated source `plugin:rovo-dev:title`, separate from
the lifecycle source `plugin:rovo-dev`. This prevents later state reports from
clearing the title. Titles are refreshed on every Rovo lifecycle hook, so a
generated or manually changed title is picked up by the next prompt, tool,
completion, error, or session event. When no title exists yet, the visible name
falls back to `Rovo Dev`.

The plugin deliberately does **not** rename Herdr tabs. Tab labels belong to the
user and remain available as a separate field in the agents view; the semantic
session title only controls the displayed agent name/token.

Pending interactive questions remain blocked until answered. Errors, session
termination, and replacement sessions discard the pending wait; scanner-detected
process exits also clear it.

## Herdr desktop

Desktop support is separate from the TUI plugin manager. It uses Rovo hooks to
send OSC 7501 status directly to the session's terminal; no custom sidebar mod
or TUI `herdr` binary is required.

### Setup

Install `rovo`, `jq`, and **Mike Farah `yq` v4** first (on macOS:
`brew install jq yq`). Run `rovo` once so `~/.rovo/config.yml` exists, then
from a checkout of this repository:

```sh
bash bin/install-desktop
```

This installs standalone scripts under `~/.rovo/hooks/herdr-managed-desktop/`,
adds eight lifecycle hooks, and registers **Rovo** in the desktop launch menu
through `~/.config/herdr-app/programs.json`. Restart existing Rovo sessions
after installation. No running desktop/core is needed during setup.

Launch **Rovo from the desktop menu**, or run the installed wrapper in a
desktop terminal:

```sh
~/.rovo/hooks/herdr-managed-desktop/rovo-herdr-desktop
# All arguments are passed through unchanged:
~/.rovo/hooks/herdr-managed-desktop/rovo-herdr-desktop --restore SESSION_ID
```

The wrapper is required for desktop status. It captures the controlling
terminal before Rovo starts, so hook output still reaches `hc` when Rovo
captures hook stdout. Typing plain `rovo` does not opt into desktop reporting.
Hooks outside a wrapper-launched session do nothing on the desktop path.

Desktop reports prompt/tool activity as `working`, permission requests as
`blocked`, completion as `done`, and errors as `error`. Session end and wrapper
exit clear the status so the remaining shell does not retain a Rovo badge.
Normal terminal Ctrl+C and exit codes are preserved.

### Configuration and removal

- Config selection: `ROVO_DEV_CONFIG_FILE`, then `ROVO_USER_DIR/config.yml`,
  then `~/.rovo/config.yml`. Desktop does not fall back to legacy `~/.rovodev`.
  The installed launcher saves the selected absolute path in its sibling
  `rovo-desktop-config.json` and exports it as `ROVO_DEV_CONFIG_FILE` on every
  launch, even when the desktop has a different environment. Rerun installation
  with the desired overrides to change this selection. A malformed saved config
  fails explicitly rather than silently using Rovo's default.
- App config: `HERDR_APP_HOME`, otherwise
  `${XDG_CONFIG_HOME:-$HOME/.config}/herdr-app`.
- Install/update: rerun `bash bin/install-desktop`. It preserves unrelated
  Rovo hooks and program entries, plus custom Rovo display fields. An existing
  conflicting `programs.rovo-dev.run` is rejected rather than overwritten.
- Config rewrites create adjacent timestamped backups. YAML formatting and
  comments are normalized; semantic fields are retained.
- Remove desktop support with `bash bin/uninstall-desktop` from the checkout,
  using the same config/app-home overrides used to install. It preserves TUI
  hooks, unrelated files, and all program display fields (including `name` and
  `match` values equal to installation defaults). Only the owned `run` command
  is removed from `programs.json`; retained display-only entries do not appear
  as launchable agents.

Existing TUI installations need no migration. Desktop and TUI hooks coexist;
the explicit desktop launcher prevents desktop events from being reported to
a TUI pane, even when an old pane environment is inherited.

Desktop supports macOS and Linux. Install the bridge on each machine where
Rovo runs, including SSH hosts. Without a controlling terminal the wrapper
warns and runs Rovo without desktop status. Native Windows is not supported.

## Install

Herdr has no package registry. Plugins are distributed as Git repos and
referenced either by local path or by `owner/repo`.

### From GitHub (shareable)

```sh
herdr plugin install usrivastava92/herdr-rovo-dev              # latest default branch
herdr plugin install usrivastava92/herdr-rovo-dev --ref v1.0.0 # pin a tag/branch/commit
herdr plugin uninstall rovo-dev.detector
```

On install Herdr clones the repo, validates `herdr-plugin.toml`, and runs the
`[[build]]` steps:

1. `bin/check-deps` - a preflight that verifies `bash`, `jq`, `grep`, `sed`,
   and `python3` are on `PATH`. Herdr ships no bundled runtime and executes
   plugin commands directly on the host, so a missing tool fails the
   **install** with a clear message and install hint instead of failing
   mysteriously on the first scan.
2. `chmod +x` on the scripts, since Git does not always preserve the exec bit.
3. `bin/install-rovo-hooks --auto` - best-effort automatic hook install, so
   status updates are instant and event-driven out of the box without a
   separate manual step. This step is **not** allowed to fail the install:
   `yq` is an optional dependency (unlike the required tools above), and the
   Rovo config may not exist yet if Rovo hasn't been run once on this
   machine, so if either prerequisite is missing it skips quietly instead of
   erroring. Run the `install-hooks` action manually any time afterwards
   (e.g. once `yq` is installed, or after running Rovo for the first time) to
   pick up hooks retroactively - see [Usage](#usage).

The scanner also re-checks for `jq` at runtime as a second line of defense.

### Local (development / private use)

```sh
herdr plugin link /path/to/herdr-rovo-dev
herdr plugin list --plugin rovo-dev.detector --json
herdr plugin unlink rovo-dev.detector
```

## Usage

The plugin rescans automatically on `pane.created`, `pane.focused`, `pane.moved`, `pane.exited`, and `tab.created`.
You can also trigger a scan manually:

```sh
herdr plugin action invoke scan --plugin rovo-dev.detector
```

Rovo event hooks are installed automatically at plugin-install time (see
[Install](#install)) whenever `yq` and an existing Rovo config are already
present, so most users get instant, event-driven status updates with no extra
step. Any running Rovo sessions from *before* install still need a restart to
pick up the new hooks (Rovo reads its hook config once at startup), and
sessions started afterwards get them automatically.

If the automatic install was skipped (missing `yq`, or Rovo hadn't been run
yet), or you want to re-sync hooks after a config reset, (re)install them
manually any time:

```sh
herdr plugin action invoke install-hooks --plugin rovo-dev.detector
```

This updates the Rovo config and creates a timestamped backup next to it. It
preserves existing hook commands and only removes/replaces previous commands
that contain `rovo-herdr-hook`, so it is safe to run repeatedly.

The config is resolved in this order:

1. `ROVO_DEV_CONFIG_FILE` - an explicit full path to a `config.yml`.
2. `ROVO_USER_DIR` / `ROVODEV_USER_DIR` - an explicit state dir; uses its `config.yml`.
3. `~/.rovo/config.yml` (new Rovo CLI) if it exists.
4. `~/.rovodev/config.yml` (legacy Rovo Dev CLI) if it exists.
5. `~/.rovo/config.yml` as the default target when neither exists yet.

If you run both CLIs and want hooks in both, install once per config, e.g.:

```sh
ROVO_DEV_CONFIG_FILE=~/.rovo/config.yml    herdr plugin action invoke install-hooks --plugin rovo-dev.detector
ROVO_DEV_CONFIG_FILE=~/.rovodev/config.yml herdr plugin action invoke install-hooks --plugin rovo-dev.detector
```

To remove the bridge hooks:

```sh
herdr plugin action invoke uninstall-hooks --plugin rovo-dev.detector
```

This also removes the stable launcher copy that was placed next to the config
(e.g. `~/.rovo/hooks/herdr-managed/rovo-herdr-hook`), so uninstall leaves no
residue.

Then confirm:

```sh
herdr agent list
```

## Development loop

```sh
herdr plugin link .
herdr plugin action list --plugin rovo-dev.detector
herdr plugin action invoke scan --plugin rovo-dev.detector
herdr plugin log list --plugin rovo-dev.detector
herdr plugin unlink rovo-dev.detector
```

You can also run the scanner directly from a Herdr pane:

```sh
./bin/scan-rovo-panes
```

## Requirements

- Herdr >= 0.7.0
- macOS or Linux (Windows via WSL/Git Bash - anything with a POSIX shell)
- `bash`, `jq`, `grep`, `sed`, and `python3` on `PATH`

## Limitations and future work

- Detection is **event-driven** for panes without active hooks. Their state
  only refreshes when one of the subscribed lifecycle events fires (or on a
  manual scan), so a session that transitions from working to blocked without
  any pane event may show a stale state until the next event. Once a pane has
  an active hook pipeline, this does not apply - hooks push state changes
  immediately and scanning stops touching that pane's state entirely.
- Rovo hook changes are loaded when the CLI reads its config. Restart existing
  Rovo CLI / Rovo Dev CLI sessions after installing hooks so they pick up the
  new commands. Until restarted, such a session has no active hook pipeline
  yet and is covered by the scan fallback above.
- State classification is heuristic and based on Rovo's current TUI output.
  This only affects the scan fallback for panes without active hooks - it is
  never used to override an already-hooked pane's state. If Rovo's interface
  text changes, the patterns in `bin/herdr-lib.sh` (`classify_state`) may need
  updating for that fallback path.
- Rovo exposes no dedicated title-change hook. A title changed while the session
  is completely idle appears in Herdr on the next lifecycle event rather than
  immediately. The plugin avoids a permanent filesystem watcher for this edge
  case.

## Files

```
herdr-rovo-dev/
  herdr-plugin.toml   manifest: actions + event hooks
  bin/
    scan-rovo-panes   main scanner
    rovo-herdr-hook    Rovo event hook bridge
    rovo-herdr-hook-launcher  stable launcher copied into ~/.rovo/hooks/
    install-rovo-hooks installs bridge commands into Rovo config
    uninstall-rovo-hooks removes bridge commands from Rovo config
    herdr-lib.sh      shared helpers (detection, classification, reporting)
    check-deps        install-time dependency preflight
  LICENSE
  CONTRIBUTING.md
  README.md
```

## References

- Herdr plugins: https://herdr.dev/docs/plugins/
- Herdr CLI reference: https://herdr.dev/docs/cli-reference/
- Herdr socket API: https://herdr.dev/docs/socket-api/
- Rovo CLI / Rovo Dev CLI: https://www.atlassian.com/software/rovo

## Contributing

Contributions are welcome. See [CONTRIBUTING.md](./CONTRIBUTING.md) for the dev
loop, testing steps, and commit conventions (this project uses
[Conventional Commits](https://www.conventionalcommits.org)).

## License

[MIT](./LICENSE) © Utkarsh Srivastava

This is an independent, community-built plugin. "Rovo Dev" and "Herdr" are
trademarks of their respective owners; this project is not affiliated with or
endorsed by them.
