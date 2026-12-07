#!/usr/bin/env bash

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

source "${SCRIPT_DIR}/../paths.sh"

# Falls back to the pre-rename "illogical-impulse" item. KeyringStorage writes the whole blob
# on the next key change, which moves it to the new item.
data=$(shell_keyring_lookup)
if [[ -z "$data" ]]; then
    if "${SCRIPT_DIR}/is_unlocked.sh"; then
        echo 'not found'
        exit 1
    else 
        echo 'locked'
        exit 2
    fi
fi
echo "$data"
