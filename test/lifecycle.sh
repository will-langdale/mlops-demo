#!/usr/bin/env bash
set -euo pipefail
source "$(dirname -- "${BASH_SOURCE[0]}")/../bin/common.sh"
source "$(dirname -- "${BASH_SOURCE[0]}")/../bin/release.sh"

use_temp
get_desired
jq -e '
    .models["tiny-regressor"].settings.parameters.version == "1" and
    .models["tiny-classifier"].settings.parameters.version == "1"
' "$work/desired.json" >/dev/null || fail "Start with the default demo configuration"
cache=
cleanup() {
    local result=$?
    set +e
    if [[ -n $cache && -d $work/cached-bundle && ! -d $cache ]]; then
        mv "$work/cached-bundle" "$cache"
    fi
    if ((result != 0)); then
        put_desired "$work/desired.json" && bin/demo apply
    fi
    rm -rf -- "$work"
    exit "$result"
}
trap cleanup EXIT

# Demo behaviour
# Exercise live updates with the container engine unavailable
mkdir "$work/commands"
cat >"$work/commands/docker" <<'EOF'
#!/bin/sh
echo "Live lifecycle commands must run without Docker" >&2
touch "$DOCKER_CALL_LOG"
exit 1
EOF
chmod +x "$work/commands/docker"
ln -s docker "$work/commands/docker-compose"
export DOCKER_CALL_LOG="$work/docker-called"
export PATH="$work/commands:$PATH"

request=models/mlflow/request.json
model=/v2/models/tiny-regressor
token=$(bin/token local)
extra_token=$(sign_token "$demo_dir/signing.key" demo urn:mlops-demo:lifecycle demo-lifecycle "$(($(date +%s) + 300))")

status() {
    local expected=$1 actual
    shift
    actual=$(api -o "$work/response" -w '%{http_code}' -H 'Content-Type: application/json' \
        --data-binary "@$request" "$@" "$gateway/local/inference$model/infer")
    if [[ $actual != "$expected" ]]; then
        cat "$work/response" >&2
        fail "Expected HTTP $expected but received $actual"
    fi
}

authenticated_status() {
    status "$1" -H "Authorization: Bearer $token"
}

expect_worker_version() {
    local worker actual
    for worker in "${workers[@]}"; do
        actual=$(curl -sS --max-time 3 -o /dev/null -w '%{http_code}' "$worker$model/versions/$1/ready")
        [[ $actual == "$2" ]] || fail "$worker version $1 returned HTTP $actual"
    done
}

# Demo behaviour
# A new model version and JWT issuer become visible only after apply
mkdir "$work/bundle"
s3 s3 cp "$bucket/models/tiny-regressor/1/" "$work/bundle/" --recursive --exclude SHA256SUMS --only-show-errors
jq '.models["tiny-regressor"].settings' "$work/desired.json" >"$work/bundle/model-settings.json"
bin/add-model tiny-regressor 2 "$work/bundle" "$request"
bin/add-jwt-issuer lifecycle urn:mlops-demo:lifecycle demo-lifecycle "$demo_dir/public.jwks"
status 401 -H "Authorization: Bearer $extra_token"
expect_worker_version 2 404
bin/demo apply
status 401
status 200 -H "Authorization: Bearer $extra_token"
authenticated_status 200
jq -e '.model_version == "2" and .outputs[0].data == [20]' "$work/response" >/dev/null
expect_worker_version 2 200
expect_worker_version 1 404

# Demo behaviour
# Retirement removes the route and both worker registrations while preserving S3 artefacts
bin/retire-model tiny-regressor
authenticated_status 200
bin/demo apply
authenticated_status 404
expect_worker_version 2 404
s3 s3api head-object --bucket "${bucket#s3://}" --key models/tiny-regressor/2/SHA256SUMS >/dev/null
s3 s3 cp "$bucket/config/desired.json" "$work/retired.json" --only-show-errors

# Demo behaviour
# An incomplete snapshot must leave the running containers in place
jq '.models["tiny-regressor"].settings.parameters.version = "missing"' "$work/desired.json" >"$work/broken.json"
put_desired "$work/broken.json"
if bin/demo apply; then
    fail "An incomplete S3 snapshot was accepted"
fi
authenticated_status 404

# Demo behaviour
# A load failure restores the last successful snapshot
bin_model=missing.InvalidRuntime
jq --arg implementation "$bin_model" '.models["tiny-classifier"].settings.implementation = $implementation' \
    "$work/retired.json" >"$work/broken.json"
put_desired "$work/broken.json"
if bin/demo apply; then
    fail "An invalid runtime started successfully"
fi
authenticated_status 404

# Demo behaviour
# A failure after both workers load a model and Envoy changes trust rolls back both
jq --slurpfile original "$work/desired.json" '
    .models["tiny-regressor"] = $original[0].models["tiny-regressor"]
    | .remote_audience = "invalid-rollout-audience"
' "$work/retired.json" >"$work/broken.json"
put_desired "$work/broken.json"
if bin/demo apply; then
    fail "The gateway accepted an invalid token audience"
fi
expect_worker_version 1 404
authenticated_status 404
api -f -H "Authorization: Bearer $(bin/token remote)" -H 'Content-Type: application/json' \
    --data-binary @examples/huggingface/request.json \
    "$gateway/remote/inference/v2/models/tiny-classifier/infer" >/dev/null

# Demo behaviour
# Republishing the original desired state restores the model and fetches a missing local bundle
digest=$(jq -er '.models["tiny-classifier"].manifest_sha256' "$work/desired.json")
cache="$runtime/bundles/$digest"
mv "$cache" "$work/cached-bundle"
put_desired "$work/desired.json"
bin/demo apply
[[ -s $cache/config.json ]] || fail "The missing model bundle was not recovered from S3"
token=$(bin/token local)
authenticated_status 200
expect_worker_version 1 200
[[ ! -e $DOCKER_CALL_LOG ]] || fail "A lifecycle command attempted to use Docker"
printf '%s\n' 'Live publication, JWT trust, retirement, rollback and S3 recovery passed without Docker commands.'
