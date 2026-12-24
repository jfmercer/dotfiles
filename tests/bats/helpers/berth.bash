# Stage all managed Berth inputs, independent of the current release pin.
stage_berth_source() {
    local source="$1"
    mkdir -p "$source/scripts" "$source/.agents/skills"
    cp "$REPO_ROOT/.chezmoidata.yaml" "$source/"
    cp -R "$REPO_ROOT/.agents/skills/tdd" "$source/.agents/skills/"
    cp -R "$REPO_ROOT"/scripts/berth-* "$source/scripts/"
    echo '{}' > "$source/scripts/berth-pin.json"
    printf 'scripts/\n.agents/\n' > "$source/.chezmoiignore"
}
