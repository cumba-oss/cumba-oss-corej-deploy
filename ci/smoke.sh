#!/usr/bin/env bash
# The smoke runs of the stacks with their pinned tags (PLAN-oss-deploy-compose §2.2), on a host
# with Docker: the GitHub workflow runs every case; locally `ci/smoke.sh <case>` from the
# repository root. Each case: `up -d --wait`, the requests, `down -v` - also on failure.
#
#   rule-editor-tls     rule-editor/compose.yaml behind TLS proxy A (a throw-away CA): the csrf
#                       request, then the login POST with Origin https://… - the regression test
#                       for the forwarded-header defect (PLAN-rule-editor-forwarded-headers)
#   rule-editor-local   the same stack over plain http://localhost:8080: the login POST passes CORS
#                       only because the REST app trusts the web nginx (Host is the upstream's)
#   rule-editor-remote  rule-editor/compose.remote-rest.yaml, its REST app behind a Host-routing
#                       TLS proxy B on another network: /api/info must be the API's own JSON, then
#                       the login POST. PLANTED CONTROL: the same once more with the template's Host
#                       swapped back to $http_host - it must FAIL; a control that passes is red.
#   rule-editor-split   rule-editor/compose.split-origin.yaml, the web container on a network
#                       WITHOUT a rule-editor-rest service, the REST app behind B with the SPA's
#                       origin allowed: the web container starts and serves config.js and the CSP
#                       with the API's origin; a CORS preflight from the SPA's origin is answered
#                       with credentials; the csrf GET and the login POST straight to the API,
#                       cookie and token included, pass (no 403 at all); /api/info and the login
#                       through the web container's /api fallback pass too. PLANTED CONTROL: a
#                       preflight from an unlisted origin must be refused.
#   corej-web-tls       corej-web/compose.yaml behind TLS proxy A: / and /api/info
#   corej-web-remote    corej-web/compose.remote-rest.yaml behind B, with its planted control
#   corej-web-split     corej-web/compose.split-origin.yaml, the web container on a network WITHOUT
#                       a corej-rest service, corej-rest behind B with the SPA's origin allowed
#                       (PLAN-feature-rest-report-surface RS4): config.js and the CSP name the API's
#                       origin; the PATCH and DELETE preflights from the SPA's origin pass WITHOUT
#                       credentials; a JSON POST with that Origin straight to the API and one
#                       through the web container's /api fallback pass CORS. PLANTED CONTROL: a
#                       preflight from an unlisted origin must be refused.
#   corej-rest          corej-rest/compose.yaml: /api/info
# Pass for a login POST = any status except 403 "Invalid CORS request" (no forge is reachable,
# so a 4xx / 502 from the login itself is expected).
#   COMPOSE   the compose command (default `docker compose`)
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$(pwd)
read -r -a compose <<< "${COMPOSE:-docker compose}"
case_=${1:?usage: ci/smoke.sh <case>}
WORK=$(mktemp -d)
export SMOKE_DIR="$ROOT/ci/smoke" SMOKE_CERTS="$WORK/certs"
CORS_REFUSAL="Invalid CORS request"
fails=0
pass() { echo "PASS $*"; }
fail() { echo "FAIL $*"; fails=$((fails + 1)); }

# A throw-away CA and one certificate per DNS name, never reused outside this run.
certs() {
    mkdir -p "$SMOKE_CERTS"
    openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj "/CN=smoke CA" \
        -keyout "$WORK/ca.key" -out "$SMOKE_CERTS/ca.crt" 2> /dev/null
    for name in "$@"; do
        openssl req -newkey rsa:2048 -nodes -subj "/CN=$name" \
            -keyout "$SMOKE_CERTS/$name.key" -out "$WORK/$name.csr" 2> /dev/null
        openssl x509 -req -in "$WORK/$name.csr" -CA "$SMOKE_CERTS/ca.crt" -CAkey "$WORK/ca.key" \
            -CAcreateserial -days 1 -extfile <(printf 'subjectAltName=DNS:%s\n' "$name") \
            -out "$SMOKE_CERTS/$name.crt" 2> /dev/null
    done
    chmod 644 "$SMOKE_CERTS"/*
}

STACK_ARGS=()
up() { # <stack dir> <compose files...>
    local dir=$1
    shift
    STACK_ARGS=(--project-directory "$dir" --env-file "$dir/.env.example")
    for f in "$@"; do STACK_ARGS+=(-f "$f"); done
    "${compose[@]}" "${STACK_ARGS[@]}" up -d --wait --wait-timeout 300
}
down() {
    [ "${#STACK_ARGS[@]}" -gt 0 ] || return 0
    "${compose[@]}" "${STACK_ARGS[@]}" logs --no-color > "$WORK/logs.txt" 2>&1 || true
    "${compose[@]}" "${STACK_ARGS[@]}" down -v --remove-orphans > /dev/null 2>&1 || true
    STACK_ARGS=()
}
cleanup() {
    if [ "$fails" -gt 0 ] && [ -f "$WORK/logs.txt" ]; then tail -n 80 "$WORK/logs.txt"; fi
    down
    rm -rf "$WORK"
}
trap cleanup EXIT

# curl to <url> through the CA; prints the status, the body lands in $WORK/body
req() {
    curl -sS --max-time 30 --cacert "$SMOKE_CERTS/ca.crt" -o "$WORK/body" -w '%{http_code}' "$@" || true
}

# `up --wait` returns when the containers run; the services take a while longer. Poll <url> for up
# to 4 minutes until it is the API's JSON (mode api), or until anything but a gateway error
# answers (mode any: the planted control, whose requests never reach the API).
wait_ready() { # <mode> <url> [curl args...]
    local mode=$1 url=$2 code end=$((SECONDS + 240))
    shift 2
    while [ "$SECONDS" -lt "$end" ]; do
        code=$(req "$@" "$url")
        case "$mode:$code" in
            api:200) jq -e 'type == "object"' "$WORK/body" > /dev/null 2>&1 && return 0 ;;
            any:000 | any:502 | any:503 | any:504) ;;
            any:*) return 0 ;;
        esac
        sleep 5
    done
    echo "     not ready after 4 minutes: GET $url answered $code"
}

# csrf, then the login POST with Origin <origin>; <base> is what curl talks to
login() { # <label> <base> <origin> [curl args...]
    local label=$1 base=$2 origin=$3
    shift 3
    local jar="$WORK/jar" code token header
    rm -f "$jar"
    code=$(req -c "$jar" -b "$jar" "$@" "$base/api/session/csrf")
    if [ "$code" != 200 ]; then
        fail "$label: GET /api/session/csrf answered $code: $(head -c 300 "$WORK/body")"
        return
    fi
    token=$(jq -r .token "$WORK/body")
    header=$(jq -r .headerName "$WORK/body")
    code=$(req -c "$jar" -b "$jar" "$@" -X POST -H "Origin: $origin" -H "$header: $token" \
        -H 'Content-Type: application/json' --data '{"login":"smoke","token":"not-a-token"}' \
        "$base/api/session/login")
    if [ "$code" = 403 ] && grep -q "$CORS_REFUSAL" "$WORK/body"; then
        fail "$label: the login POST with Origin $origin answered 403 $CORS_REFUSAL"
    else
        pass "$label: the login POST with Origin $origin passed CORS ($code)"
    fi
}

# GET <url>: 200 and the API's JSON (Caddy's empty 200 for an unknown site is NOT the API)
api_info() { # <label> <url> [curl args...]
    local label=$1 url=$2 code
    shift 2
    code=$(req "$@" "$url")
    if [ "$code" = 200 ] && jq -e 'type == "object" and length > 0' "$WORK/body" > /dev/null 2>&1; then
        pass "$label: GET $url is the API's JSON"
        return 0
    fi
    echo "     $label: GET $url answered $code, $(wc -c < "$WORK/body") bytes: $(head -c 200 "$WORK/body")"
    return 1
}

# The web image's template with the /api location's Host swapped back to $http_host, mounted
# over the original: the planted control of the remote cases.
# shellcheck disable=SC2016  # the patterns name nginx's own $variables literally
control_template() { # <web image> <out>
    docker run --rm --entrypoint cat "$1" /etc/nginx/templates/default.conf.template \
        | sed 's|proxy_set_header Host \$proxy_host;|proxy_set_header Host $http_host;|' > "$2"
    if grep -q 'Host \$proxy_host' "$2" || ! grep -q 'Host \$http_host' "$2"; then
        fail "control: could not plant Host \$http_host into the template"
    fi
}

remote() { # <stack> <web service> <web image> <api host> <compose override> <web subnet>
    local stack=$1 web=$2 image=$3 api=$4 override=$5
    export SMOKE_API_HOST=$api SMOKE_REST_SUBNET=172.28.43.0/24 WEB_SUBNET=$6
    export API_UPSTREAM_URL="https://$api:8443" API_UPSTREAM_CA_DIR="$SMOKE_CERTS"
    export API_UPSTREAM_CA_FILE=/etc/cumba/upstream-ca/ca.crt
    certs "$api"
    up "$stack" "$stack/compose.remote-rest.yaml" "$override"
    wait_ready api http://127.0.0.1:8080/api/info
    api_info "$stack remote" http://127.0.0.1:8080/api/info || fail "$stack remote: /api/info is not the API"
    [ "$stack" = rule-editor ] && login "$stack remote" http://127.0.0.1:8080 http://localhost:8080 -H 'Host: localhost:8080'
    down
    # planted control: the same stack, Host $http_host - must NOT reach the API's named site
    control_template "$image" "$WORK/control.template"
    printf 'services:\n  %s:\n    volumes:\n      - %s:/etc/nginx/templates/default.conf.template:ro\n' \
        "$web" "$WORK/control.template" > "$WORK/control.yaml"
    up "$stack" "$stack/compose.remote-rest.yaml" "$override" "$WORK/control.yaml"
    wait_ready any http://127.0.0.1:8080/api/info
    if api_info "$stack control" http://127.0.0.1:8080/api/info; then
        fail "$stack control: Host \$http_host still reached the API - the smoke cannot see the defect"
    else
        pass "$stack control: Host \$http_host misses the Host-routing proxy, as it must"
    fi
    down
}

# The split shape (PLAN-rule-editor-split-origin SO5): the browser at SPA, the API at API.
split() {
    local spa=http://localhost:8080 api=https://editor-api.test:8443 code jar="$WORK/jar"
    local resolve=(--resolve editor-api.test:8443:127.0.0.1)
    export SMOKE_API_HOST=editor-api.test SMOKE_REST_SUBNET=172.28.43.0/24 WEB_SUBNET=172.28.41.0/24
    export SMOKE_SPA_ORIGIN=$spa API_BASE_URL=$api API_UPSTREAM_URL=$api
    export API_UPSTREAM_CA_DIR="$SMOKE_CERTS" API_UPSTREAM_CA_FILE=/etc/cumba/upstream-ca/ca.crt
    certs editor-api.test
    up rule-editor rule-editor/compose.split-origin.yaml "$SMOKE_DIR/remote-rest.rule-editor.yaml" \
        "$SMOKE_DIR/split-origin.rule-editor.yaml"
    wait_ready api "$api/api/info" "${resolve[@]}"
    # the web container: config.js and the CSP name the API's origin
    code=$(req http://127.0.0.1:8080/config.js)
    if [ "$code" = 200 ] && grep -qF "apiBaseUrl: \"$api\"" "$WORK/body"; then
        pass "split: config.js names $api"
    else
        fail "split: config.js answered $code: $(head -c 300 "$WORK/body")"
    fi
    if curl -sS --max-time 30 -D - -o /dev/null http://127.0.0.1:8080/ \
        | grep -i '^content-security-policy:' | grep -qF "connect-src 'self' $api;"; then
        pass "split: the page's CSP allows $api"
    else
        fail "split: the page's CSP lacks connect-src 'self' $api"
    fi
    # the preflight of a mutating request from the SPA's origin, answered with credentials
    code=$(req -D "$WORK/headers" "${resolve[@]}" -X OPTIONS -H "Origin: $spa" \
        -H 'Access-Control-Request-Method: POST' \
        -H 'Access-Control-Request-Headers: x-csrf-token,content-type' "$api/api/session/login")
    if [ "$code" = 200 ] && grep -qiF "access-control-allow-origin: $spa" "$WORK/headers" \
        && grep -qi '^access-control-allow-credentials: true' "$WORK/headers"; then
        pass "split: the preflight from $spa is answered with credentials"
    else
        fail "split: the preflight from $spa answered $code: $(tr -d '\r' < "$WORK/headers" | head -c 400)"
    fi
    # credentialed: csrf, then the login with the session cookie and the token - no 403 at all
    rm -f "$jar"
    code=$(req -D "$WORK/headers" -c "$jar" -b "$jar" "${resolve[@]}" -H "Origin: $spa" \
        "$api/api/session/csrf")
    if [ "$code" = 200 ] && grep -qiF "access-control-allow-origin: $spa" "$WORK/headers"; then
        pass "split: the credentialed csrf GET from $spa"
        local token header
        token=$(jq -r .token "$WORK/body")
        header=$(jq -r .headerName "$WORK/body")
        code=$(req -c "$jar" -b "$jar" "${resolve[@]}" -X POST -H "Origin: $spa" \
            -H "$header: $token" -H 'Content-Type: application/json' \
            --data '{"login":"smoke","token":"not-a-token"}' "$api/api/session/login")
        if [ "$code" = 403 ]; then
            fail "split: the login POST from $spa answered 403: $(head -c 300 "$WORK/body")"
        else
            pass "split: the login POST from $spa passed CORS and CSRF ($code)"
        fi
    else
        fail "split: the csrf GET from $spa answered $code: $(head -c 300 "$WORK/body")"
    fi
    # the /api fallback on the SPA's origin, through the web container and B
    api_info "split fallback" http://127.0.0.1:8080/api/info || fail "split fallback: /api/info is not the API"
    login "split fallback" http://127.0.0.1:8080 "$spa" -H 'Host: localhost:8080'
    # planted control: an origin the allow-list does not hold is refused
    code=$(req -D "$WORK/headers" "${resolve[@]}" -X OPTIONS -H 'Origin: https://evil.test' \
        -H 'Access-Control-Request-Method: POST' "$api/api/session/login")
    if [ "$code" = 403 ] && ! grep -qi '^access-control-allow-origin:' "$WORK/headers"; then
        pass "split control: the preflight from an unlisted origin is refused"
    else
        fail "split control: an unlisted origin's preflight answered $code - the smoke cannot see a missing allow-list"
    fi
}

# corej-web's split shape (PLAN-feature-rest-report-surface RS4): the browser at SPA, corej-rest at
# API, no credentials anywhere (corej-rest has no cookie).
corej_split() {
    local spa=http://localhost:8080 api=https://corej-api.test:8443 code session method
    local resolve=(--resolve corej-api.test:8443:127.0.0.1)
    export SMOKE_API_HOST=corej-api.test SMOKE_REST_SUBNET=172.28.43.0/24 WEB_SUBNET=172.28.42.0/24
    export SMOKE_SPA_ORIGIN=$spa API_BASE_URL=$api API_UPSTREAM_URL=$api
    export API_UPSTREAM_CA_DIR="$SMOKE_CERTS" API_UPSTREAM_CA_FILE=/etc/cumba/upstream-ca/ca.crt
    certs corej-api.test
    up corej-web corej-web/compose.split-origin.yaml "$SMOKE_DIR/remote-rest.corej-web.yaml" \
        "$SMOKE_DIR/split-origin.corej-web.yaml"
    wait_ready api "$api/api/info" "${resolve[@]}"
    # the web container: config.js and the CSP name the API's origin
    code=$(req http://127.0.0.1:8080/config.js)
    if [ "$code" = 200 ] && grep -qF "apiBaseUrl: \"$api\"" "$WORK/body"; then
        pass "corej split: config.js names $api"
    else
        fail "corej split: config.js answered $code: $(head -c 300 "$WORK/body")"
    fi
    if curl -sS --max-time 30 -D - -o /dev/null http://127.0.0.1:8080/ \
        | grep -i '^content-security-policy:' | grep -qF "connect-src 'self' $api;"; then
        pass "corej split: the page's CSP allows $api"
    else
        fail "corej split: the page's CSP lacks connect-src 'self' $api"
    fi
    # the preflights of the session rename (PATCH) and of a delete, answered without credentials
    for method in PATCH DELETE; do
        code=$(req -D "$WORK/headers" "${resolve[@]}" -X OPTIONS -H "Origin: $spa" \
            -H "Access-Control-Request-Method: $method" \
            -H 'Access-Control-Request-Headers: content-type' "$api/api/sessions/smoke")
        if [ "$code" = 200 ] && grep -qiF "access-control-allow-origin: $spa" "$WORK/headers" \
            && grep -qi "^access-control-allow-methods:.*$method" "$WORK/headers" \
            && ! grep -qi '^access-control-allow-credentials:' "$WORK/headers"; then
            pass "corej split: the $method preflight from $spa is answered, without credentials"
        else
            fail "corej split: the $method preflight from $spa answered $code: $(tr -d '\r' < "$WORK/headers" | head -c 400)"
        fi
    done
    # a session, then a JSON POST with the SPA's Origin straight to the API: CORS passes, the
    # request's own 400 (no rule package) answers
    code=$(req "${resolve[@]}" -X POST -H "Origin: $spa" "$api/api/sessions")
    session=$(jq -r '.sessionId // empty' "$WORK/body" 2> /dev/null || true)
    if [ "$code" = 201 ] && [ -n "$session" ]; then
        corej_json_post "corej split" "$api" "$session" "$spa" "${resolve[@]}"
        # the same through the web container's /api fallback (B, then corej-rest): the SPA's Origin
        # is cross-origin to corej-rest there too, so the allow-list must hold it
        api_info "corej split fallback" http://127.0.0.1:8080/api/info \
            || fail "corej split fallback: /api/info is not the API"
        corej_json_post "corej split fallback" http://127.0.0.1:8080 "$session" "$spa" \
            -H 'Host: localhost:8080'
    else
        fail "corej split: POST /api/sessions from $spa answered $code: $(head -c 300 "$WORK/body")"
    fi
    # planted control: an origin the allow-list does not hold is refused
    code=$(req -D "$WORK/headers" "${resolve[@]}" -X OPTIONS -H 'Origin: https://evil.test' \
        -H 'Access-Control-Request-Method: PATCH' "$api/api/sessions/smoke")
    if [ "$code" = 403 ] && ! grep -qi '^access-control-allow-origin:' "$WORK/headers"; then
        pass "corej split control: the preflight from an unlisted origin is refused"
    else
        fail "corej split control: an unlisted origin's preflight answered $code - the smoke cannot see a missing allow-list"
    fi
}

# A JSON POST of a check request naming no rule package, with Origin <origin>: CORS must pass and
# the service must answer its own deterministic 400 ("'rulesPackages' is required") - anything
# else (the CORS 403, a 502 from a proxy, a 500) fails (RV-O13-M-A L5).
corej_json_post() { # <label> <base> <session> <origin> [curl args...]
    local label=$1 base=$2 session=$3 origin=$4 code
    shift 4
    code=$(req "$@" -X POST -H "Origin: $origin" -H 'Content-Type: application/json' \
        --data '{"rulesPackages":[]}' "$base/api/sessions/$session/checks")
    if [ "$code" = 400 ] && grep -q "rulesPackages" "$WORK/body"; then
        pass "$label: the JSON POST with Origin $origin passed CORS (the service's own 400)"
    else
        fail "$label: the JSON POST with Origin $origin answered $code, not the service's 400: $(head -c 300 "$WORK/body")"
    fi
}

image_of() { # <stack> <service>: the image the stack's compose file resolves for the service
    "${compose[@]}" --project-directory "$1" --env-file "$1/.env.example" -f "$1/${3:-compose.yaml}" \
        config --format json | jq -r --arg s "$2" '.services[$s].image'
}

case "$case_" in
    rule-editor-tls)
        export SMOKE_HOST=editor.test SMOKE_WEB=rule-editor-web SMOKE_NET=editor
        certs editor.test
        up rule-editor rule-editor/compose.yaml "$SMOKE_DIR/tls-sidecar.yaml"
        wait_ready api https://editor.test:8443/api/info --resolve editor.test:8443:127.0.0.1
        login "rule-editor tls" https://editor.test:8443 https://editor.test:8443 \
            --resolve editor.test:8443:127.0.0.1
        ;;
    rule-editor-local)
        certs
        up rule-editor rule-editor/compose.yaml
        wait_ready api http://127.0.0.1:8080/api/info
        login "rule-editor local" http://127.0.0.1:8080 http://localhost:8080 -H 'Host: localhost:8080'
        ;;
    rule-editor-remote)
        certs
        remote rule-editor rule-editor-web \
            "$(image_of rule-editor rule-editor-web compose.remote-rest.yaml)" editor-api.test \
            "$SMOKE_DIR/remote-rest.rule-editor.yaml" 172.28.41.0/24
        ;;
    rule-editor-split)
        split
        ;;
    corej-web-tls)
        export SMOKE_HOST=corej.test SMOKE_WEB=corej-web SMOKE_NET=default
        certs corej.test
        up corej-web corej-web/compose.yaml "$SMOKE_DIR/tls-sidecar.yaml"
        wait_ready api https://corej.test:8443/api/info --resolve corej.test:8443:127.0.0.1
        code=$(req --resolve corej.test:8443:127.0.0.1 https://corej.test:8443/)
        if [ "$code" = 200 ]; then pass "corej-web tls: GET / ($code)"; else fail "corej-web tls: GET / answered $code"; fi
        api_info "corej-web tls" https://corej.test:8443/api/info --resolve corej.test:8443:127.0.0.1 \
            || fail "corej-web tls: /api/info is not the API"
        ;;
    corej-web-remote)
        certs
        remote corej-web corej-web "$(image_of corej-web corej-web compose.remote-rest.yaml)" \
            corej-api.test "$SMOKE_DIR/remote-rest.corej-web.yaml" 172.28.42.0/24
        ;;
    corej-web-split)
        corej_split
        ;;
    corej-rest)
        certs
        up corej-rest corej-rest/compose.yaml
        wait_ready api http://127.0.0.1:8080/api/info
        api_info "corej-rest" http://127.0.0.1:8080/api/info || fail "corej-rest: /api/info is not the API"
        ;;
    *)
        echo "unknown case: $case_" >&2
        exit 2
        ;;
esac
echo "smoke $case_: $fails failure(s)"
[ "$fails" -eq 0 ]
