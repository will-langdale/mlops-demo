# MLOps demo

Upload model bundles and access settings to S3, restart the serving containers and call the models through an authenticated gateway.

> **This version assumes ECS restarts Envoy and every MLServer task after a model or access configuration change.** Docker Compose recreates Envoy and both MLServer replicas locally. Expect a brief interruption to inference.

## Run the demo

You need Docker with Compose, just, uv, AWS CLI v2, Bash, curl, jq, flock, OpenSSL and xxd.

```sh
just up
just test
```

The first run builds the small MLflow regressor, downloads the Hugging Face classifier and seeds MiniStack. The walkthrough checks both models and three authentication paths.

Run `docker compose ps mlserver` to see the two replicas. After `just test`, run `docker compose logs mlserver` to see requests served by both replicas.

| Route prefix | What it demonstrates                                            |
| ------------ | --------------------------------------------------------------- |
| `/staff`     | Browser sign-in through a mock identity provider                |
| `/local`     | JWTs signed locally and verified against configured public keys |
| `/remote`    | Machine tokens verified against the issuer’s remote JWKS        |

Open the staff page in your browser. If prompted, accept the demo’s self-signed certificate for `localhost`. Enter `demo-staff` in the username field, leave the optional claims field empty and select **Sign-in**. The page will show **Signed in as staff**. [Open the staff page](https://localhost:8443/staff)

Call the regressor with a local JWT. The prediction is `20` and the response includes the model version.

```sh
curl --fail-with-body --cacert scratch/demo/gateway/localhost.crt \
  -H "Authorization: Bearer $(bin/token local)" \
  -H 'Content-Type: application/json' \
  --data-binary @models/mlflow/request.json \
  https://localhost:8443/local/inference/v2/models/tiny-regressor/infer
```

## Change what is live

Upload version 2 of the regressor and select it for serving. Add a local JWT user, then restart once to apply both changes.

```sh
just upload-model tiny-regressor 2 models/mlflow/artefacts/tiny-regressor
just enable-model tiny-regressor 2
just add-user alice
just restart
```

Repeat the inference request to see version 2. Use `bin/token local alice` in that request to authenticate as the new user. The demo keeps Alice’s signing key in `scratch/demo/users/` and publishes her public verification key to S3. Staff sign-in and remote machine tokens use the mock identity provider.

Use a new version when you change a bundle’s artefacts. To add a model, pass its name and the folder containing its `model-settings.json` and artefacts to `just upload-model`, then enable it and restart.

To retire the regressor, run the following commands. The same inference request now returns HTTP 404. You can enable any uploaded version again.

```sh
just retire-model tiny-regressor
just restart
```

Run `just test-lifecycle` to check upload, enablement, user access and retirement across restarts. Use `just down` to stop the demo and keep the S3 data. If you have models from an earlier version of the demo, use `just upload-model` for each version you want to re-enable.

## How it works

Compose runs two replicas of the `mlserver` service to represent ECS tasks after scaling out under load. On the private inference network, Compose DNS resolves `mlserver` to both replicas. Envoy uses that name to find the replicas and sends authenticated requests to them in round-robin order. [Compose configuration](compose.yaml)

The operator commands use the AWS CLI to write to MiniStack. Upload stores a version for later use. Enable copies that version into the serving directory and publishes its MLServer settings. Locally, `just restart` copies the serving directory from S3 before recreating Envoy and the two replicas. [Model script](bin/model) · [Restart script](bin/platform)
