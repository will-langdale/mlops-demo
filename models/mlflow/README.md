# Tiny MLflow demo models

From the repository root, build both fixtures in their isolated uv environment.

```sh
just build-models
```

Four synthetic observations train the regressor. The classifier uses a pinned Hugging Face snapshot with its weights and tokenizer bundled for offline use. The builder saves both in the ignored [artefacts directory](./artefacts/) and reloads them to check their predictions. Bootstrap uploads the bundles to MLflow.

Keep the model dependencies in sync with [the serving environment](../../docker/mlserver/pyproject.toml) so MLServer can reload the exported model.
