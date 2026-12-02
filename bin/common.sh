#!/usr/bin/env bash

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." || exit
demo_dir=${DEMO_DIR:-scratch/demo}
# shellcheck disable=SC2034
gateway=https://localhost:8443
issuer=http://oidc.localhost:8080/staff
# shellcheck disable=SC2034
mlflow=http://localhost:5000
# shellcheck disable=SC2034
bucket=s3://${S3_BUCKET:-mlops-demo}
# shellcheck disable=SC2034
jwks_uri=$bucket/serving/jwks.json
# shellcheck disable=SC2034
deployment_uri=$bucket/deployment/${DEPLOY_ENV:-local}/manifest.json

fail() {
    printf '%s\n' "$*" >&2
    exit 1
}

use_temp() {
    mkdir -p "$demo_dir"
    work=$(mktemp -d "$demo_dir/work.XXXXXXXX")
    trap 'rm -rf -- "$work"' EXIT
}

lock_demo() {
    mkdir -p "$demo_dir"
    exec 9>"$demo_dir/deploy.lock"
    flock -n 9 || fail "Another demo command is changing the deployment"
}

check_name() {
    [[ $1 =~ ^[a-z0-9][a-z0-9_-]*$ ]] || fail "Invalid name $1"
}

api() {
    curl -sS --max-time 8 --cacert "$demo_dir/gateway/localhost.crt" "$@"
}

machine_token() {
    curl -fsS --max-time 5 -u demo-inference:demo-machine-secret -d grant_type=client_credentials "$issuer/token" \
        | jq -er .access_token
}

base64url() {
    openssl base64 -A | tr '+/' '-_' | tr -d '='
}

public_jwk() {
    local modulus
    modulus=$(openssl rsa -in "$1" -noout -modulus | cut -d= -f2 | xxd -r -p | base64url) || return
    jq -cn --arg kid "$2" --arg n "$modulus" \
        '{kty:"RSA", alg:"RS256", use:"sig", kid:$kid, e:"AQAB", n:$n}'
}

sign_token() {
    local key=$1 kid=$2 issuer_url=$3 audience=$4 expires=$5
    local header claims signature
    header=$(jq -cn --arg kid "$kid" '{alg:"RS256", typ:"JWT", kid:$kid}' | base64url)
    claims=$(jq -cn --arg iss "$issuer_url" --arg aud "$audience" --arg sub "$kid" --argjson exp "$expires" \
        '{iss:$iss, aud:$aud, exp:$exp, sub:(if $sub == "demo" then "demo-client" else $sub end)}' | base64url)
    signature=$(printf '%s' "$header.$claims" | openssl dgst -sha256 -sign "$key" | base64url)
    printf '%s.%s.%s\n' "$header" "$claims" "$signature"
}
