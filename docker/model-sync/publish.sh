#!/bin/sh
# shellcheck shell=dash
set -eu

registry=$MLFLOW_TRACKING_URI/api/2.0/mlflow
artefacts=s3://$S3_BUCKET/mlflow/
deployment=s3://$S3_BUCKET/deployment/$DEPLOY_ENV/manifest.json
champions=/tmp/champions
manifest=/tmp/manifest.json
published=/tmp/published.json

list_champions() {
    local page token=''
    : >"$champions"
    while :; do
        page=$(curl -fsS --max-time 5 -G --data-urlencode "page_token=$token" \
            "$registry/registered-models/search") || return 1
        printf '%s\n' "$page" | jq -r '(.registered_models // [])[] | .name as $name
            | select($name | test("^[a-z0-9][a-z0-9_-]*$"))
            | .aliases[]? | select(.alias == "champion")
            | .version | tostring | select(test("^[1-9][0-9]*$"))
            | "\($name) \(.)"' >>"$champions" || return 1
        token=$(printf '%s\n' "$page" | jq -r '.next_page_token // empty') || return 1
        [ -n "$token" ] || return 0
    done
}

publish() {
    local name version response uri
    list_champions || return 1
    : >"$manifest.entries"
    while read -r name version; do
        response=$(curl -fsS --max-time 5 -G --data-urlencode "name=$name" --data-urlencode "version=$version" \
            "$registry/model-versions/get-download-uri") || return 1
        uri=$(printf '%s\n' "$response" | jq -er '.artifact_uri | select(type == "string")') || return 1
        # Resolve the registry proxy URI to its backing prefix in the shared bucket
        case "$uri" in
            mlflow-artifacts:/*) uri=$artefacts${uri#mlflow-artifacts:/} ;;
        esac
        case "$uri" in
            "$artefacts"?*) ;;
            *)
                printf 'No shared S3 artefacts for %s version %s\n' "$name" "$version" >&2
                return 1
                ;;
        esac
        jq -cn --arg name "$name" --arg version "$version" --arg uri "$uri" \
            '{name:$name, version:$version, alias:"champion", artifact_uri:$uri}' >>"$manifest.entries" || return 1
    done <"$champions"

    # One S3 object carries the complete desired state, including alias removals
    jq -cs 'sort_by(.name)' "$manifest.entries" >"$manifest" || return 1
    if ! cmp -s "$published" "$manifest"; then
        aws s3 cp "$manifest" "$deployment" --only-show-errors --content-type application/json || return 1
        mv "$manifest" "$published" || return 1
        printf 'Published %s\n' "$deployment"
    fi
}

trap 'exit 0' INT TERM
while :; do
    if ! publish; then
        printf 'Deployment publication failed, retrying\n' >&2
    fi
    sleep 2
done
