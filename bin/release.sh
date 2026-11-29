#!/usr/bin/env bash

# shellcheck disable=SC2154
bucket=${bucket:?Source common.sh before release.sh}

# Demo support
# The operator stages files in a local directory which the serving processes read
runtime=$(realpath -m "${RUNTIME_DIR:-$demo_dir/runtime}")
serving_runtime=${SERVING_RUNTIME_DIR:-/runtime}
envoy_admin=${ENVOY_ADMIN_URL:-http://127.0.0.1:19901}
# shellcheck disable=SC2034
read -r -a workers <<<"${MLSERVER_URLS:-http://127.0.0.1:18081 http://127.0.0.1:18082}"

point_to() {
    [[ -d $1 ]] && ln -sfn "releases/${1##*/}" "$2.next" && mv -fT "$2.next" "$2"
}

write_xds() {
    local digest
    digest=$(jq -cS . "$1" | sha256sum) || return
    if [ "$(jq -r .version_info "$2" 2>/dev/null || true)" = "${digest%% *}" ]; then
        return 0
    fi
    jq -S --arg version "${digest%% *}" '.version_info = $version' "$1" >"$2.next" \
        && mv -f "$2.next" "$2"
}

render_envoy() {
    jq -eS --arg kind "$1" --arg runtime "$serving_runtime" \
        --slurpfile platform "$runtime/platform.json" -f config/gateway.jq "$2" >"$3"
}

new_release() {
    local directory
    mkdir -p "$runtime/releases" || return
    directory=$(mktemp -d "$runtime/releases/release.XXXXXXXX") || return
    chmod 755 "$directory" && mkdir "$directory/mlserver" && printf '%s\n' "$directory"
}

prune_releases() {
    local directory committed
    committed=$(readlink -f "$runtime/committed") || return
    for directory in "$runtime/releases/"release.*; do
        if [[ -d $directory && $directory != "$committed" ]]; then
            rm -rf "$directory"
        fi
    done
}

stage_snapshot() {
    local stage=$1 name version model expected actual bundle
    mkdir -p "$runtime/bundles"
    s3 s3 cp "$bucket/config/desired.json" "$work/desired.json" --only-show-errors
    # The older seed stored the remote audience alongside the identity provider settings
    jq -eS '
        {models, jwt_issuers, remote_audience:(.remote_audience // .oidc.audience)}
        | select(
            (.jwt_issuers | type == "object") and
            (.remote_audience | type == "string" and length > 0) and
            (.models | type == "object" and all(to_entries[];
                (.key | test("^[a-z0-9][a-z0-9_-]*$")) and
                (.value.settings.parameters.version | test("^[A-Za-z0-9][A-Za-z0-9_.-]*$"))))
          )
    ' "$work/desired.json" >"$stage/desired.json" || fail "Invalid desired model or JWT configuration in S3"
    render_envoy listener "$stage/desired.json" "$stage/lds.json"
    jq -r '.models | keys[]' "$stage/desired.json" >"$stage/models"

    # Demo behaviour
    # Verify complete bundles from S3 and give loaded models stable local artefact paths
    while IFS= read -r name; do
        version=$(jq -er --arg name "$name" '.models[$name].settings.parameters.version' "$stage/desired.json")
        model="$stage/mlserver/$name"
        mkdir "$model" "$stage/download"
        s3 s3 cp "$bucket/models/$name/$version/" "$stage/download/" --recursive --only-show-errors
        expected=$(jq -er --arg name "$name" '
            .models[$name].manifest_sha256 | select(test("^[a-f0-9]{64}$"))
        ' "$stage/desired.json")
        actual=$(sha256sum "$stage/download/SHA256SUMS")
        [ "${actual%% *}" = "$expected" ]
        mv "$stage/download/SHA256SUMS" "$stage/checksums"
        (
            cd "$stage/download" || exit
            find . -type f | LC_ALL=C sort | xargs -r sha256sum >"$stage/downloaded"
        )
        cmp "$stage/checksums" "$stage/downloaded"
        bundle="$runtime/bundles/$expected"
        if [ -d "$bundle" ]; then
            rm -r "$stage/download"
        else
            mv "$stage/download" "$bundle"
        fi
        jq -eS --arg name "$name" --arg bundle "$serving_runtime/bundles/$expected" '
            .models[$name].settings | select(.name == $name)
            | (.parameters.uri // "") as $uri
            | ($uri | sub("^file:(//[^/]*)?";"")) as $path
            | if ($path | startswith("/")) or
                 ($path == $uri and ($uri | test("^[A-Za-z][A-Za-z0-9+.-]*:"))) then .
              elif $path == "" then .parameters.uri = $bundle
              else .parameters.uri = ($bundle + "/" + $path) end
        ' "$stage/desired.json" >"$model/model-settings.json"
        jq -e --arg name "$name" '.models[$name].request | select(.inputs | type == "array")' \
            "$stage/desired.json" >"$model/probe.json"
    done <"$stage/models"
    rm -f "$stage/checksums" "$stage/downloaded"
}

wait_for_worker() {
    local _
    for _ in $(seq 1 60); do
        if curl -fsS --max-time 2 "$1/v2/health/live" >/dev/null 2>&1; then
            return 0
        fi
        sleep 1
    done
    echo "Worker ${1#http://} did not become live" >&2
    return 1
}

probe_model() {
    local base=$1 model=$2 version=$3 name
    name=${model##*/}
    curl -fsS --max-time 3 "$base/v2/models/$name/versions/$version/ready" >/dev/null || return
    curl -fsS --max-time 5 -H 'Content-Type: application/json' \
        --data-binary "@$model/probe.json" "$base/v2/models/$name/infer" \
        | jq -e --arg name "$name" --arg version "$version" \
            'select(.model_name == $name and .model_version == $version and (.outputs | length > 0)) |
             {model_name, model_version}'
}

update_worker() {
    local target=$1 source=$2 base=$3 name model version
    wait_for_worker "$base" || return
    while IFS= read -r name; do
        model="$target/mlserver/$name"
        version=$(jq -er '.parameters.version' "$model/model-settings.json") || return
        if [ -n "$source" ] && {
            ! cmp -s "$model/model-settings.json" "$source/mlserver/$name/model-settings.json" \
                || ! curl -fsS --max-time 3 "$base/v2/models/$name/versions/$version/ready" >/dev/null 2>&1
        }; then
            printf 'Loading %s version %s on %s\n' "$name" "$version" "$base"
            curl -fsS --max-time 90 -X POST "$base/v2/repository/models/$name/load" >/dev/null || return
        fi
        probe_model "$base" "$model" "$version" || return
    done <"$target/models"
}

retire_models() {
    local target=$1 source=$2 base=$3 name status
    while IFS= read -r name; do
        if [ ! -d "$target/mlserver/$name" ]; then
            status=$(curl -sS --max-time 90 -o /dev/null -w '%{http_code}' \
                -X POST "$base/v2/repository/models/$name/unload") || return
            case "$status" in
                200 | 404) ;;
                *)
                    echo "Unloading $name on $base returned HTTP $status" >&2
                    return 1
                    ;;
            esac
            status=$(curl -sS --max-time 3 -o /dev/null -w '%{http_code}' "$base/v2/models/$name/ready") || return
            [ "$status" = 404 ] || return 1
        fi
    done <"$source/models"
    curl -fsS --max-time 3 "$base/v2/health/ready" >/dev/null
}

update_gateway() {
    local expected="$runtime/xds/lds.json" version _
    write_xds "$1/lds.json" "$expected" || return
    version=$(jq -er .version_info "$expected") || return
    for _ in $(seq 1 30); do
        if curl -fsS --max-time 2 "$envoy_admin/config_dump" 2>/dev/null \
            | jq -e --arg version "$version" '
                any(.configs[]; .version_info == $version and
                    any(.dynamic_listeners[]?; .name == "https" and .active_state and (.warming_state | not)))
            ' >/dev/null; then
            return 0
        fi
        sleep 1
    done
    echo "Envoy did not activate the expected listener configuration" >&2
    return 1
}

lock_rollout() {
    mkdir -p "$runtime"
    exec 9>"$runtime/apply.lock"
    flock -n 9 || fail "A serving rollout is already in progress"
}
