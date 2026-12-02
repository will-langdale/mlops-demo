#!/usr/bin/env bash
set -euo pipefail
source "$(dirname -- "${BASH_SOURCE[0]}")/../bin/common.sh"
source "$(dirname -- "${BASH_SOURCE[0]}")/../bin/models.sh"

use_temp
name=lifecycle-$(date +%s)-$$
bundle=models/mlflow/artefacts/tiny-classifier/model
request=examples/huggingface/request.json
old_token=$(bin/token local)
uploaded=false
added_user=false

cleanup() {
    if [[ $uploaded == true ]]; then
        mlflow_json DELETE registered-models/delete "$(jq -cn --arg name "$name" '{name:$name}')" >/dev/null
    fi
    if [[ $added_user == true ]]; then
        bin/ministack s3 cp "$work/jwks.json" "$jwks_uri" --only-show-errors
        bin/platform restart
        rm -f -- "$demo_dir/users/$name.key"
    fi
    rm -rf -- "$work"
}
trap cleanup EXIT

infer() {
    local model=$1 token=$2 fixture=$3
    shift 3
    api -H "Authorization: Bearer $token" -H 'Content-Type: application/json' \
        --data-binary "@$fixture" "$@" "$gateway/local/inference/v2/models/$model/infer"
}

containers() {
    docker compose ps -q "$@" | sort
}

wait_for_version() {
    local version=$1 service
    for service in model-sync model-sync-2; do
        docker compose exec -T "$service" curl -fs --max-time 2 --retry 30 --retry-all-errors --retry-delay 1 \
            "http://127.0.0.1:8080/v2/models/$name/versions/$version/ready" </dev/null >/dev/null \
            || fail "$service did not load $name version $version"
    done
}

expect_version() {
    infer "$name" "$old_token" "$request" -f | jq -e --arg version "$1" \
        '.model_version == $version and any(.outputs[]; .name == "label" and .data == ["LABEL_0"])' >/dev/null
}

check_manifest() {
    local version=$1 uri
    bin/ministack s3 cp "$deployment_uri" "$work/manifest.json" --only-show-errors
    uri=$(jq -er --arg name "$name" --arg version "$version" '
        .[] | select(.name == $name and .version == $version and .alias == "champion") | .artifact_uri
    ' "$work/manifest.json") || fail "Expected $name version $version in the S3 deployment"
    [[ $uri == "$bucket/mlflow/"* ]] || fail "Expected artefacts in the shared bucket"
    bin/ministack s3api head-object --bucket "${bucket#s3://}" --key "${uri#"$bucket/"}/MLmodel" >/dev/null
}

# Controllers can reach local MLServer and S3 from their task network
for service in model-sync model-sync-2; do
    docker compose exec -T "$service" sh -c '! curl -s -o /dev/null --max-time 2 http://mlflow:5000/health' </dev/null \
        || fail "$service can reach MLflow from the inference network"
done

# Exercise the MLflow UI's alias operations through the registry API on both replicas
before=$(containers mlserver mlserver-2 envoy)
[[ $(wc -l <<<"$before") == 3 ]] || fail "Expected Envoy and both MLServer replicas to be running"
[[ -s $bundle/MLmodel ]] || just build-models
just upload-model "$name" "$bundle"
uploaded=true
[[ $(infer "$name" "$old_token" "$request" -o /dev/null -w '%{http_code}') == 404 ]]
set_champion_alias "$name" 1
wait_for_version 1
check_manifest 1
expect_version 1

# Both running replicas follow new versions and retirement
just upload-model "$name" "$bundle"
set_champion_alias "$name" 2
wait_for_version 2
check_manifest 2
expect_version 2
set_champion_alias "$name" 1
wait_for_version 1
check_manifest 1
expect_version 1
mlflow_json DELETE registered-models/alias "$(jq -cn --arg name "$name" '{name:$name, alias:"champion"}')" >/dev/null
for service in model-sync model-sync-2; do
    docker compose exec -T "$service" sh -c '
        for attempt in $(seq 1 30); do
            status=$(curl -sS -o /dev/null -w "%{http_code}" "http://127.0.0.1:8080/v2/models/$1/ready")
            [ "$status" = 404 ] && exit 0
            sleep 1
        done
        exit 1
    ' sh "$name" </dev/null
done
bin/ministack s3 cp "$deployment_uri" "$work/manifest.json" --only-show-errors
jq -e --arg name "$name" 'all(.[]; .name != $name)' "$work/manifest.json" >/dev/null
[[ $(infer "$name" "$old_token" "$request" -o /dev/null -w '%{http_code}') == 404 ]]
[[ $(containers mlserver mlserver-2 envoy) == "$before" ]]

# Access changes still take effect when Envoy reloads its local verification keys
bin/ministack s3 cp "$jwks_uri" "$work/jwks.json" --only-show-errors
just add-user "$name"
added_user=true
new_token=$(bin/token local "$name")
[[ $(infer tiny-regressor "$new_token" models/mlflow/request.json -o /dev/null -w '%{http_code}') == 401 ]]
envoy=$(containers envoy)
replicas=$(containers mlserver mlserver-2)
just restart
[[ $(containers envoy) != "$envoy" && $(containers mlserver mlserver-2) == "$replicas" ]]
infer tiny-regressor "$new_token" models/mlflow/request.json -f \
    | jq -e '.outputs[0].data == [20]' >/dev/null

cleanup
trap - EXIT
printf '%s\n' 'Live model addition, promotion, rollback and retirement passed on both replicas. Gateway restart passed.'
