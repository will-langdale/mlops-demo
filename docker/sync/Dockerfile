# Demo support
# Keep the S3 client and shell tools out of the serving images
FROM docker.io/library/alpine:3.23.2@sha256:865b95f46d98cf867a156fe4a135ad3fe50d2056aa3f25ed31662dff6da4eb62
RUN apk add --no-cache aws-cli curl jq
COPY snapshot /usr/local/bin/snapshot
ENTRYPOINT ["/usr/local/bin/snapshot"]
