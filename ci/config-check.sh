#!/usr/bin/env bash
# Every stack's compose files are valid with their .env.example: syntax, interpolation, no
# missing variable (`docker compose config -q`). Run on every push and PR by both forges'
# workflows, and locally: `ci/config-check.sh` from the repository root.
#   COMPOSE   the compose command (default `docker compose`; a standalone binary works too)
# Planted controls, every run: with the .env.example minus its *_TAG= lines every file must FAIL
# naming a tag variable (the `:?` guard of DC7 - a stack never pulls an image it was not told to;
# only the tags are removed, so no other required variable can answer first), and a compose file
# that pulls `latest` or an unguarded tag fails the run.
# corej-rest keeps its sessions and reports under the data directory: without
# COREJ_SESSIONS_DIR / COREJ_REPORTS_DIR it uses temporary directories removed on shutdown, and
# every restart loses them. Asserted on every rendered corej-rest service, the CI smoke merges
# included (review RV-O10-M H3).
set -euo pipefail
cd "$(dirname "$0")/.."
read -r -a compose <<< "${COMPOSE:-docker compose}"
fails=0
files=0
notags=$(mktemp)
rendered=$(mktemp)
trap 'rm -f "$notags" "$rendered"' EXIT

# every published port binds where BIND_ADDRESS says: the loopback by default (the .env.example
# leaves it unset), and a set BIND_ADDRESS reaches every port - a hard-coded address or a port
# that ignores the variable fails both ways
check_bind() { # <label> <compose args...>
    local label=$1 n ok
    shift
    "${compose[@]}" "$@" config --format json > "$rendered" || { echo "FAIL $label: config"; fails=$((fails + 1)); return; }
    n=$(jq '[.services[] | (.ports // [])[] | select(.published != null)] | length' "$rendered")
    ok=$(jq '[.services[] | (.ports // [])[] | select(.published != null) | select(.host_ip == "127.0.0.1")] | length' "$rendered")
    if [ "$n" -eq 0 ] || [ "$ok" != "$n" ]; then
        echo "FAIL $label: $ok of $n published port(s) on 127.0.0.1 by default"
        fails=$((fails + 1))
        return
    fi
    BIND_ADDRESS=0.0.0.0 "${compose[@]}" "$@" config --format json > "$rendered" || { echo "FAIL $label: config with BIND_ADDRESS"; fails=$((fails + 1)); return; }
    ok=$(jq '[.services[] | (.ports // [])[] | select(.published != null) | select(.host_ip == "0.0.0.0")] | length' "$rendered")
    if [ "$ok" != "$n" ]; then
        echo "FAIL $label: BIND_ADDRESS=0.0.0.0 reaches $ok of $n published port(s)"
        fails=$((fails + 1))
        return
    fi
    echo "ok   $label: $n published port(s) on 127.0.0.1, on BIND_ADDRESS when set"
    CHECKED_PORTS=$((CHECKED_PORTS + n))
}
CHECKED_PORTS=0

# every corej-rest service of a rendered config keeps sessions and reports in /app/data
check_data_dirs() { # <label> <compose args...>
    local label=$1 v n before=$fails
    shift
    "${compose[@]}" "$@" config --format json > "$rendered" || { echo "FAIL $label: config"; fails=$((fails + 1)); return; }
    n=$(jq '[.services[] | select(.image | test("/p300/corej-rest:"))] | length' "$rendered")
    for v in COREJ_SESSIONS_DIR:/app/data/sessions COREJ_REPORTS_DIR:/app/data/reports; do
        if [ "$(jq --arg k "${v%%:*}" --arg want "${v#*:}" \
            '[.services[] | select(.image | test("/p300/corej-rest:")) | select(.environment[$k] == $want)] | length' \
            "$rendered")" != "$n" ]; then
            echo "FAIL $label: a corej-rest service lacks ${v%%:*}=${v#*:}"
            fails=$((fails + 1))
        fi
    done
    if [ "$n" -gt 0 ] && [ "$fails" -eq "$before" ]; then
        echo "ok   $label: $n corej-rest service(s) keep sessions and reports in /app/data"
    fi
    CHECKED_REST=$((CHECKED_REST + n))
}
CHECKED_REST=0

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
        check_data_dirs "$f" --project-directory "$dir" --env-file "$dir/.env.example" -f "$f"
        check_bind "$f" --project-directory "$dir" --env-file "$dir/.env.example" -f "$f"
        # control: the .env.example without its tags - the tag guard must stop compose
        grep -v '_TAG=' "$dir/.env.example" > "$notags"
        if out=$("${compose[@]}" --project-directory "$dir" --env-file "$notags" -f "$f" config -q 2>&1); then
            echo "FAIL $f: config passed WITHOUT the tags - an image tag has a default"
            fails=$((fails + 1))
        elif ! grep -q '_TAG' <<< "$out"; then
            echo "FAIL $f: config failed without the tags, but not on a tag: $out"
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

# the CI smoke merges (ci/smoke.sh) render too, with stand-in values for the smoke's variables
export SMOKE_DIR="$PWD/ci/smoke" SMOKE_CERTS=/nonexistent SMOKE_REST_SUBNET=172.28.43.0/24
base=$fails
(
    export SMOKE_HOST=corej.test SMOKE_WEB=corej-web SMOKE_NET=default
    check_data_dirs "smoke corej-web-tls" --project-directory corej-web --env-file corej-web/.env.example \
        -f corej-web/compose.yaml -f ci/smoke/tls-sidecar.yaml
    export SMOKE_API_HOST=corej-api.test WEB_SUBNET=172.28.42.0/24
    check_data_dirs "smoke corej-web-remote" --project-directory corej-web --env-file corej-web/.env.example \
        -f corej-web/compose.remote-rest.yaml -f ci/smoke/remote-rest.corej-web.yaml
    exit $((fails - base))
) || fails=$((fails + $?))

# the rule editor's REST app takes the split shape's CORS allow-list from the .env (review RV-O11-M
# M2): empty by default (Spring binds it to an empty list), passed through when set
for want in "" https://editor.example.com; do
    if EDITOR_CORS_ALLOWEDORIGINS=$want "${compose[@]}" --project-directory rule-editor \
        --env-file rule-editor/.env.example -f rule-editor/compose.yaml config --format json \
        | jq -e --arg w "$want" '.services["rule-editor-rest"].environment.EDITOR_CORS_ALLOWEDORIGINS == $w' > /dev/null; then
        echo "ok   rule-editor/compose.yaml passes EDITOR_CORS_ALLOWEDORIGINS=\"$want\" to rule-editor-rest"
    else
        echo "FAIL rule-editor/compose.yaml does not pass EDITOR_CORS_ALLOWEDORIGINS=\"$want\" to rule-editor-rest"
        fails=$((fails + 1))
    fi
done

# the rule-editor-split smoke merge (ci/smoke.sh split) renders, the web container on a network
# without the REST app, the allow-list and B's published port in place (review RV-O11-M L3)
if env SMOKE_API_HOST=editor-api.test WEB_SUBNET=172.28.41.0/24 SMOKE_SPA_ORIGIN=http://localhost:8080 \
    API_BASE_URL=https://editor-api.test:8443 API_UPSTREAM_URL=https://editor-api.test:8443 \
    "${compose[@]}" --project-directory rule-editor --env-file rule-editor/.env.example \
    -f rule-editor/compose.split-origin.yaml -f ci/smoke/remote-rest.rule-editor.yaml \
    -f ci/smoke/split-origin.rule-editor.yaml config --format json | jq -e '(.services["rule-editor-web"].environment.API_BASE_URL == "https://editor-api.test:8443")
        and (.services["rule-editor-web"].networks | has("rest") | not)
        and (.services["rule-editor-rest"].networks | has("web") | not)
        and (.services["rule-editor-rest"].environment.EDITOR_CORS_ALLOWEDORIGINS == "http://localhost:8080")
        and ([.services["api-proxy"].ports[] | select(.published == "8443")] | length == 1)' > /dev/null; then
    echo "ok   smoke rule-editor-split: the merge renders as the smoke needs it"
else
    echo "FAIL smoke rule-editor-split: the merge does not render as the smoke needs it"
    fails=$((fails + 1))
fi

# corej-rest takes the split shape's CORS allow-list from the .env (PLAN-feature-rest-report-surface
# RS4): empty by default (Spring binds it to an empty list: no CORS at all), passed through when set
for want in "" https://corej.example.com; do
    if COREJ_CORS_ALLOWEDORIGINS=$want "${compose[@]}" --project-directory corej-rest \
        --env-file corej-rest/.env.example -f corej-rest/compose.yaml config --format json \
        | jq -e --arg w "$want" '.services["corej-rest"].environment.COREJ_CORS_ALLOWEDORIGINS == $w' > /dev/null; then
        echo "ok   corej-rest/compose.yaml passes COREJ_CORS_ALLOWEDORIGINS=\"$want\" to corej-rest"
    else
        echo "FAIL corej-rest/compose.yaml does not pass COREJ_CORS_ALLOWEDORIGINS=\"$want\" to corej-rest"
        fails=$((fails + 1))
    fi
done

# both stacks that run corej-rest pass COREJ_CACHESEED_REFRESH from the .env (PACK O FX-T): false by
# default (an existing store is not re-seeded), passed through when set - the one way to add or change
# a codetables folder for a store that exists already
for dir in corej-rest corej-web; do
    for want in "" true; do
        expect=${want:-false}
        if COREJ_CACHESEED_REFRESH=$want "${compose[@]}" --project-directory "$dir" \
            --env-file "$dir/.env.example" -f "$dir/compose.yaml" config --format json \
            | jq -e --arg w "$expect" '.services["corej-rest"].environment.COREJ_CACHESEED_REFRESH == $w' > /dev/null; then
            echo "ok   $dir/compose.yaml passes COREJ_CACHESEED_REFRESH=\"$want\" to corej-rest as $expect"
        else
            echo "FAIL $dir/compose.yaml does not pass COREJ_CACHESEED_REFRESH=\"$want\" to corej-rest as $expect"
            fails=$((fails + 1))
        fi
    done
done

# the corej-web-split smoke merge (ci/smoke.sh corej_split) renders, the web container on a network
# without corej-rest, the allow-list and B's published port in place
if env SMOKE_API_HOST=corej-api.test WEB_SUBNET=172.28.42.0/24 SMOKE_SPA_ORIGIN=http://localhost:8080 \
    API_BASE_URL=https://corej-api.test:8443 API_UPSTREAM_URL=https://corej-api.test:8443 \
    "${compose[@]}" --project-directory corej-web --env-file corej-web/.env.example \
    -f corej-web/compose.split-origin.yaml -f ci/smoke/remote-rest.corej-web.yaml \
    -f ci/smoke/split-origin.corej-web.yaml config --format json | jq -e '(.services["corej-web"].environment.API_BASE_URL == "https://corej-api.test:8443")
        and (.services["corej-web"].networks | has("rest") | not)
        and (.services["corej-rest"].networks | has("web") | not)
        and (.services["corej-rest"].environment.COREJ_CORS_ALLOWEDORIGINS == "http://localhost:8080")
        and ([.services["api-proxy"].ports[] | select(.published == "8443")] | length == 1)' > /dev/null; then
    echo "ok   smoke corej-web-split: the merge renders as the smoke needs it"
else
    echo "FAIL smoke corej-web-split: the merge does not render as the smoke needs it"
    fails=$((fails + 1))
fi

# seven compose files and two rendered corej-rest services in them: a check that finds fewer
# went vacuous
if [ "$files" -ne 7 ]; then
    echo "FAIL expected 7 compose files, found $files"
    fails=$((fails + 1))
fi
if [ "$CHECKED_PORTS" -ne 7 ]; then
    echo "FAIL expected 7 published ports in the stacks, found $CHECKED_PORTS"
    fails=$((fails + 1))
fi
if [ "$CHECKED_REST" -ne 2 ]; then
    echo "FAIL expected 2 corej-rest services in the stacks, found $CHECKED_REST"
    fails=$((fails + 1))
fi
echo "config-check: $files compose files, $fails failure(s)"
[ "$fails" -eq 0 ]
