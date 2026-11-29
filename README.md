# MLOps demo

Publish versioned models to S3 and apply model and JWT trust changes to a running inference gateway.

## Run the demo

You need Docker with Compose, just, uv, AWS CLI v2, Bash, curl, jq, flock, timeout, OpenSSL and xxd.

```sh
just up
just test
```

The first run builds the small MLflow regressor, downloads the Hugging Face classifier and seeds MiniStack. The walkthrough checks both models and three authentication paths.

| Route prefix | What it demonstrates                                            |
| ------------ | --------------------------------------------------------------- |
| `/staff`     | Browser sign-in through a mock identity provider                |
| `/local`     | JWTs signed locally and verified against configured public keys |
| `/remote`    | Machine tokens verified against the issuer’s remote JWKS        |

Open the protected readiness page in your browser. If prompted, accept the demo’s self-signed certificate for `localhost`. Enter `demo-staff` in the username field, leave the optional claims field empty and select **Sign-in**. The readiness page will show **Signed in as staff** when the model is ready. [Open the protected readiness page](https://localhost:8443/staff/inference/v2/models/tiny-regressor/ready)

Call the regressor with a local JWT. The prediction is `20` and the response includes the model version.

```sh
curl --fail-with-body --cacert scratch/demo/gateway/localhost.crt \
  -H "Authorization: Bearer $(bin/token local)" \
  -H 'Content-Type: application/json' \
  --data-binary @models/mlflow/request.json \
  https://localhost:8443/local/inference/v2/models/tiny-regressor/infer
```

## Change what is live

Publish version 2, then apply it to both workers.

```sh
bin/add-model tiny-regressor 2 models/mlflow/artefacts/tiny-regressor models/mlflow/request.json
just apply
```

Repeat the inference request to see version 2. Run `bin/retire-model tiny-regressor` and `just apply` to remove its route and unload it from both workers. The artefacts stay in S3. To change local JWT trust, run `bin/add-jwt-issuer NAME ISSUER AUDIENCE JWKS_FILE` followed by `just apply`.

On a fresh deployment, `just test-lifecycle` demonstrates publication, JWT changes, retirement and rollback. Use `just down` to stop the demo and keep the S3 data.

## How it works

Compose starts Envoy, two MLServer workers, MiniStack and the mock identity provider. Envoy terminates HTTPS, checks authentication and load-balances inference across the workers. S3 holds the desired model and JWT configuration and the versioned artefacts. [Compose configuration](compose.yaml) · [Startup settings](config/platform.json)

`just apply` runs on the host. It verifies artefacts from S3, loads models through the MLServer APIs one worker at a time, then updates the Envoy listener through xDS. It probes both workers and the gateway before recording success. A failed apply restores the last successful state. To undo a successful change, republish the desired state to S3 and apply again. [Apply script](bin/demo)
