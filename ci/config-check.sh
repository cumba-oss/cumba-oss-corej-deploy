#!/usr/bin/env bash
# Every stack's compose files are valid with their .env.example: syntax, interpolation, no
# missing variable (`docker compose config -q`). Run on every push and PR by both forges'
# workflows, and locally: `ci/config-check.sh` from the repository root.
#   COMPOSE   the compose command (default `docker compose`; a standalone binary works too)
# Planted controls, every run: without the .env every file must FAIL naming its tag variable (the
# `:?` guard of DC7 - a stack never pulls an image it was not told to), and a compose file that
# pulls `latest` or an unguarded tag fails the run.
set -euo pipefail
cd "$(dirname "$0")/.."
read -r -a compose <<< "${COMPOSE:-docker compose}"
fails=0
files=0
empty=$(mktemp)
trap 'rm -f "$empty"' EXIT

for dir in corej-rest corej-web rule-editor; do
    [ -f "$dir/.env.example" ] || { echo "FAIL $dir: no .env.example"; fails=$((fails + 1)); continue; }
    for f in "$dir"/compose*.yaml; do
        files=$((files + 1))
        if "${compose[@]}" --project-directory "$dir" --env-file "$dir/.env.example" -f "$f" config -q; then
            echo "ok   $f"
        else
            echo "FAIL $f: docker compose config with $dir/.env.example"
            fails=$((fails + 1))
        fi
        # control: without the .env the tag guard must stop compose
        if out=$("${compose[@]}" --project-directory "$dir" --env-file "$empty" -f "$f" config -q 2>&1); then
            echo "FAIL $f: config passed WITHOUT a .env - an image tag has a default"
            fails=$((fails + 1))
        elif ! grep -q '_TAG' <<< "$out"; then
            echo "FAIL $f: config failed without a .env, but not on a tag: $out"
            fails=$((fails + 1))
        else
            echo "ok   $f refuses to run without its tags"
        fi
        # every image: the registry variable and a guarded tag, never latest
        # shellcheck disable=SC2016  # the pattern names the literal ${…} text
        while IFS= read -r line; do
            case "$line" in
                *'image: ${COREJ_REGISTRY:-docker.io}/p300/'*':${COREJ_'*'_TAG:?'*) ;;
                *) echo "FAIL $f: image line not of the pinned form: $line"; fails=$((fails + 1)) ;;
            esac
        done < <(grep -E '^\s+image:' "$f")
        if grep -qE '^\s+image:.*:latest' "$f"; then
            echo "FAIL $f: pulls latest"
            fails=$((fails + 1))
        fi
    done
done

# five compose files: a check that finds fewer went vacuous
if [ "$files" -ne 5 ]; then
    echo "FAIL expected 5 compose files, found $files"
    fails=$((fails + 1))
fi
echo "config-check: $files compose files, $fails failure(s)"
[ "$fails" -eq 0 ]
