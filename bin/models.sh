#!/usr/bin/env bash
# These functions use the bucket and staging directory from common.sh
# shellcheck disable=SC2154

check_version() {
    [[ $1 =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || fail "Invalid version $1"
}

upload_model() {
    local name=$1 version=$2 bundle=$3
    local prefix="bundles/$name/$version" published
    jq -e --arg name "$name" '.name == $name and (.implementation | type == "string")' \
        "$bundle/model-settings.json" >/dev/null || fail "Expected model-settings.json for $name"

    # Publish immutable versions and write settings last so a failed upload can be retried
    published=$(bin/ministack s3api list-objects-v2 --bucket "${bucket#s3://}" \
        --prefix "$prefix/model-settings.json" --output json \
        | jq -r --arg key "$prefix/model-settings.json" 'any(.Contents[]?; .Key == $key)')
    if [[ $published == true ]]; then
        printf '%s version %s is already uploaded\n' "$name" "$version"
        return
    fi
    bin/ministack s3 sync "$bundle/" "$bucket/$prefix/" --delete --no-follow-symlinks \
        --exclude model-settings.json --only-show-errors
    bin/ministack s3 cp "$bundle/model-settings.json" "$bucket/$prefix/model-settings.json" --only-show-errors
    printf 'Uploaded %s version %s\n' "$name" "$version"
}

enable_model() {
    local name=$1 version=$2
    local archive="$bucket/bundles/$name/$version" artefacts="artefacts/$name/$version"

    bin/ministack s3 cp "$archive/model-settings.json" "$work/original.json" --only-show-errors
    jq -e --arg name "$name" --arg version "$version" --arg root "/runtime/$artefacts" '
        select(.name == $name)
        | (.parameters.uri // ".") as $uri
        | ($uri | sub("^file:(//[^/]*)?"; "")) as $path
        | ("/runtime/mlserver/" + $name) as $old
        | .parameters.version = $version
        | .parameters.uri = (
            if $path == $old or ($path | startswith($old + "/")) then $root + ($path | ltrimstr($old))
            elif ($path | startswith("/")) or
                ($path == $uri and ($uri | test("^[A-Za-z][A-Za-z0-9+.-]*:"))) then $uri
            else $root + "/" + $path end)
    ' "$work/original.json" >"$work/model-settings.json"

    # Copy the version before switching the native MLServer settings to point to it
    bin/ministack s3 cp "$archive/" "$serving/$artefacts/" --recursive --exclude model-settings.json --only-show-errors
    bin/ministack s3 cp "$work/model-settings.json" "$serving/mlserver/$name/model-settings.json" --only-show-errors
    bin/ministack s3 rm "$serving/artefacts/$name/" --recursive --exclude "$version/*" --only-show-errors
    printf 'Enabled %s version %s for the next restart\n' "$name" "$version"
}
