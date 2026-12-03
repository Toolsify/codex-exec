#!/bin/sh
set -eu
umask 077

dry_run=false
if [ "$#" -eq 1 ] && [ "$1" = --dry-run ]; then
    dry_run=true
elif [ "$#" -ne 0 ]; then
    echo 'usage: install.sh [--dry-run]' >&2
    exit 64
fi

repo=$(CDPATH= cd -P "$(dirname "$0")" && pwd -P)
bin_dir=${HOME:?HOME is required}/.local/bin
command_dir=$HOME/.claude/commands

check_link() {
    if [ ! -f "$1" ]; then
        printf 'install.sh: missing source: %s\n' "$1" >&2
        exit 66
    fi
    if [ -L "$2" ] && [ "$1" -ef "$2" ]; then
        return
    fi
    if [ -L "$2" ] || [ -e "$2" ]; then
        printf 'install.sh: destination already exists: %s\n' "$2" >&2
        exit 73
    fi
}

link_into() {
    source_file=$1
    directory=$2
    destination=$directory/${source_file##*/}
    if [ -L "$destination" ] && [ "$source_file" -ef "$destination" ]; then
        printf 'linked: %s -> %s\n' "$destination" "$source_file"
        return
    fi
    printf '%s -> %s\n' "$destination" "$source_file"
    if [ "$dry_run" = false ]; then
        mkdir -p "$directory"
        ln -s "$source_file" "$directory/"
    fi
}

check_link "$repo/bin/cxe" "$bin_dir/cxe"
check_link "$repo/commands/cxe.md" "$command_dir/cxe.md"
link_into "$repo/bin/cxe" "$bin_dir"
link_into "$repo/commands/cxe.md" "$command_dir"
