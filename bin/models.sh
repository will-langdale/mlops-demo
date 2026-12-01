#!/usr/bin/env bash
# These functions use the MLflow URL and staging directory from common.sh
# shellcheck disable=SC2154

mlflow_api() {
    local endpoint=$1
    shift
    curl --fail-with-body -sS --max-time 60 "$@" "$mlflow/api/2.0/$endpoint"
}

mlflow_json() {
    local method=$1 endpoint=$2 payload=$3
    mlflow_api "mlflow/$endpoint" -X "$method" -H 'Content-Type: application/json' --data "$payload"
}

upload_model() {
    local name=$1 bundle=$2 run run_id uri path encoded result
    [[ -s $bundle/MLmodel && ! -L $bundle/MLmodel ]] || fail "Expected an MLmodel file in $bundle"
    find "$bundle" -type f -print0 >"$work/model-files" || return
    run=$(mlflow_json POST runs/create "$(jq -cn --arg name "$name" '{experiment_id:"0", run_name:$name}')") || return
    run_id=$(jq -er '.run.info.run_id' <<<"$run") || return
    uri=$(jq -er '.run.info.artifact_uri | select(startswith("mlflow-artifacts:/"))' <<<"$run") \
        || fail "MLflow did not provide a proxied artefact URI"

    # Each upload uses a fresh run so previously registered artefacts stay immutable
    while IFS= read -r -d '' path; do
        encoded=$(jq -rn --arg path "${path#"$bundle/"}" '$path | split("/") | map(@uri) | join("/")') || return
        mlflow_api "mlflow-artifacts/artifacts/${uri#mlflow-artifacts:/}/$encoded" --upload-file "$path" >/dev/null || return
    done <"$work/model-files"
    mlflow_json POST runs/update "$(jq -cn --arg id "$run_id" '{run_id:$id, status:"FINISHED"}')" >/dev/null || return

    if ! result=$(mlflow_json POST registered-models/create "$(jq -cn --arg name "$name" '{name:$name}')" 2>/dev/null); then
        [[ $(jq -r '.error_code // empty' <<<"$result") == RESOURCE_ALREADY_EXISTS ]] \
            || fail "Could not register $name in MLflow $result"
    fi
    # Register only after every file has reached MLflow
    result=$(mlflow_json POST model-versions/create "$(jq -cn --arg name "$name" --arg run "$run_id" --arg uri "$uri" \
        '{name:$name, run_id:$run, source:$uri}')") || return
    jq -er '.model_version.version' <<<"$result"
}

set_production_alias() {
    mlflow_json POST registered-models/alias "$(jq -cn --arg name "$1" --arg version "$2" \
        '{name:$name, version:$version, alias:"production"}')" >/dev/null
    printf 'Set production alias for %s version %s\n' "$1" "$2" >&2
}
