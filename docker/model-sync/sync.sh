#!/bin/sh
# shellcheck shell=dash
set -eu

repository=/runtime/models
mlserver=http://127.0.0.1:8080/v2
desired=/tmp/production-models
health=/tmp/health

list_production() {
    local page token=''
    : >"$desired"
    while :; do
        page=$(curl -fsS --max-time 5 -G \
            --data-urlencode "page_token=$token" \
            "$MLFLOW_TRACKING_URI/api/2.0/mlflow/registered-models/search") || return 1
        jq -r '(.registered_models // [])[] | .name as $name
            | select($name | test("^[a-z0-9][a-z0-9_-]*$"))
            | .aliases[]? | select(.alias == "production")
            | .version | tostring | select(test("^[1-9][0-9]*$"))
            | "\($name) \(.)"' <<EOF >>"$desired" || return 1
$page
EOF
        token=$(
            jq -r '.next_page_token // empty' <<EOF
$page
EOF
        ) || return 1
        [ -n "$token" ] || return 0
    done
}

load_model() {
    local name=$1 version=$2 settings previous ready
    settings=$repository/$name/model-settings.json
    ready=$mlserver/models/$name/versions/$version/ready
    if [ -f "$settings" ] && curl -fs --max-time 2 "$ready" >/dev/null; then
        return 0
    fi

    mkdir -p "${settings%/*}" || return 1
    previous=''
    if [ -f "$settings" ]; then
        previous=$(cat "$settings") || return 1
    fi
    jq -n --arg name "$name" --arg version "$version" '{
        name: $name, implementation: "mlserver_mlflow.MLflowRuntime",
        parameters: {uri: ("models:/" + $name + "/" + $version), version: $version}
    }' >"$settings.next" && mv "$settings.next" "$settings" || return 1

    # MLServer fetches and loads the exact version through its native runtime
    if curl -fsS --max-time 90 -X POST "$mlserver/repository/models/$name/load" >/dev/null \
        && curl -fsS --max-time 2 "$ready" >/dev/null; then
        printf 'Loaded %s version %s\n' "$name" "$version"
        return 0
    fi
    if [ -n "$previous" ]; then
        printf '%s\n' "$previous" >"$settings.next" && mv "$settings.next" "$settings"
    else
        rm -f "$settings"
    fi
    return 1
}

sync_models() {
    local name version settings status ready=true
    # Only retire models after a complete registry read
    list_production || return 1
    while read -r name version; do
        load_model "$name" "$version" || ready=false
    done <"$desired"
    for settings in "$repository"/*/model-settings.json; do
        [ -f "$settings" ] || continue
        name=${settings%/*}
        name=${name##*/}
        if grep -q "^$name " "$desired"; then
            continue
        fi
        status=$(curl -sS --max-time 5 -o /dev/null -w '%{http_code}' \
            -X POST "$mlserver/repository/models/$name/unload") || return 1
        case "$status" in
            200 | 404) rm "$settings" && printf 'Retired %s\n' "$name" || return 1 ;;
            *) return 1 ;;
        esac
    done
    [ "$ready" = true ]
}

mkdir -p "$health"
rm -f "$health/ready"
busybox-extras httpd -p 8090 -h "$health"
trap 'exit 0' INT TERM
while :; do
    if curl -fs --max-time 2 "$mlserver/health/live" >/dev/null; then
        # Once the task has started serving, a failed poll leaves its current models available
        if sync_models; then
            touch "$health/ready"
        else
            printf 'Model sync failed, retrying\n' >&2
        fi
    else
        rm -f "$health/ready"
    fi
    sleep 2
done
