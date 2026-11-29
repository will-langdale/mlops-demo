#!/usr/bin/env bash
set -euo pipefail
source "$(dirname -- "${BASH_SOURCE[0]}")/../bin/common.sh"

use_temp
get_desired
jq -e '
    .models["tiny-regressor"].settings.parameters.version == "1" and
    .models["tiny-classifier"].settings.parameters.version == "1" and
    (.services | has("demo-copy") or has("demo-slow") | not)
' "$work/desired.json" >/dev/null || fail "Start with the default demo configuration"
slow=
cleanup() {
    local result=$?
    set +e
    if ((result != 0)); then
        put_desired "$work/desired.json" && bin/demo apply
    fi
    if [[ -n $slow ]]; then
        docker rm -f "$slow" >/dev/null
    fi
    rm -rf -- "$work"
    exit "$result"
}
trap cleanup EXIT

request=models/mlflow/request.json
model=/v2/models/tiny-regressor
token=$(bin/token local)
extra_token=$(sign_token "$demo_dir/signing.key" demo urn:mlops-demo:lifecycle demo-lifecycle "$(($(date +%s) + 300))")

status() {
    local expected=$1 path=$2 actual
    shift 2
    actual=$(api -o "$work/response" -w '%{http_code}' -H 'Content-Type: application/json' \
        --data-binary "@$request" "$@" "$gateway/local/$path$model/infer")
    if [[ $actual != "$expected" ]]; then
        cat "$work/response" >&2
        fail "Expected HTTP $expected for $path but received $actual"
    fi
}

authenticated_status() {
    status "$1" "$2" -H "Authorization: Bearer $token"
}

expect_worker_version() {
    local worker actual
    for worker in worker-a worker-b; do
        actual=$(compose run --rm --no-deps -T --entrypoint curl sync -sS --max-time 3 \
            -o /dev/null -w '%{http_code}' "http://$worker:8080$model/versions/$1/ready")
        [[ $actual == "$2" ]] || fail "$worker version $1 returned HTTP $actual"
    done
}

# Demo behaviour
# A new service and a new version become visible only after apply
mkdir "$work/bundle"
s3 s3 cp "$bucket/models/tiny-regressor/1/" "$work/bundle/" --recursive --exclude SHA256SUMS --only-show-errors
jq '.models["tiny-regressor"].settings' "$work/desired.json" >"$work/bundle/model-settings.json"
bin/add-service demo-copy worker-a:8080
bin/add-model tiny-regressor 2 "$work/bundle" "$request"
bin/add-jwt-issuer lifecycle urn:mlops-demo:lifecycle demo-lifecycle "$demo_dir/public.jwks"
authenticated_status 404 demo-copy
status 401 inference -H "Authorization: Bearer $extra_token"
expect_worker_version 2 404
bin/demo apply
status 401 demo-copy
status 200 inference -H "Authorization: Bearer $extra_token"
authenticated_status 200 demo-copy
jq -e '.model_version == "2" and .outputs[0].data == [20]' "$work/response" >/dev/null
expect_worker_version 2 200
expect_worker_version 1 404

# Demo support
# An isolated test backend accepts the request and waits past Envoy's upstream timeout
network=$(docker inspect "$(compose ps -q worker-a)" --format '{{range $name, $_ := .NetworkSettings.Networks}}{{$name}}{{end}}')
slow=$(docker run -d --network "$network" --network-alias demo-slow --entrypoint /bin/sh mlops-demo-sync -c \
    'mkfifo /tmp/response; sleep 300 >/tmp/response & nc -l -p 8080 </tmp/response')
bin/add-service demo-slow demo-slow:8080
bin/demo apply
authenticated_status 504 demo-slow
grep -qi 'upstream request timeout' "$work/response"

# Demo behaviour
# Retirement removes the route and both worker registrations while preserving S3 artefacts
bin/retire-model tiny-regressor
authenticated_status 200 inference
bin/demo apply
authenticated_status 404 inference
expect_worker_version 2 404
s3 s3api head-object --bucket "${bucket#s3://}" --key models/tiny-regressor/2/SHA256SUMS >/dev/null

# Demo behaviour
# An incomplete snapshot must leave the running containers in place
containers=$(compose ps -q envoy worker-a worker-b)
jq '.models["tiny-regressor"].settings.parameters.version = "missing"' "$work/desired.json" >"$work/broken.json"
put_desired "$work/broken.json"
if bin/demo apply; then
    fail "An incomplete S3 snapshot was accepted"
fi
[[ $(compose ps -q envoy worker-a worker-b) == "$containers" ]] || fail "Serving restarted before validation"

# Demo behaviour
# A load failure exits unsuccessfully and the previous ready snapshot remains recoverable
bin_model=missing.InvalidRuntime
jq --arg implementation "$bin_model" '.models["tiny-classifier"].settings.implementation = $implementation' \
    "$work/desired.json" >"$work/broken.json"
put_desired "$work/broken.json"
if bin/demo apply; then
    fail "An invalid runtime started successfully"
fi
bin/demo restore
authenticated_status 404 inference

# Demo behaviour
# Recreating the serving volume restores model artefacts and routes from S3
put_desired "$work/desired.json"
runtime_volume=$(docker inspect "$(compose ps -q worker-a)" \
    --format '{{range .Mounts}}{{if eq .Destination "/runtime"}}{{.Name}}{{end}}{{end}}')
[[ -n $runtime_volume ]] || fail "Runtime volume was not found"
compose rm --stop --force envoy worker-a worker-b
docker volume rm "$runtime_volume"
bin/demo apply
token=$(bin/token local)
authenticated_status 200 inference
expect_worker_version 1 200
printf '%s\n' 'Service registration, publication, retirement, timeout and S3 recovery passed.'
