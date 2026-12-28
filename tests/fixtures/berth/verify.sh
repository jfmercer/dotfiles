#!/bin/bash
set -eu
binary="$HOME/.local/bin/berth"
cmp tests/fixtures/berth/artifact "$binary"
digest=$(shasum -a 256 < "$binary")
grep -Fxq "${digest%% *}" "$HOME/.local/bin/.berth.sha256"
grep -Fxq '#compdef berth' "$HOME/.cache/zsh/completions/_berth"
grep -Fxq 'enabled = true' "$HOME/.config/berth/config.toml"
