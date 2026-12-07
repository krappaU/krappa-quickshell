# Shared paths and names for the helper scripts. Source it, don't run it:
#   source "$(dirname "${BASH_SOURCE[0]}")/../paths.sh"
# Keep in sync with modules/common/Directories.qml (shellConfig, shellConfigName)
# and services/KeyringStorage.qml (properties.application).

XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
XDG_CACHE_HOME="${XDG_CACHE_HOME:-$HOME/.cache}"
XDG_STATE_HOME="${XDG_STATE_HOME:-$HOME/.local/state}"

# Root of this Quickshell config (the repo), wherever it is installed or symlinked
QUICKSHELL_CONFIG_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# User settings written by the shell (Config.qml)
SHELL_CONFIG_DIR="$XDG_CONFIG_HOME/krappa"
SHELL_CONFIG_FILE="$SHELL_CONFIG_DIR/quickshell.json"

# Secret Service item holding API keys etc.
SHELL_KEYRING_APP="krappa-quickshell"
# Name used before the fork renamed it; only read as a fallback
SHELL_KEYRING_APP_LEGACY="illogical-impulse"

# Print the keyring JSON blob, falling back to the legacy item. Prints nothing if neither exists.
shell_keyring_lookup() {
    local data
    data=$(secret-tool lookup 'application' "$SHELL_KEYRING_APP" 2>/dev/null)
    if [[ -z "$data" ]]; then
        data=$(secret-tool lookup 'application' "$SHELL_KEYRING_APP_LEGACY" 2>/dev/null)
    fi
    [[ -n "$data" ]] && printf '%s\n' "$data"
}
