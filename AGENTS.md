# AGENTS.md

Guidance for AI coding agents (and humans) working in this repository.

## What this is

A personal fork of the **`ii` (illogical-impulse) Quickshell config** from
[end-4/dots-hyprland](https://github.com/end-4/dots-hyprland) (`dots/.config/quickshell/ii`), adapted for a
Hyprland setup without KDE dependencies. GPL-3.0.

- Pure QML/JavaScript, plus bash/Python helper scripts. **No build step, no test suite, no CI.**
- **Base:** upstream end-4 as of ~2025-12-23, plus two Ollama fixes, taken from branch
  `fix/qs-ai-ollama-persistence` of the fork `krappaU/ii-dots-hyprland`. Commit `7396d52` ("Init commit")
  imported that tree (with a few local tweaks); every later commit is fork-specific.
- Upstream has moved on since then. Don't assume current upstream code, docs or the Quickshell wiki
  match this tree: read the local code. There is no `upstream` remote here, so upstream fixes are ported by hand.

## Running and the dev loop

- Install: symlink the repo to `~/.config/quickshell/krappa` and run `qs -c krappa`. On the author's machine that
  runs from a systemd user unit (`quickshell.service`). Target Quickshell version: **0.3.x**.
- Quickshell **hot-reloads on save**. Its built-in reload popup is off (`QS_NO_RELOAD_POPUP=1` in `shell.qml`).
  The repo's own `ReloadPopup.qml` shows reload success or failure instead. For warnings and runtime errors,
  read the logs:
  ```bash
  qs log -c krappa
  ```
- Full restart (needed after crashes, or after changing singletons that cache state):
  ```bash
  systemctl --user restart quickshell
  ```
- Inspect and drive a running instance over IPC:
  ```bash
  qs ipc -c krappa show
  ```
  ```bash
  qs ipc -c krappa call sidebarRight toggle
  ```
- Standalone windows are separate QML entry points the shell launches with `qs -p <file>`:
  `settings.qml` (settings app), `welcome.qml` (first-run), `killDialog.qml` (conflicting-daemon killer).
  They're located with `Quickshell.shellPath("...")`. Run one by hand:
  ```bash
  qs -p ~/.config/quickshell/krappa/settings.qml
  ```
- Verifying a change means reloading the live shell and checking `qs log` for errors and warnings. There's
  nothing else to run.
- LSP: `.qmlls.ini` is gitignored. Create an empty one in the repo root and restart `qs`: Quickshell fills
  it in, so `qmlls` can resolve the `qs.*` and `Quickshell.*` imports.

## Architecture

```
shell.qml          ShellRoot: one PanelLoader per panel, panel families, init of key singletons
GlobalStates.qml   Singleton of UI open/closed flags (sidebarRightOpen, overviewOpen, ...), zoom IPC
ReloadPopup.qml    Popup shown on config reload success/failure (`import qs`)
settings.qml, welcome.qml, killDialog.qml   Standalone app windows (see above)
modules/
  common/          Shared by everything
    Config.qml       Options schema + defaults, persisted to JSON (see "Config")
    Appearance.qml   Material 3 design tokens: m3colors, colors, rounding, font, sizes, animation
    Directories.qml  Every path the shell uses (XDG dirs, cache, state, scripts, config file)
    Persistent.qml   Runtime state persisted to <state>/states.json
    Icons.qml, Images.qml
    functions/       Utility singletons: ColorUtils, FileUtils, StringUtils, DateUtils, ObjectUtils, Fuzzy, ...
    widgets/         ~100 reusable components: Styled*, Material*, Config*, RippleButton, Toolbar*, ...
      shapes/        Vendored end-4/rounded-polygon-qmljs (a git submodule upstream). Don't edit.
    models/, utils/, panels/lock/
  ii/<panel>/      "ii" panel family (Material 3 look): bar, verticalBar, sidebarLeft/Right, overview, dock, lock, ...
  waffle/<panel>/  "waffle" panel family (Windows 11 look): bar, startMenu, actionCenter, taskView, ...
    looks/           Waffle's design system: `Looks` singleton + W* widgets (WButton, WText, WMenu, ...)
  settings/        Pages of the settings app (registered in the `pages` list in settings.qml)
services/          Singletons for system integration: HyprlandData, Audio, Network, Notifications, Ai, Wallpapers,
                   LauncherSearch, MaterialThemeLoader, Translation, KeyringStorage, ...
scripts/           bash/Python helpers run via Process/execDetached, found via Directories.scriptPath;
                   scripts/paths.sh = shared config path / keyring name for all scripts
translations/      <lang>.json files (English source string -> translation) + tools/ for managing them
defaults/ai/       Default AI system prompts
assets/            Icons and images
```

### Key mechanics

- **Module imports:** there are no `qmldir` files. Quickshell maps directories to modules from the shell root:
  `import qs` (root: `GlobalStates`, `ReloadPopup`), `qs.services`, `qs.modules.common`,
  `qs.modules.common.widgets`, `qs.modules.common.functions`, `qs.modules.ii.bar`, and so on. A new
  `UpperCamelCase.qml` file is a type, importable through its directory's module.
- **Panels:** `shell.qml` has one `PanelLoader { identifier: "iiBar"; component: Bar {} }` per panel. A panel is
  active only when `Config.ready`, its identifier is in `Config.options.enabledPanels`, and `extraCondition`
  holds. `panelFamilies` lists which identifiers make up `ii` and `waffle`. `panelFamily cycle` (IPC or global
  shortcut) switches between them by rewriting `enabledPanels`.
- **Open/close state:** panels bind `visible` (or a `Loader`'s `active`) to flags in `GlobalStates`. `IpcHandler`s
  and `GlobalShortcut`s flip those flags.
- **Layer namespaces:** every `PanelWindow` sets `WlrLayershell.namespace: "quickshell:<name>"`. The Hyprland
  config targets these with layer rules.
- **Theming:** `MaterialThemeLoader` reads the generated `colors.json` (written by `scripts/colors/`) into
  `Appearance.m3colors`. The wallpaper → colors pipeline is `scripts/colors/switchwall.sh` →
  `generate_colors_material.py` → `applycolor.sh`.
- **Python scripts** activate a venv at `$ILLOGICAL_IMPULSE_VIRTUAL_ENV`, set in the Hyprland env to
  `$XDG_STATE_HOME/quickshell/.venv`.

## Conventions

- **Strings:** wrap every user-facing string in `Translation.tr("...")`. The English text is the key. When
  adding strings, add them to `translations/en_US.json`. Fork commits also added them to every other language
  file. `translations/tools/manage-translations.sh` can extract and sync keys.
- **Styling:** use `Appearance.*` tokens in `ii`/common code and `Looks.*` in waffle code. Don't hardcode colors,
  sizes, radii or animation curves. Reuse `modules/common/widgets` (or `waffle/looks`) before writing new controls.
- **Shell commands:** use `Quickshell.execDetached([...])` for fire-and-forget, and `Process` with
  `StdioCollector`/`SplitParser` when you need output. Escape interpolated values with
  `StringUtils.shellSingleQuoteEscape`. The default user shell assumed here is **zsh**, not fish.
- **Null-safety:** many bindings evaluate before `Config.ready`. Existing code uses
  `Config.options?.x?.y ?? fallback` in services and singletons. Follow the surrounding style.
- **Debug output:** don't leave active `console.log` spam. The convention, from `a19028f`, is to keep debug
  lines commented out as `// debug: console.log(...)`.
- **Formatting:** `.qmlformat.ini` gives 4-space indents and 110 columns. Many upstream files have trailing
  whitespace or mixed tabs. **Don't reformat whole files**: it buries real changes and makes porting upstream
  fixes harder. Keep diffs minimal.
- **Public names:** don't rename `IpcHandler` targets, their functions, or `GlobalShortcut` names. The
  Hyprland config binds them (`hl.dsp.global("quickshell:<name>")`, `qs ipc call ...`). The same goes for
  `WlrLayershell.namespace` values and existing `Config` keys, which live in the user's JSON file.

### Adding a config option

1. Add a property with its default to the matching nested `JsonObject` inside the `JsonAdapter` in
   `modules/common/Config.qml`.
2. Read it as `Config.options.section.key`. Assigning to it persists automatically: the write is debounced
   and the whole adapter is written back to the JSON file.
3. Expose it in the right `modules/settings/*Config.qml` page with `ConfigSwitch`, `ConfigSpinBox`,
   `ConfigSelectionArray` and the like, inside a `ContentSection`/`ContentSubsection`.
4. Add the new label strings to the translation files.

Renaming or removing a key leaves the old key in users' JSON and resets the value. Avoid it, or migrate it.

### Adding a panel

Create `modules/<family>/<panelName>/`. Add a `PanelLoader` with a new identifier in `shell.qml`, and add that
identifier to the family in `panelFamilies` and, for `ii`, to the `enabledPanels` default in `Config.qml`. Add
a `GlobalStates` flag plus an `IpcHandler`/`GlobalShortcut` if the panel toggles, and set a
`quickshell:<name>` layer namespace.

## Fork-specific changes (vs upstream)

Know these before porting upstream code or "fixing" something back to upstream behaviour:

- **Config location and identity** (`43c5186`): the config file is `~/.config/krappa/quickshell.json`, not
  `~/.config/illogical-impulse/config.json`. That's `Directories.shellConfig`/`shellConfigPath`. User actions,
  AI prompts and generated translations live under `~/.config/krappa/`. The keyring application name is
  `krappa-quickshell`. App titles and the About page say "Krappa Quickshell" (icon `krappa`).
- **Background layer is opt-in** (`7949972`): `Config.options.background.enableWallpaperAndWidgets` defaults to
  `false`. In the initial commit `Background.qml` had `model: null`. The wallpaper is normally drawn by
  **hyprpaper**: `switchwall.sh` calls `set_hyprpaper_wallpaper`, using `hyprctl hyprpaper` when hyprpaper is
  installed. Background also has a monitor-lookup fallback.
- **Bar content toggles** (`ce5a592`): `Config.options.bar.content.show*` hides individual sections of the
  horizontal `ii` bar (`modules/ii/bar/BarContent.qml`), with a "Content" section in `BarConfig.qml`. The
  `Resources` widget, commented out in the initial commit, is back behind `showResources`. `verticalBar` doesn't
  honor these toggles.
- **No KDE dependencies** (`1974bc5`): `Config.options.apps` defaults to `blueman-manager`,
  `nm-connection-editor`, `btop`, `pagraphcontrol` and zsh, instead of kcmshell6, plasma-systemmonitor and fish.
  `switchwall.sh` uses `zenity` instead of `kdialog`. The waffle "Manage accounts" entries and the
  `apps.manageUser` option were removed.
- **Launcher** (`services/LauncherSearch.qml`): desktop apps launch via `uwsm app -- ...`. `sudo` commands and
  terminal apps go through zsh.
- **AI** (`services/Ai.qml`): Ollama models and `ai.extraModels` load
  after the Ollama list finishes (`loadExtraModels`/`updateDefaultModel`), so a persisted model selection
  survives. The request runner process uses zsh.
  - **Model list:** there are no hardcoded models: upstream's Gemini, Mistral, GitHub Models and OpenRouter
    entries were removed, and the `ai.extraModels` default is empty (an example is in a comment in
    `Config.qml`). `rebuildModels()` assembles `models` from three sources, in this priority: Claude CLI models
    (`claudeCliPath`), the last Ollama list (`ollamaModelInfos`) and `ai.extraModels`. The Gemini, OpenAI and
    Mistral strategies stay, for extra models.
    - It runs whenever a source or a related option changes (`policies.ai`, `ai.claudeCli.*`,
      `ai.ollama.host`, `ai.extraModels`, debounced by `modelRebuildTimer`), so none of these need a restart.
    - Objects of models that stay are updated in place, new ones are created, removed ones destroyed.
    - Under the local-only policy (`policies.ai === 2`) only Ollama models and extra models with a local
      endpoint are listed.
    - `currentModelId` is the saved choice (`Persistent.states.ai.model`) when it's listed. Otherwise it's the
      first model usable as-is (no key needed, or a key set), and the saved choice comes back once it's listed
      again. Rebuilds don't call `setModel()`.
    - `refreshModels()` re-checks the Claude CLI and re-syncs Ollama. It runs when the left sidebar opens and
      on `/refresh`.
    - Switching: the model name in the input box (`sidebarLeft/ApiModelSelector.qml`) opens a list of the models,
      grouped by source, which also refreshes them. Picking one calls `setModel(id, false)`, so unlike
      `/model MODEL` it adds no chat message.
  - **Chat sessions** (`services/ai/ChatSessionStore.qml`, `aiChat/ChatHistoryPanel.qml`): every chat is saved as
    it goes to `<state>/user/ai/sessions/<id>.json` (title, `titleSource`, created/updated, last model, messages).
    The shell keeps and resends the messages, so this works the same for every provider.
    - Saves are debounced (`scheduleSessionSave()`) after a user message, a finished reply, a removed or edited
      message. Interface notes and empty chats aren't saved. The title comes from the first user message until
      renamed.
    - The session list is read from the files at startup (`jq` per file, no index). Writes are queued, coalesced
      per file and atomic.
    - `Persistent.states.ai.session` is the open chat; it's reopened at startup and on hot reload. Opening a chat
      switches to its last model if that model is listed.
    - UI: history and new-chat buttons in the chat's top corners. The history panel has search, rename and delete
      (which asks for a second click). Commands: `/new` (and `/clear`, Ctrl+Shift+O) starts a new chat and keeps
      the old one, `/history`, `/rename TITLE`.
    - `/save NAME` and `/load NAME` still export and import named chats in `<state>/user/ai/chats`; a loaded chat
      continues as a new session. The auto-saved `lastSession` file is gone. Old chat files were imported once as
      sessions (marker: `sessions/.imported-chats`).
    - Editing a message updates `rawContent` too, so the model sees the edit and it's saved.
  - **Tools are toggles** (`ai.tools`, a list): `functions` (shell config, commands) and `search` can be on
    together. For Claude CLI models, `functions` is the CLI's own Bash/Read/Glob/Grep/Edit/Write (see below). Upstream's single `ai.tool` is migrated once (`ai.toolsMigrated`) and otherwise unused.
    - `toolSupport` lists what each format can use; `requestToolsFor(model)` builds a request's tools.
      `activeTools` (on and supported) is what strategies' `buildRequestScript()` gets as `toolNames`.
    - Search is Google Search for Gemini, `WebSearch`/`WebFetch` for the Claude CLI, and for Ollama and Mistral the
      `web_search`/`fetch_url` functions (`openAiWebTools`), run by `scripts/ai/web_tools.py` against SearXNG
      (`ai.webSearch.searxngUrl`, with the `json` format enabled). `fetch_url` refuses local and private
      addresses, redirects included.
    - Gemini can't mix Google Search and functions in one request: with both on it gets `switch_to_search_mode`,
      which gives it one search-only turn (`geminiSearchTurn`).
    - The `openai` format gets no tools: `OpenAiApiStrategy` doesn't parse tool calls.
    - UI: a toggle per supported tool in the input box (`ApiToolToggle.qml`), `/tool [NAME [on|off]]`,
      `/tool none`, and switches plus the SearXNG address under Settings → Services → AI.
  - `/stop` (or the send button, which turns into a stop button while a reply streams in) kills the request's
    whole process tree and keeps the partial reply. It also stops a running `run_shell_command` or web tool.
  - `/effort` sets `ai.claudeCli.effort` or `ai.ollama.think`, depending on the current model.
  - The OpenAI-style function list is shared by the `openai`, `mistral` and `ollama` formats
    (`openAiFunctionTools`). `set_shell_config` now reports back and continues the turn.
- **Ollama** (`services/ai/OllamaApiStrategy.qml`, `services/ai/OllamaClient.qml`, `ai.ollama` in the config):
  Ollama models use the native `/api/chat` (`api_format: "ollama"`), not `/v1/chat/completions`.
  - Models come from `/api/tags` over HTTP (host: `ai.ollama.host`, else `$OLLAMA_HOST`, else localhost:11434), with
    their capabilities. Tools and `think` are only sent to models that list them, since Ollama rejects them
    otherwise. The list re-syncs when the left sidebar opens, with `/refresh` and when `ai.ollama.host` changes.
  - Options: `contextLength` (`num_ctx`), `keepAlive`, `think` (off/low/medium/high). After each reply `/api/ps`
    gives the context the loaded model runs with. At 90% full the chat shows a warning, since Ollama silently drops
    the oldest messages.
  - Attached PNG/JPEG/WebP/GIF/BMP images go in `images`, base64-encoded by the request script. The body is piped
    to curl on stdin (no argument length limit), and earlier turns' images are resent.
- **Claude Code CLI models** (`services/ai/ClaudeCliStrategy.qml`, `ai.claudeCli` in the config): when the `claude`
  binary is found (on `PATH`, then `~/.local/bin`; the systemd unit's `PATH` lacks the latter), `Ai.qml` adds
  `claude-cli-<alias>` models (sonnet, opus, haiku by default) with `api_format: "claude-cli"`. They run
  `claude -p --output-format stream-json` with the CLI's own login (a Claude subscription, no API key). The model's
  `endpoint` holds the binary's path.
  - Strategies can return a whole request script from `buildRequestScript()` instead of the default `curl`.
  - Requests are stateless: earlier turns go into the prompt inside `<conversation_history>`.
  - Settings sources (and their hooks), MCP servers, slash commands and session saving are off. The script runs in
    `/tmp/quickshell/ai/claude-cli`.
  - Tools: the search toggle enables `WebSearch`/`WebFetch`, and attached files get `Read` limited to their exact
    paths. Thinking and tool activity (with a command's output) go into `<think>` blocks.
  - The functions toggle enables `Bash`, `Read`, `Glob`, `Grep`, `Edit` and `Write`, plus `--add-dir` for the shell
    config's directory. The CLI runs with `--input-format stream-json --permission-prompt-tool stdio`: the prompt
    is a JSON user message on stdin (`requestStdin()`), and stdin stays open until the `result` line.
    - What the CLI would ask permission for arrives as a `can_use_tool` `control_request`. `Ai` shows one at a time
      in the reply (`cliPermission`, `cliPermissionQueue`) as a code block whose language is `command` or
      `request`/`request_diff`, which gives it the Approve/Reject buttons (`MessageCodeBlock`), and answers with a
      `control_response` (allow, or deny). The answered block loses its buttons and says Approved/Rejected; a
      request still open when the reply ends says Not answered.
    - The CLI itself lets read-only commands (e.g. `echo`, `ls`) and reads in its directories through unasked.
      Reads elsewhere ask: auto-allowing them alongside web search would let a page get secrets read out.
  - Requests made while the previous process is still exiting are queued (`requester.requestQueued`) instead of
    being lost.
  - Effort is read from `ai.claudeCli.effort` on every request. `rate_limit_event` lines feed
    `Ai.claudeRateLimit` (the sidebar's usage chip), and the result's `total_cost_usd` feeds the token chip's
    tooltip. That cost is at API list prices: a subscription doesn't pay it.
- **Smaller tweaks:** the To-Do section of the bar clock popup (`ClockWidgetPopup.qml`) is commented out.
  `ScreenCorners` uses `required property var screen`. `a19028f` silenced assorted QML warnings and debug logs
  in common widgets, regionSelector, waffle screenSnip and several services.
- **Notification icons** (`NotificationAppIcon.qml`): an app icon may be a theme name, a file path or a URL (the
  Claude desktop app sends a `file://` URL), so it isn't always passed through `Quickshell.iconPath()`. A name the
  icon theme lacks falls back to `AppSearch.guessIcon(appName)`, then to a Material symbol. An image that fails to
  load, or an `image://icon/NAME` whose icon is missing, gives way to the app icon. `image://qsimage/...` images
  (sent as data) only exist while their notification is open, so they aren't saved. The launcher
  (`overview/SearchItem.qml`) checks icons the same way: a desktop action's icon the theme lacks (Nextcloud's Quit
  wants `nextcloud`) falls back to the app's icon, then a symbol.

## Known gaps and gotchas

- **Script paths come from `scripts/paths.sh`.** Scripts source it for `SHELL_CONFIG_FILE`
  (`~/.config/krappa/quickshell.json`), `SHELL_CONFIG_DIR`, `QUICKSHELL_CONFIG_DIR` (the repo root, worked out
  from the script's own location) and `shell_keyring_lookup`. Upstream scripts hardcode
  `~/.config/illogical-impulse/config.json`, `QUICKSHELL_CONFIG_NAME="ii"` and keyring app `illogical-impulse`.
  When porting an upstream script, replace those with `paths.sh`. If you change the config location or the
  keyring name, update `paths.sh`, `Directories.qml` and `KeyringStorage.qml` together.
- **Keyring fallback:** `shell_keyring_lookup` (used by `try_lookup.sh` and the Gemini scripts) reads the
  `krappa-quickshell` item and falls back to the legacy `illogical-impulse` item.
- **The Hyprland config isn't upstream's.** The author's Hyprland config is Lua: `~/.config/hypr/hyprland.lua`
  plus `require()`d modules in `~/.config/hypr/hyprland/*.lua`.
  - Cheatsheet keybinds: `services/HyprlandKeybinds.qml` merges upstream's `keybinds.conf` parser
    (`get_keybinds.py`) with a Lua one. `get_keybinds_lua.py` runs `dump_lua_binds.lua`, which needs a `lua`
    interpreter (5.1+ or LuaJIT). It evaluates `hyprland.lua` in a sandbox with a mock `hl` API: no io/os
    access, and every `hl.*` call except `hl.bind` is a no-op. Each `hl.bind` is recorded with its file and line.
    Sections come from `-- #! Column` / `-- ##! Section` comments if the config has any, and otherwise from the
    plain comment line above each group of binds, packed into 4 columns. Descriptions come from a trailing
    `-- text` on the `hl.bind(` line or a `{ description = "..." }` option, else they're generated from the
    dispatcher. `-- [hidden]` hides a bind. Descriptions for `quickshell:` globals are read from the
    `GlobalShortcut` declarations in this repo. Preview the output with
    `scripts/hyprland/get_keybinds_lua.py | python -m json.tool`.
  - Emoji search: `services/Emojis.qml` reads `assets/emojis.txt`, the data section of upstream's
    `hypr/hyprland/scripts/fuzzel-emoji.sh` vendored into this repo. Entries start after `### DATA ###`.
  - `switchwall.sh` still writes its video-wallpaper restore script to `~/.config/hypr/custom/scripts/`, which is
    upstream's Hyprland layout.
- `Directories.qml` wipes and recreates some cache dirs (cover art, booru previews, LaTeX) on every start. Don't
  store anything durable there.
- **Icon theme:** it comes from the Qt platform theme, here `hyprqt6engine` (`QT_QPA_PLATFORMTHEME`, from uwsm's
  env), which reads `icon_theme` in the `theme {}` block of `~/.config/hypr/hyprqt6engine.conf` (qt6ct's setting
  doesn't apply). hyprqt6engine is an AUR package: after a Qt update it must be rebuilt
  (`paru -S --rebuild hyprqt6engine`), or Qt skips it silently and only `hicolor` is searched, so most icons,
  even `image-missing`, go missing. `QT_DEBUG_PLUGINS=1` shows "Ignoring QPA plugin due to mismatching Qt
  versions". Don't hardcode a theme with `//@ pragma IconTheme`.
- Config writes are whole-file: an external edit made while the shell is writing can be overwritten.
  `FileView` watches the file and reloads on change.
- Upstream comments and docs may still mention `~/.config/illogical-impulse` or `~/.config/quickshell/ii`. Trust
  `Directories.qml`.
