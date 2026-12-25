#!/usr/bin/env bash
set -eu

home=$1
cache="${XDG_CACHE_HOME:-$home/.cache}/zsh"
# A staging destination must never update the caller's live completion cache.
if [[ "$home" != "$2" && "$cache" != "$home/"* ]]; then
    cache="$home/.cache/zsh"
fi
file="$cache/completions/_berth"
# Keep a private reference outside fpath so edits survive refresh and retirement.
saved="$cache/.dotfiles-berth-completion"
for path in "$file" "$saved"; do
    if [[ -L "$path" || ( -e "$path" && ! -f "$path" ) ]]; then
        echo "Preserving unexpected $path" >&2
        exit 0
    fi
done
if [[ -e "$file" ]] && ! cmp -s "$file" "$saved"; then
    echo "Preserving unmanaged or edited $file" >&2
    exit 0
fi

if [[ "$3" == install ]]; then
    berth="$home/.local/bin/berth"
    [[ -x "$berth" ]] || exit 0
    mkdir -p "$cache/completions"
    tmp=$(mktemp "$cache/completions/.berth.XXXXXX")
    trap 'rm -f "$tmp" "$tmp.saved"' EXIT
    "$berth" completion zsh > "$tmp"
    if [[ $(head -n 1 "$tmp") != '#compdef berth' ]]; then
        echo "Invalid Berth completion header" >&2
        exit 1
    fi
    cmp -s "$tmp" "$file" && exit 0
    cp "$tmp" "$tmp.saved"
    # Clear the dump first so a failed invalidation still runs on retry.
    rm -f "$cache/zcompdump"
    mv "$tmp.saved" "$saved"
    mv "$tmp" "$file"
else
    [[ -e "$file" || -e "$saved" ]] || exit 0
    rm -f "$cache/zcompdump"
    rm -f "$file" "$saved"
fi
