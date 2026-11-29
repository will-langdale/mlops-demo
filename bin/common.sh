#!/usr/bin/env bash

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." || exit
demo_dir=${DEMO_DIR:-scratch/demo}
# shellcheck disable=SC2034
gateway=${GATEWAY_URL:-https://localhost:8443}
issuer=${OIDC_ISSUER_URL:-http://oidc.localhost:8080/staff}
bucket=s3://${S3_BUCKET:-mlops-demo}
s3_endpoint=${S3_ENDPOINT_URL-http://127.0.0.1:4566}

s3() {
    local -a options=()
    if [[ -n $s3_endpoint ]]; then
        options+=(--endpoint-url "$s3_endpoint")
    fi
    if [[ -v S3_ENDPOINT_URL ]]; then
        aws --no-cli-pager "${options[@]}" "$@"
        return
    fi
    # Demo support
    # The default endpoint uses disposable MiniStack credentials
    AWS_ACCESS_KEY_ID=demo AWS_SECRET_ACCESS_KEY=demo AWS_SESSION_TOKEN='' AWS_DEFAULT_REGION=us-east-1 \
        AWS_REQUEST_CHECKSUM_CALCULATION=when_required AWS_RESPONSE_CHECKSUM_VALIDATION=when_required \
        aws --no-cli-pager "${options[@]}" "$@"
}

s3_has_object() {
    s3 s3api list-objects-v2 --bucket "${bucket#s3://}" --prefix "$1" --output json \
        | jq -r --arg key "$1" '[.Contents[]?.Key] | index($key) != null'
}

fail() {
    printf '%s\n' "$*" >&2
    exit 1
}

use_temp() {
    mkdir -p "$demo_dir"
    work=$(mktemp -d "$(cd "$demo_dir" && pwd)/work.XXXXXXXX")
    trap 'rm -rf -- "$work"' EXIT
}

get_desired() {
    s3 s3 cp "$bucket/config/desired.json" "$work/desired.json" --only-show-errors
}

put_desired() {
    s3 s3 cp "$1" "$bucket/config/desired.json" --only-show-errors
}

api() {
    local ca=${GATEWAY_CA_FILE-"$demo_dir/gateway/localhost.crt"}
    local -a options=()
    if [[ -n $ca ]]; then
        options+=(--cacert "$ca")
    fi
    curl -sS --max-time 8 "${options[@]}" "$@"
}

machine_token() {
    curl -fsS --max-time 5 -u "${OIDC_CLIENT_ID:-demo-inference}:${OIDC_CLIENT_SECRET:-demo-machine-secret}" \
        -d grant_type=client_credentials "${OIDC_TOKEN_URL:-$issuer/token}" \
        | jq -er .access_token
}

base64url() {
    openssl base64 -A | tr '+/' '-_' | tr -d '='
}

sign_token() {
    local key=$1 kid=$2 issuer_url=$3 audience=$4 expires=$5
    local header claims signature
    header=$(jq -cn --arg kid "$kid" '{alg:"RS256", typ:"JWT", kid:$kid}' | base64url)
    claims=$(jq -cn --arg iss "$issuer_url" --arg aud "$audience" --argjson exp "$expires" \
        '{iss:$iss, aud:$aud, exp:$exp, sub:"demo-client"}' | base64url)
    signature=$(printf '%s' "$header.$claims" | openssl dgst -sha256 -sign "$key" | base64url)
    printf '%s.%s.%s\n' "$header" "$claims" "$signature"
}

check_id() {
    [[ $1 =~ ^[a-z0-9][a-z0-9_-]*$ ]] || fail "Invalid name $1"
}

publish_issuer() {
    local id=$1 issuer_url=$2 audience=$3 jwks=$4
    check_id "$id"
    [[ -n $issuer_url && -n $audience ]] || fail "Issuer and audience are required"
    # Demo behaviour
    # Accept public RSA verification keys only and keep private values out of S3
    jq -e '
        keys == ["keys"] and (.keys | type == "array" and length > 0 and
        all(.[]; .kty == "RSA" and .alg == "RS256" and
            (.kid | type == "string" and length > 0) and
            (.n | type == "string" and test("^[A-Za-z0-9_-]+$")) and
            (.e | type == "string" and test("^[A-Za-z0-9_-]+$")) and
            (keys - ["kty","alg","use","kid","n","e"] | length == 0)))
    ' "$jwks" >/dev/null
    jq --arg id "$id" --arg issuer "$issuer_url" --arg audience "$audience" --slurpfile jwks "$jwks" \
        '.jwt_issuers[$id] = {issuer:$issuer, audience:$audience, jwks:$jwks[0]}' \
        "$work/desired.json" >"$work/next.json"
    mv "$work/next.json" "$work/desired.json"
}

publish_model() {
    local name=$1 version=$2 bundle=$3 request=$4
    local target="$bucket/models/$name/$version" digest file published
    check_id "$name"
    [[ $version =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || fail "Invalid version $version"
    jq -e '.inputs | type == "array" and length > 0' "$request" >/dev/null
    jq -e --arg name "$name" --arg version "$version" '
        select(.name == $name and (.implementation | type == "string")) |
        .parameters.version = $version
    ' "$bundle/model-settings.json" >"$work/settings.json"
    # Demo behaviour
    # Publish the artefacts and their checksums before exposing the model in desired configuration
    (
        cd -- "$bundle" || exit
        find . -type f ! -path ./model-settings.json | LC_ALL=C sort >"$work/files"
        [[ -s $work/files ]] || fail "Model bundle has no artefacts"
        while IFS= read -r file; do
            [[ $file =~ ^\./[A-Za-z0-9_./-]+$ && $file != ./SHA256SUMS ]] \
                || fail "Unsupported artefact path $file"
            sha256sum "$file"
        done <"$work/files"
    ) >"$work/SHA256SUMS"
    digest=$(sha256sum "$work/SHA256SUMS")
    published=$(s3_has_object "models/$name/$version/SHA256SUMS")
    if [[ $published == true ]]; then
        s3 s3 cp "$target/SHA256SUMS" "$work/published" --only-show-errors
        cmp -s "$work/published" "$work/SHA256SUMS" || fail "Version $name/$version already has different artefacts"
    else
        while IFS= read -r file; do
            s3 s3 cp "$bundle/$file" "$target/${file#./}" --only-show-errors
        done <"$work/files"
        s3 s3 cp "$work/SHA256SUMS" "$target/SHA256SUMS" --only-show-errors
    fi
    jq --arg name "$name" --arg digest "${digest%% *}" --slurpfile settings "$work/settings.json" \
        --slurpfile request "$request" '
        .models[$name] = {settings:$settings[0], manifest_sha256:$digest, request:$request[0]}
    ' "$work/desired.json" >"$work/next.json"
    mv "$work/next.json" "$work/desired.json"
}
