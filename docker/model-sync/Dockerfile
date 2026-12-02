FROM docker.io/library/alpine:3.24.2@sha256:294b683cb724975bec92580e1e685676bd4b50bda910ddb8c51d4cabeaec77e6

RUN apk add --no-cache aws-cli busybox-extras curl jq \
    && install -d -o 65532 -g 65532 /runtime/models
COPY sync.sh /usr/local/bin/sync-models
COPY publish.sh /usr/local/bin/publish-models
USER 65532:65532
ENTRYPOINT ["/bin/sh", "/usr/local/bin/sync-models"]
