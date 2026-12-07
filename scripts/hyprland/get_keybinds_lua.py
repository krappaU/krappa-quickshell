#!/usr/bin/env python3
"""Keybind reader for Lua Hyprland configs (hyprland.lua + require()d modules).

Prints the same JSON tree as get_keybinds.py, on one line:
  {"children": [column {"name", "children": [section {"name", "keybinds": [...]}]}]}

How it works: dump_lua_binds.lua runs the config against a mock `hl` API and
reports each hl.bind() call with its file and line. This script then reads the
comments in those files to name sections and describe binds.

Annotating the config (all optional):
  -- #! Column name        start a cheatsheet column (same markers as the
  -- ##! Section name      upstream keybinds.conf, written as Lua comments)
  hl.bind(..., ...) -- text        use `text` as the bind's description
  hl.bind(..., ...) -- [hidden]    leave the bind out of the cheatsheet
  hl.bind(..., ..., { description = "text" })   also sets the description

Without any `#!`/`##!` markers, each plain comment line right above a group of
binds names a section, and sections are packed into --columns columns.
"""
import argparse
import glob
import json
import os
import re
import shutil
import subprocess
import sys

SCRIPT_DIR = os.path.dirname(os.path.realpath(__file__))
SHELL_DIR = os.path.dirname(os.path.dirname(SCRIPT_DIR))
HARNESS = os.path.join(SCRIPT_DIR, "dump_lua_binds.lua")

HEADING_RE = re.compile(r"^\s*--\s*(#+)!\s*(.*?)\s*$")
# Comment lines that are commented-out code rather than prose
CODE_COMMENT_RE = re.compile(r"^\s*(hl\.|local\s|return\b|end\b|if\b|for\b|[\w.:]+\s*\(|[\w.]+\s*=[^=])")
HIDE_COMMENT = "[hidden]"
WORKSPACE_KEY_RUN_MIN = 3

MODIFIERS = {
    "SUPER": "Super", "WIN": "Super", "LOGO": "Super", "MOD4": "Super", "META": "Super",
    "SHIFT": "Shift",
    "CTRL": "Ctrl", "CONTROL": "Ctrl",
    "ALT": "Alt", "MOD1": "Alt",
    "MOD2": "Mod2", "MOD3": "Mod3", "MOD5": "Mod5", "CAPS": "Caps",
}

KEY_NAMES = {
    "left": "←", "right": "→", "up": "↑", "down": "↓",
    "tab": "Tab", "space": "Space", "return": "Return", "enter": "Return",
    "escape": "Escape", "delete": "Delete", "backspace": "BackSpace",
    "print": "Print", "pause": "Pause", "home": "Home", "end": "End",
    "prior": "PgUp", "next": "PgDn", "page_up": "PgUp", "page_down": "PgDn",
    "grave": "`", "bracketleft": "[", "bracketright": "]", "comma": ",",
    "period": "Period", "slash": "Slash", "backslash": "\\", "semicolon": ";",
    "apostrophe": "'", "minus": "Minus", "equal": "Equal",
    "xf86audioraisevolume": "Volume Up", "xf86audiolowervolume": "Volume Down",
    "xf86audiomute": "Mute", "xf86audiomicmute": "Mic Mute",
    "xf86audioplay": "Media Play", "xf86audiopause": "Media Pause", "xf86audiostop": "Media Stop",
    "xf86audionext": "Media Next", "xf86audioprev": "Media Prev",
    "xf86monbrightnessup": "Brightness Up", "xf86monbrightnessdown": "Brightness Down",
    "xf86sleep": "Sleep", "xf86poweroff": "Power", "xf86calculator": "Calculator",
}
# X keycodes of the number row: code:10 is "1" ... code:19 is "0"
NUMBER_ROW_CODES = {f"code:{10 + i}": str((i + 1) % 10) for i in range(10)}

DIRECTIONS = {"l": "left", "r": "right", "u": "up", "d": "down", "t": "up", "b": "down"}

LAYOUT_MESSAGES = {
    "removemaster": "Remove master", "addmaster": "Add master",
    "cyclenext": "Cycle to next window", "cycleprev": "Cycle to previous window",
    "swapwithmaster": "Swap with master", "focusmaster": "Focus master",
    "togglesplit": "Toggle split direction", "swapsplit": "Swap split",
    "orientationnext": "Next orientation", "orientationprev": "Previous orientation",
}


# ------------------------------------------------------------------ helpers
def lua_split_comment(line):
    """Split a Lua source line into (code, comment) honoring string literals."""
    quote = None
    i = 0
    while i < len(line):
        c = line[i]
        if quote:
            if c == "\\":
                i += 2
                continue
            if c == quote:
                quote = None
        elif c in "'\"":
            quote = c
        elif line.startswith("[[", i):
            end = line.find("]]", i + 2)
            if end == -1:
                return line, None
            i = end + 2
            continue
        elif line.startswith("--", i):
            return line[:i], line[i + 2:].strip()
        i += 1
    return line, None


def humanize(name):
    words = re.sub(r"([a-z])([A-Z])", r"\1 \2", str(name)).replace("_", " ").split()
    text = " ".join(words).lower()
    return text[:1].upper() + text[1:]


def sentence(text):
    text = text.strip().rstrip(":").strip()
    return text[:1].upper() + text[1:]


def imperative(text):
    """'Toggles search' -> 'Toggle search', to match the other descriptions."""
    first, sep, rest = text.partition(" ")
    if re.search(r"(ches|shes|sses|xes)$", first):
        first = first[:-2]
    elif first.endswith("s") and not first.endswith("ss"):
        first = first[:-1]
    return first + sep + rest


def load_global_descriptions():
    """Map GlobalShortcut names in this shell to their description strings."""
    descriptions = {}
    pattern = re.compile(r'GlobalShortcut\s*\{[^}]*?name:\s*"([^"]+)"[^}]*?description:\s*"([^"]*)"', re.S)
    for path in glob.glob(os.path.join(SHELL_DIR, "**", "*.qml"), recursive=True):
        try:
            with open(path, encoding="utf-8") as f:
                content = f.read()
        except OSError:
            continue
        for name, desc in pattern.findall(content):
            desc = desc.split(". ")[0].rstrip(".")
            desc = re.sub(r"\s+on (press|release)$", "", desc)
            descriptions.setdefault(name, imperative(desc))
    return descriptions


GLOBAL_DESCRIPTIONS = {}


# --------------------------------------------------------------- key parsing
def parse_keys(keys):
    tokens = [t for t in re.split(r"\s*\+\s*|\s+", keys.strip()) if t]
    if not tokens:
        return [], ""
    *mod_tokens, key = tokens
    mods = []
    for token in mod_tokens:
        mods.append(MODIFIERS.get(token.upper(), token))
    return mods, normalize_key(key)


def normalize_key(key):
    lower = key.lower()
    if lower in NUMBER_ROW_CODES:
        return NUMBER_ROW_CODES[lower]
    if lower in KEY_NAMES:
        return KEY_NAMES[lower]
    if lower.startswith("mouse"):
        return lower
    if lower.startswith("xf86"):
        return humanize(key[4:]) if key[4:] != key[4:].lower() else key[4:].capitalize()
    if len(key) == 1:
        return key.upper()
    return key[:1].upper() + key[1:]


# ------------------------------------------------------- action descriptions
def first_arg(args):
    if isinstance(args, list) and args:
        return args[0]
    return None


def describe_workspace(value):
    text = str(value)
    named = {
        "+1": "next", "-1": "previous", "r+1": "next", "r-1": "previous",
        "e+1": "next existing", "e-1": "previous existing",
        "m+1": "next on monitor", "m-1": "previous on monitor",
        "special": "special", "previous": "previous",
    }
    if text in named:
        return named[text]
    if text.startswith("special:"):
        return "special: " + text.split(":", 1)[1]
    if text.startswith("name:"):
        return text.split(":", 1)[1]
    return text


def is_numeric(value):
    """A plain workspace number (not a relative one like -1)."""
    if isinstance(value, bool):
        return False
    if isinstance(value, int):
        return value > 0
    return isinstance(value, str) and value.isdigit()


def pretty_command(cmd):
    cmd = " ".join(str(cmd).split())
    cmd = re.sub(r"^uwsm app -- ", "", cmd)
    first, _, rest = cmd.partition(" ")
    if "/" in first and not first.startswith("$("):
        first = os.path.basename(first)
    cmd = f"{first} {rest}".strip()
    if len(cmd) > 48:
        cmd = cmd[:47].rstrip() + "…"
    return cmd


def describe_action(action, opts):
    kind = action.get("kind")
    if kind == "function":
        return "Custom action"
    if kind == "string":
        return humanize(action.get("value", ""))
    if kind != "action":
        return ""

    path = re.sub(r"^dsp\.", "", action.get("path", ""))
    args = action.get("args")
    arg = first_arg(args)
    params = arg if isinstance(arg, dict) else {}

    if path == "exec_cmd":
        return "Run: " + pretty_command(arg or "")
    if path == "global":
        name = str(arg or "")
        short = name.split(":", 1)[1] if name.startswith("quickshell:") else name
        if short in GLOBAL_DESCRIPTIONS:
            return GLOBAL_DESCRIPTIONS[short]
        return "Shell: " + humanize(short)
    if path == "layout":
        message = str(arg or "")
        verb, _, value = message.partition(" ")
        if verb == "splitratio":
            return f"Split ratio {value}".strip()
        return LAYOUT_MESSAGES.get(verb, "Layout: " + message)

    if path == "focus":
        if "workspace" in params:
            ws = params["workspace"]
            if is_numeric(ws):
                return f"Focus workspace {ws}"
            return f"Workspace: focus {describe_workspace(ws)}"
        if "direction" in params:
            return "Window: focus " + DIRECTIONS.get(str(params["direction"]), str(params["direction"]))
        if "monitor" in params:
            return f"Focus monitor {params['monitor']}"
        return "Focus"

    if path.startswith("window."):
        verb = path.split(".", 1)[1]
        if verb == "close":
            return "Close window"
        if verb == "kill":
            return "Kill window"
        if verb == "pseudo":
            return "Window: toggle pseudotile"
        if verb == "pin":
            return "Window: pin (show on all workspaces)"
        if verb == "drag":
            return "Move window (drag)"
        if verb == "resize":
            if not params:
                return "Resize window (drag)"
            return "Resize window by {}, {}".format(params.get("x", 0), params.get("y", 0))
        if verb == "move":
            if "workspace" in params:
                ws = params["workspace"]
                target = ws if is_numeric(ws) else describe_workspace(ws)
                if params.get("follow") is False:
                    return f"Window: send to workspace {target}"
                return f"Window: move to workspace {target}"
            if "direction" in params:
                return "Window: move " + DIRECTIONS.get(str(params["direction"]), str(params["direction"]))
            return "Move window"
        if verb == "swap":
            return "Window: swap " + DIRECTIONS.get(str(params.get("direction")), str(params.get("direction", "")))
        if verb == "fullscreen":
            mode = params.get("mode", "fullscreen")
            return "Toggle maximize" if mode == "maximized" else "Toggle fullscreen"
        if verb == "float":
            return "Float/unfloat window"
        if verb == "cycle_next":
            return "Cycle windows"
        if verb == "bring_to_top":
            return "Bring window to top"
        if verb == "set_prop":
            prop = params.get("prop", "")
            if params.get("value") == "toggle":
                return f"Window: toggle {prop}"
            return f"Window: set {prop} = {params.get('value')}"
        return "Window: " + humanize(verb).lower()

    if path == "workspace.toggle_special":
        name = str(arg or "")
        return f"Toggle special workspace {name}".strip()
    if path.startswith("group."):
        verb = path.split(".", 1)[1]
        return "Toggle group" if verb == "toggle" else "Group: " + humanize(verb).lower()

    # Generic fallback: "dsp.foo.bar_baz" -> "Foo: bar baz"
    parts = path.split(".")
    if len(parts) > 1:
        return f"{humanize(parts[0])}: {humanize(parts[-1]).lower()}"
    return humanize(path)


# ---------------------------------------------------------------- structure
def read_lines(path, cache):
    if path not in cache:
        try:
            with open(path, encoding="utf-8") as f:
                cache[path] = f.read().splitlines()
        except OSError:
            cache[path] = []
    return cache[path]


def find_call_start(lines, line):
    """1-based line where the hl.bind( call starts (Lua versions disagree)."""
    for candidate in range(line, max(0, line - 15), -1):
        code, _ = lua_split_comment(lines[candidate - 1]) if candidate - 1 < len(lines) else ("", None)
        if re.search(r"\bbind\s*\(", code):
            return candidate
    return line


def build_entries(binds, cache):
    entries = []
    for bind in binds:
        lines = read_lines(bind["file"], cache)
        start = find_call_start(lines, bind["line"]) if lines else bind["line"]
        comment = None
        if lines and 0 < start <= len(lines):
            _, comment = lua_split_comment(lines[start - 1])
        opts = bind.get("opts") or {}
        if comment and comment.startswith(HIDE_COMMENT):
            continue
        if isinstance(opts, dict) and opts.get("description"):
            comment = str(opts["description"])
        if not comment:
            comment = describe_action(bind.get("action") or {}, opts)
        mods, key = parse_keys(bind.get("keys", ""))
        entries.append({
            "file": bind["file"], "line": start,
            "mods": mods, "key": key, "comment": comment,
            "dispatcher": (bind.get("action") or {}).get("path", ""),
            "params": "",
        })
    return entries


def section_markers(lines):
    """[(line, level, name)] for `-- #! Name` style headings."""
    markers = []
    for number, text in enumerate(lines, 1):
        match = HEADING_RE.match(text)
        if match:
            markers.append((number, len(match.group(1)), match.group(2)))
    return markers


def plain_titles(lines):
    """[(line, title)] for standalone prose comment lines."""
    titles = []
    for number, text in enumerate(lines, 1):
        stripped = text.strip()
        if not stripped.startswith("--") or stripped.startswith("--[["):
            continue
        body = stripped.lstrip("-").strip()
        if not body or HEADING_RE.match(text) or CODE_COMMENT_RE.match(body):
            continue
        titles.append((number, sentence(body)))
    return titles


def finish_section(section):
    """Merge duplicate key combos and collapse number-row workspace runs."""
    merged = []
    by_combo = {}
    for kb in section["keybinds"]:
        combo = (tuple(kb["mods"]), kb["key"])
        if combo in by_combo:
            existing = by_combo[combo]
            if kb["comment"] not in existing["comment"].split(" / "):
                existing["comment"] += " / " + kb["comment"]
            continue
        by_combo[combo] = kb
        merged.append(kb)

    def template(kb):
        if not kb["key"].isdigit():
            return None
        number = "10" if kb["key"] == "0" else kb["key"]
        if not re.search(rf"\b{number}\b", kb["comment"]):
            return None
        return (tuple(kb["mods"]), re.sub(rf"\b{number}\b", "#", kb["comment"], count=1))

    result = []
    i = 0
    while i < len(merged):
        t = template(merged[i])
        j = i + 1
        while t and j < len(merged) and template(merged[j]) == t:
            j += 1
        if t and j - i >= WORKSPACE_KEY_RUN_MIN:
            kb = dict(merged[i])
            kb["key"] = "Hash"
            kb["comment"] = t[1]
            result.append(kb)
            i = j
        else:
            result.append(merged[i])
            i += 1
    for kb in result:
        kb.pop("file", None)
        kb.pop("line", None)
    section["keybinds"] = result
    return section


def build_tree(entries, cache, columns):
    files = list(dict.fromkeys(e["file"] for e in entries))
    explicit = any(section_markers(read_lines(f, cache)) for f in files)
    if explicit:
        return build_explicit(entries, cache, files)
    return build_heuristic(entries, cache, files, columns)


def build_explicit(entries, cache, files):
    root = {"children": [], "keybinds": [], "name": ""}
    column = None
    section = None
    for path in files:
        lines = read_lines(path, cache)
        events = [(line, 0, ("marker", level, name)) for line, level, name in section_markers(lines)]
        events += [(e["line"], 1, ("bind", e)) for e in entries if e["file"] == path]
        for _, _, event in sorted(events, key=lambda ev: (ev[0], ev[1])):
            if event[0] == "marker":
                _, level, name = event
                if level <= 1:
                    column = {"children": [], "keybinds": [], "name": name}
                    root["children"].append(column)
                    section = None
                else:
                    if column is None:
                        column = {"children": [], "keybinds": [], "name": ""}
                        root["children"].append(column)
                    section = {"children": [], "keybinds": [], "name": name}
                    column["children"].append(section)
                continue
            if column is None:
                column = {"children": [], "keybinds": [], "name": ""}
                root["children"].append(column)
            if section is None:
                section = {"children": [], "keybinds": [], "name": "Other"}
                column["children"].append(section)
            section["keybinds"].append(event[1])
    for column in root["children"]:
        column["children"] = [finish_section(s) for s in column["children"] if s["keybinds"]]
    root["children"] = [c for c in root["children"] if c["children"]]
    return root


def build_heuristic(entries, cache, files, columns):
    sections = []
    for path in files:
        lines = read_lines(path, cache)
        titles = plain_titles(lines)
        current = None
        last_bind_line = 0
        for entry in sorted((e for e in entries if e["file"] == path), key=lambda e: e["line"]):
            # Last prose comment between the previous bind and this one
            between = [t for line, t in titles if last_bind_line < line < entry["line"]]
            if between or current is None:
                name = between[-1] if between else (sentence(os.path.splitext(os.path.basename(path))[0]))
                current = {"children": [], "keybinds": [], "name": name}
                sections.append(current)
            current["keybinds"].append(entry)
            last_bind_line = entry["line"]
    sections = [finish_section(s) for s in sections if s["keybinds"]]
    return {"children": pack_columns(sections, columns), "keybinds": [], "name": ""}


def pack_columns(sections, columns):
    """Split sections, in file order, into at most `columns` columns,
    keeping the tallest column as short as possible."""
    if not sections:
        return []
    heights = [len(s["keybinds"]) + 2 for s in sections]  # +2 for the title

    def split(limit):
        groups, current, height = [], [], 0
        for section, h in zip(sections, heights):
            if current and height + h > limit:
                groups.append(current)
                current, height = [], 0
            current.append(section)
            height += h
        groups.append(current)
        return groups

    limit = max(heights)
    while len(split(limit)) > max(1, columns):
        limit += 1
    return [{"children": group, "keybinds": [], "name": ""} for group in split(limit)]


# ---------------------------------------------------------------------- main
def run_harness(lua, config_path):
    proc = subprocess.run([lua, HARNESS, config_path], capture_output=True, text=True, timeout=10)
    binds = []
    for line in proc.stdout.splitlines():
        try:
            record = json.loads(line)
        except json.JSONDecodeError:
            continue
        if record.get("type") == "bind":
            binds.append(record)
        elif record.get("type") == "error":
            print(f"[get_keybinds_lua] {record.get('file')}: {record.get('message')}", file=sys.stderr)
    if proc.stderr.strip():
        print(proc.stderr.strip(), file=sys.stderr)
    return binds


def main():
    parser = argparse.ArgumentParser(description="Hyprland Lua keybind reader")
    parser.add_argument("--path", default="$HOME/.config/hypr/hyprland.lua",
                        help="root Hyprland Lua config; require()d modules are followed")
    parser.add_argument("--columns", type=int, default=4,
                        help="columns to pack sections into when the config has no #! markers")
    parser.add_argument("--lua", default=None, help="Lua interpreter to use")
    args = parser.parse_args()

    empty = json.dumps({"children": [], "keybinds": [], "name": ""})
    config_path = os.path.expanduser(os.path.expandvars(args.path))
    if not os.path.isfile(config_path):
        print(empty)
        return
    lua = args.lua or next((shutil.which(n) for n in ("lua", "lua5.4", "lua5.5", "luajit") if shutil.which(n)), None)
    if not lua:
        print("[get_keybinds_lua] no Lua interpreter found (install `lua`)", file=sys.stderr)
        print(empty)
        return

    GLOBAL_DESCRIPTIONS.update(load_global_descriptions())
    cache = {}
    binds = run_harness(lua, config_path)
    entries = build_entries(binds, cache)
    print(json.dumps(build_tree(entries, cache, args.columns), ensure_ascii=False))


if __name__ == "__main__":
    main()
