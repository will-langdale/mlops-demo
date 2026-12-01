# MLOps demo

Upload models to MLflow, promote them on two running replicas and call them through an authenticated gateway.

## Run the demo

You need Docker with Compose, just, uv, AWS CLI v2, Bash, curl, jq, flock, OpenSSL and xxd.

```sh
just up
just test
```

The first run packages a small scikit-learn regressor and a Hugging Face classifier, then registers and promotes both in MLflow. `just up` starts both serving replicas. The walkthrough checks both predictions and all three ways to sign in.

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

## Promote a model while inference is running

Upload the classifier under a new name. Use the directory containing `MLmodel`. MLflow assigns a version number and the command prints a link to it.

```sh
just upload-model live-classifier models/mlflow/artefacts/tiny-classifier/model
```

Open that link and add the alias `production` to the version. In a few seconds `docker compose logs model-sync model-sync-2` shows both replicas loading `live-classifier`. Send the classifier request to see the model version, label and score. Before promotion this request returns HTTP 404. [Open MLflow](http://localhost:5000)

```sh
curl --fail-with-body --cacert scratch/demo/gateway/localhost.crt \
  -H "Authorization: Bearer $(bin/token local)" \
  -H 'Content-Type: application/json' \
  --data-binary @examples/huggingface/request.json \
  https://localhost:8443/local/inference/v2/models/live-classifier/infer
```

To promote a newer version or roll back, move the `production` alias to the version you want in MLflow. Each replica applies the change on its next poll.

When you are done, remove the `production` alias in MLflow. The classifier request returns HTTP 404 again after both replicas catch up. Its versions stay in the registry.

## Give another local user access

```sh
just add-user alice
just restart
```

Use `bin/token local alice` in an inference request to authenticate as Alice. The demo keeps Alice’s signing key in `scratch/demo/users/` and publishes her public verification key to S3. `just restart` fetches the updated key set and recreates Envoy.

Run `just test-lifecycle` to check live rollouts on both replicas and access changes. Use `just down` to stop the demo and retain the MLflow registry and S3 data.

## How it works

Each MLServer and sidecar pair represents an ECS task. The sidecar polls the MLflow registry, writes a small settings file for each selected version and calls its local MLServer. MLServer fetches both types of model through its native MLflow runtime. Envoy uses Compose DNS and the sidecar readiness check to route authenticated requests to the replicas in round-robin order. [Compose configuration](compose.yaml) · [Sidecar script](docker/model-sync/sync.sh)

The MLflow UI is available on loopback for local operators. MLflow stores registry metadata in SQLite and proxies artefacts to MiniStack. Compose mounts the checked-in configuration read-only. The AWS CLI creates the demo bucket and transfers the local JWT verification keys. [Model script](bin/model) · [Platform script](bin/platform)
