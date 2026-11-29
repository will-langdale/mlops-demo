FROM gcr.io/distroless/base-debian13:nonroot@sha256:7088bf1cdc94a65af4e0d5ad94518ed489a372dec1ece38ff4411c6c15fb5864

# The base provides glibc and the system CA bundle for TLS to the issuer
COPY --from=docker.io/envoyproxy/envoy:v1.37.11@sha256:7765ad61185fca9c9a770c9e2cad640d085d708ae9c22f3741345e88331472a4 /usr/local/bin/envoy /usr/local/bin/envoy
USER 65532:65532
# Demo behaviour
# Load routes and issuer settings at runtime
ENTRYPOINT ["/usr/local/bin/envoy"]
