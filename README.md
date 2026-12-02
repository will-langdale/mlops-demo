# MLOps demo

Serve models from MLflow on two MLServer replicas and call them through an authenticated gateway.

In this demo:

* MLflow is in one environment
* MLServer is in a second
* They communicate only via a shared S3 bucket

## Run the demo

You need Docker with Compose, just, uv, AWS CLI v2, Bash, curl, jq, flock, OpenSSL and xxd.

```sh
just up
```

The first run registers a small regressor and a text classifier in MLflow and gives both the `champion` alias. When the gateway is ready, run the walkthrough to check both predictions, staff sign-in, locally signed JWTs and machine tokens verified against a remote JWKS.

If you are reusing an older demo registry, give `tiny-regressor` and `tiny-classifier` the `champion` alias before running the test. [Open MLflow](http://localhost:5000)

```sh
just test
```

Open the staff page and accept the self-signed certificate if prompted. Enter `demo-staff`, leave the optional claims field empty and select **Sign-in**. You should see **Signed in as staff**. [Open the staff page](https://localhost:8443/staff)

Call the regressor with a local JWT. The prediction is `20` and the response includes the model version.

```sh
curl --fail-with-body --cacert scratch/demo/gateway/localhost.crt \
  -H "Authorization: Bearer $(bin/token local)" \
  -H 'Content-Type: application/json' \
  --data-binary @models/mlflow/request.json \
  https://localhost:8443/local/inference/v2/models/tiny-regressor/infer
```

## Give another local user access

```sh
just add-user alice
just restart
```

Use `bin/token local alice` in the inference request to authenticate as Alice. The signing key stays on your machine and the gateway picks up the public key from S3 on restart. [Platform script](bin/platform)

Run `just down` to stop the demo. The MLflow registry and S3 data are kept for the next run.

## How it works

Moving `champion` to another version of the same model updates what is served at the same URL. The publisher writes the selected versions to `deployment/local/manifest.json` in the shared S3 bucket. Each controller reads the manifest and loads the artefacts into its local MLServer. [Publisher script](docker/model-sync/publish.sh) · [Controller script](docker/model-sync/sync.sh)

Compose puts MLflow and MLServer on separate networks. MiniStack uses disposable credentials to emulate the shared cross-account bucket, and Envoy routes authenticated requests to both replicas. [Compose configuration](compose.yaml)
