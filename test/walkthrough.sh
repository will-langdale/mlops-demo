#!/usr/bin/env bash
set -euo pipefail
source "$(dirname -- "${BASH_SOURCE[0]}")/../bin/common.sh"

use_temp
bin/demo probe
api -f "$gateway/ready" >/dev/null
local_token=$(bin/token local)
remote_token=$(bin/token remote)
regressor=/inference/v2/models/tiny-regressor
classifier=/inference/v2/models/tiny-classifier
request=models/mlflow/request.json
sso_curl=(--resolve oidc.localhost:8080:127.0.0.1 --cookie "$work/cookies" --cookie-jar "$work/cookies")

expect_status() {
    local expected=$1 actual
    shift
    actual=$(api -o "$work/response" -w '%{http_code}' "$@")
    if [[ $actual != "$expected" ]]; then
        cat "$work/response" >&2
        fail "Expected HTTP $expected but received $actual"
    fi
}

infer() {
    local path=$1 fixture=$2
    shift 2
    api -f -H 'Content-Type: application/json' --data-binary "@$fixture" "$@" "$gateway$path"
}

check_regression() {
    jq -e --slurpfile expected test/fixtures/regression-expected.json \
        '.model_name == "tiny-regressor" and .outputs[0].data == $expected[0].prediction' >/dev/null
}

# Demo behaviour
# Exercise the two signing sources and check the model prediction through each prefix
infer "/local$regressor/infer" "$request" -H "Authorization: Bearer $local_token" | check_regression
infer "/remote$regressor/infer" "$request" -H "Authorization: Bearer $remote_token" | check_regression
infer "/remote$classifier/infer" examples/huggingface/request.json -H "Authorization: Bearer $remote_token" \
    | jq -e --slurpfile expected examples/huggingface/expected.json '
        .model_name == "tiny-classifier" and
        (.outputs[0].data[0] | fromjson |
            .label == $expected[0].label and
            (.score - $expected[0].score | fabs < 0.0001))
    ' >/dev/null

# Demo behaviour
# Follow the real browser redirect and submit only the synthetic mock staff form
staff_ready="$gateway/staff$regressor/ready"
browser=(-H 'Accept: text/html')
expect_status 302 "${browser[@]}" "$staff_ready"
if [[ $gateway == https://localhost:8443 ]]; then
    staff_ready="https://127.0.0.1:8443/staff$regressor/ready"
    expect_status 307 "$staff_ready"
fi
authorise=$(api -fsSL "${sso_curl[@]}" "${browser[@]}" -o "$work/login" -w '%{url_effective}' "$staff_ready")
[[ $authorise == "$issuer/authorize?"* ]] || fail "Unexpected staff sign-in URL"
grep -q 'name="username"' "$work/login"
api -fsSL "${sso_curl[@]}" "${browser[@]}" --data-urlencode username=demo-staff "$authorise" >"$work/signed-in"
grep -Fq '<h1>Signed in as staff</h1>' "$work/signed-in"
grep -Fq '<p>The model is ready.</p>' "$work/signed-in"
expect_status 200 "${sso_curl[@]}" "$gateway/staff$regressor/ready"
[[ ! -s $work/response ]] || fail "Expected an empty readiness response for API clients"
infer "/staff$regressor/infer" "$request" "${sso_curl[@]}" | check_regression

# Demo behaviour
# Check expiry, audience, signature and the boundary between the two API issuers
now=$(date +%s)
expires=$((now + 300))
key=$demo_dir/signing.key
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$work/untrusted.key" 2>/dev/null
expired=$(sign_token "$key" demo urn:mlops-demo:local demo-inference "$((now - 300))")
wrong_audience=$(sign_token "$key" demo urn:mlops-demo:local wrong-audience "$expires")
wrong_signature=$(sign_token "$work/untrusted.key" demo urn:mlops-demo:local demo-inference "$expires")
unsigned="$(printf '%s' '{"alg":"none","kid":"demo"}' | base64url).${local_token#*.}"
unsigned="${unsigned%.*}."
expect_status 401 --data-binary "@$request" "$gateway/local$regressor/infer"
expect_status 401 --data-binary "@$request" "$gateway/remote$regressor/infer"
for token in "$expired" "$wrong_signature" "$unsigned" "$remote_token"; do
    expect_status 401 --data-binary "@$request" -H "Authorization: Bearer $token" "$gateway/local$regressor/infer"
done
expect_status 403 --data-binary "@$request" -H "Authorization: Bearer $wrong_audience" "$gateway/local$regressor/infer"
expect_status 401 --data-binary "@$request" -H "Authorization: Bearer $local_token" "$gateway/remote$regressor/infer"
expect_status 302 --data-binary "@$request" -H "Authorization: Bearer $remote_token" "$gateway/staff$regressor/infer"

# Demo behaviour
# Protect model administration and enforce the body and request rate limits
expect_status 404 "$gateway/stats"
expect_status 404 "$gateway/v2/health/ready"
expect_status 404 --data '' "$gateway/v2/repository/models/tiny-regressor/unload"
expect_status 404 -H "Authorization: Bearer $local_token" --data '' \
    "$gateway/local/inference/v2/repository/models/tiny-regressor/unload"
head -c 16385 /dev/zero >"$work/oversized"
expect_status 413 -H "Authorization: Bearer $local_token" --data-binary "@$work/oversized" "$gateway/local$regressor/infer"
sleep 3
urls=()
for ((i = 0; i < 60; i++)); do
    urls+=(--output /dev/null "$gateway/ready")
done
api -w '%{http_code}\n' "${urls[@]}" >"$work/status"
grep -qx 200 "$work/status"
grep -qx 429 "$work/status"
sleep 3
api -f "$gateway/ready" >/dev/null
printf '%s\n' 'Predictions, browser sign-in, JWT verification and gateway limits passed.'
