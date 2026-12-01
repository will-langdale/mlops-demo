"""Build and check a tiny demo artefact without a tracking service."""

import json
import shutil
from pathlib import Path

import mlflow.pyfunc
import mlflow.sklearn
import numpy as np
from mlflow.models import infer_signature
from sklearn.tree import DecisionTreeRegressor


root = Path(__file__).resolve().parent
bundle = root / "artefacts" / "tiny-regressor"
model_path = bundle / "model"

# Keep incidental MLflow metadata inside the ignored build output.
mlflow.set_tracking_uri((bundle.parent / "tracking").as_uri())

# Four synthetic observations make the serving result easy to check by hand.
features = np.array([[0.0], [1.0], [2.0], [3.0]], dtype=np.float64)
targets = np.array([0.0, 10.0, 20.0, 30.0], dtype=np.float64)
example = np.array([[2.0]], dtype=np.float64)
model = DecisionTreeRegressor(random_state=0).fit(features, targets)

# Rebuilding replaces only this generated bundle and never contacts an MLflow service.
if bundle.exists():
    shutil.rmtree(bundle)
bundle.mkdir(parents=True)
mlflow.sklearn.save_model(
    sk_model=model,
    path=str(model_path),
    signature=infer_signature(features, model.predict(features)),
    pip_requirements=[
        "mlflow-skinny==2.22.2",
        "numpy==2.2.6",
        "pandas==2.2.3",
        "scikit-learn==1.6.1",
    ],
)

# Relative paths let MLServer load the bundle staged from S3.
settings = {
    "name": "tiny-regressor",
    "implementation": "mlserver_mlflow.MLflowRuntime",
    "parameters": {"uri": "./model", "version": "1"},
}
(bundle / "model-settings.json").write_text(json.dumps(settings, indent=2) + "\n")

# Exercise the same pyfunc flavour loaded by the MLServer MLflow runtime.
reloaded = mlflow.pyfunc.load_model(str(model_path))
np.testing.assert_array_equal(reloaded.predict(example), np.array([20.0]))
print("Built and reloaded tiny-regressor with expected prediction 20.0")
print(bundle)
