# Tiny MLflow demo model

From the repository root, build the fixture in its isolated uv environment.

```sh
just build-models
```

Four synthetic observations train a decision tree. The builder exports an MLflow pyfunc bundle to the ignored [artefacts directory](./artefacts/) and reloads it to verify a prediction of `20.0` for [the V2 request](./request.json). Bootstrap publishes this bundle to S3.

Keep the model dependencies in sync with [the serving environment](../../docker/mlserver/pyproject.toml) so MLServer can reload the exported model.
