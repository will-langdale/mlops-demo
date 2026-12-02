#!/bin/sh
# shellcheck shell=dash
set -eu

repository=/runtime/models
mlserver=http://127.0.0.1:8080/v2
artefacts=s3://$S3_BUCKET/mlflow/
deployment=s3://$S3_BUCKET/deployment/$DEPLOY_ENV/manifest.json
desired=/tmp/desired-models
health=/tmp/health

read_manifest() {
    aws s3 cp "$deployment" /tmp/manifest.json --only-show-errors || return 1
    jq -rs --arg prefix "$artefacts" '
        def valid:
            all(.[]; .alias == "champion"
                and (.name | test("^[a-z0-9][a-z0-9_-]*\\z"))
                and (.version | test("^[1-9][0-9]*\\z"))
                and (.artifact_uri | startswith($prefix) and length > ($prefix | length)
                    and (test("[[:cntrl:]\\\\]") | not)))
            and (map(.name) | length == (unique | length));
        if length == 1 and (.[0] | type == "array" and valid) then
            .[0][] | [.name, .version, .artifact_uri] | @tsv
        else
            error("Invalid deployment manifest")
        end
    ' /tmp/manifest.json >"$desired"
}

load_model() {
    local name=$1 version=$2 uri=$3 directory settings ready digest bundle old
    directory=$repository/$name
    settings=$directory/model-settings.json
    ready=$mlserver/models/$name/versions/$version/ready
    digest=$(printf '%s' "$uri" | sha256sum) || return 1
    # Hide bundles from MLServer's recursive settings discovery
    bundle=$directory/.artefacts-$version-${digest%% *}
    mkdir -p "$directory" || return 1
    jq -n --arg name "$name" --arg version "$version" --arg path "$bundle" '{
        name: $name, implementation: "mlserver_mlflow.MLflowRuntime",
        parameters: {uri: $path, version: $version}
    }' >"$settings.next" || return 1

    if cmp -s "$settings.next" "$settings" && curl -fs --max-time 2 "$ready" >/dev/null; then
        return 0
    fi

    # Stage a complete bundle before publishing settings to the local repository
    if [ ! -s "$bundle/MLmodel" ]; then
        rm -rf "$directory/.download" "$bundle" || return 1
        aws s3 cp "${uri%/}/" "$directory/.download/" --recursive --only-show-errors || return 1
        [ -s "$directory/.download/MLmodel" ] || return 1
        mv "$directory/.download" "$bundle" || return 1
    fi

    rm -f "$settings.previous" || return 1
    if [ -f "$settings" ]; then
        cp "$settings" "$settings.previous" || return 1
    fi
    mv "$settings.next" "$settings" || return 1
    if curl -fsS --max-time 90 -X POST "$mlserver/repository/models/$name/load" >/dev/null \
        && curl -fsS --max-time 2 "$ready" >/dev/null; then
        rm -f "$settings.previous" || return 1
        for old in "$directory"/.artefacts-*; do
            [ "$old" = "$bundle" ] || rm -rf "$old" || return 1
        done
        printf 'Loaded %s version %s\n' "$name" "$version"
        return 0
    fi
    if [ -f "$settings.previous" ]; then
        mv "$settings.previous" "$settings"
    else
        rm -f "$settings"
    fi
    return 1
}

sync_models() {
    local name version uri settings status ready=true tab
    # Missing or invalid S3 data leaves the current serving state in place
    read_manifest || return 1
    tab=$(printf '\t')
    while IFS="$tab" read -r name version uri; do
        load_model "$name" "$version" "$uri" || ready=false
    done <"$desired"
    for settings in "$repository"/*/model-settings.json; do
        [ -f "$settings" ] || continue
        name=${settings%/*}
        name=${name##*/}
        if grep -q "^$name$tab" "$desired"; then
            continue
        fi
        status=$(curl -sS --max-time 5 -o /dev/null -w '%{http_code}' \
            -X POST "$mlserver/repository/models/$name/unload") || return 1
        case "$status" in
            200 | 404) rm -rf "${settings%/*}" && printf 'Retired %s\n' "$name" || return 1 ;;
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
