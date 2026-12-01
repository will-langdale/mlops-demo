#!/usr/bin/env bash
set -euo pipefail
source "$(dirname -- "${BASH_SOURCE[0]}")/../bin/common.sh"

use_temp
name=lifecycle-$$
jwks=$serving/jwks.json
bin/ministack s3 cp "$jwks" "$work/jwks.json" --only-show-errors

cleanup() {
    bin/ministack s3 cp "$work/jwks.json" "$jwks" --only-show-errors \
        && just retire-model "$name" \
        && bin/ministack s3 rm "$bucket/bundles/$name/" --recursive --only-show-errors \
        && bin/platform restart || return
    rm -rf -- "$work"
    rm -f -- "$demo_dir/users/$name.key"
}
trap cleanup EXIT

infer() {
    local model=$1 token=$2
    shift 2
    api -H "Authorization: Bearer $token" -H 'Content-Type: application/json' \
        --data-binary @models/mlflow/request.json "$@" "$gateway/local/inference/v2/models/$model/infer"
}

bundle=models/mlflow/artefacts/tiny-regressor
if [[ ! -s $bundle/model-settings.json ]]; then
    just build-models
fi
cp -R "$bundle" "$work/model"
jq --arg name "$name" '.name = $name' "$bundle/model-settings.json" >"$work/model/model-settings.json"

# Upload a bundle for later use, then select it and add a user before restarting
just upload-model "$name" 2 "$work/model"
if bin/ministack s3api head-object --bucket "${bucket#s3://}" --key "serving/mlserver/$name/model-settings.json" >/dev/null 2>&1; then
    fail "Upload enabled the model"
fi
just enable-model "$name" 2
just add-user "$name"
old_token=$(bin/token local)
new_token=$(bin/token local "$name")
[[ $(infer "$name" "$old_token" -o /dev/null -w '%{http_code}') == 404 ]]
[[ $(infer tiny-regressor "$new_token" -o /dev/null -w '%{http_code}') == 401 ]]

# Restart all three containers and check the selected version and new credentials
before=$(docker compose ps -q envoy mlserver | sort)
bin/platform restart
after=$(docker compose ps -q envoy mlserver | sort)
[[ $(wc -l <<<"$before") == 3 && $(wc -l <<<"$after") == 3 && -z $(comm -12 <(printf '%s\n' "$before") <(printf '%s\n' "$after")) ]] \
    || fail "Expected Envoy and both MLServer replicas to be replaced"
infer "$name" "$new_token" -f | jq -e '.model_version == "2" and .outputs[0].data == [20]' >/dev/null
infer "$name" "$old_token" -f >/dev/null

# Retirement takes effect at the next restart and leaves the uploaded bundle available
just retire-model "$name"
infer "$name" "$new_token" -f >/dev/null
bin/platform restart
[[ $(infer "$name" "$new_token" -o /dev/null -w '%{http_code}') == 404 ]]
bin/ministack s3api head-object --bucket "${bucket#s3://}" --key "bundles/$name/2/model/MLmodel" >/dev/null

cleanup
trap - EXIT
printf '%s\n' 'Upload, enablement, user access and retirement passed across restarts.'
