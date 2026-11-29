# MLOps demo

Publish, serve and retire versioned models through one authenticated gateway. Envoy load-balances across two MLServer workers, which load the same MLflow regressor and Hugging Face classifier from an S3 snapshot. MiniStack emulates S3 and a mock identity provider supplies staff sign-in and machine tokens. MLServer and Envoy extend public images and run as non-root.

## Run the demo

You need Docker with Compose, just, uv, AWS CLI v2, Bash, curl, jq, OpenSSL and xxd. Free up ports 8443, 8080 and 4566, then run from the repository root.

```sh
just up
just test
```

The first run downloads the model dependencies and Hugging Face fixture, builds the tiny MLflow model and seeds MiniStack. It writes the local certificate and secrets under `scratch/demo`. The walkthrough checks both predictions, all three authentication paths and the gateway limits. Use `just down` to stop the demo and keep its S3 data.

## Try the authenticated routes

| Prefix    | What it demonstrates                                                           |
| --------- | ------------------------------------------------------------------------------ |
| `/staff`  | Browser single sign-on using the authorisation code flow and a session cookie  |
| `/local`  | A JWT signed locally with OpenSSL and verified against a configured public key |
| `/remote` | A machine token verified against the issuer’s remote JWKS                      |

For staff sign-in, open the protected readiness page, accept the local certificate in your browser and enter `demo-staff` in the mock form. The callback returns you to the protected page. The walkthrough also submits an inference request with the staff session. [Sign in](https://localhost:8443/staff/inference/v2/models/tiny-regressor/ready) · [Sign out](https://localhost:8443/staff/logout)

Call the regressor with a local JWT and expect `20.0`.

```sh
curl --fail-with-body --cacert scratch/demo/gateway/localhost.crt \
  -H "Authorization: Bearer $(bin/token local)" \
  -H 'Content-Type: application/json' \
  --data-binary @models/mlflow/request.json \
  https://localhost:8443/local/inference/v2/models/tiny-regressor/infer
```

Call the classifier with a machine token and compare the result with [the expected prediction](examples/huggingface/expected.json).

```sh
curl --fail-with-body --cacert scratch/demo/gateway/localhost.crt \
  -H "Authorization: Bearer $(bin/token remote)" \
  -H 'Content-Type: application/json' \
  --data-binary @examples/huggingface/request.json \
  https://localhost:8443/remote/inference/v2/models/tiny-classifier/infer
```

## Change what is served

Register a second service name for an existing backend and publish version 2 of the regressor. Run `just build-models` if the local bundle is missing.

```sh
bin/add-service alternate worker-a:8080
bin/add-model tiny-regressor 2 models/mlflow/artefacts/tiny-regressor models/mlflow/request.json
just apply

bin/retire-model tiny-regressor
just apply
```

Use either `/inference/` or `/alternate/` in the regressor URL to see version 2 after the first apply and HTTP 404 after retirement. The versioned artefacts stay in S3. Apply validates a candidate snapshot, restarts serving and probes both workers. Use `bin/demo restore` after failed startup to reload the previous ready snapshot.

Register local JWT trust with `bin/add-jwt-issuer NAME ISSUER AUDIENCE JWKS_FILE` and run `just apply`. Run `just test-lifecycle` on the initial demo to see service and issuer registration, publication, retirement and recovery in one run.

## Where to look

| File                                                                                              | What it shows                                                            |
| ------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------ |
| [compose.yaml](compose.yaml)                                                                      | The two workers, gateway and local substitutes for S3 and staff identity |
| [MLServer Dockerfile](docker/mlserver/Dockerfile) and [Envoy Dockerfile](docker/envoy/Dockerfile) | Public base images and a generic serving tier                            |
| [Desired configuration](config/desired.json) and [Envoy template](config/gateway.jq)              | The seed configuration for S3, authenticated routes and gateway limits   |
| [Snapshot helper](docker/sync/snapshot)                                                           | Downloads and verifies S3 artefacts before serving                       |
| [Walkthrough](test/walkthrough.sh)                                                                | The authentication and inference checks using curl                       |

To use your organisation’s images, change the first `FROM` in each serving Dockerfile. Envoy needs glibc and system CA certificates. MLServer needs Python 3.12 on a Debian-compatible base with `apt-get`. Keep the `AS base` alias for MLServer so both stages use the same image.

To change the Envoy template on an existing demo, publish the edited file to `config/gateway.jq` in the bucket and apply.

For Okta staff sign-in, register a confidential web app with the authorisation code grant, the `openid` scope and the HTTPS gateway callback at `/staff/callback`. Put the client secret in `scratch/demo/gateway/client-secret` and update the `oidc` settings in S3 with the Okta discovery URLs, host, TLS port 443, client ID and callback URI. The remote JWT example shares this issuer. Set its API audience and update the separate machine client credentials in [the token helper](bin/common.sh) before applying.

Run `just check` to verify formatting, shell scripts, Compose and the generated Envoy configuration. It also needs bunx.
