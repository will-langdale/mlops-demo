"""Build and check the demo models without a tracking service."""

import json
import shutil
from pathlib import Path

import mlflow.pyfunc
import mlflow.sklearn
import mlflow.transformers
import numpy as np
import pandas as pd
from mlflow.models import infer_signature
from sklearn.tree import DecisionTreeRegressor
from transformers import pipeline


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

# Exercise the same pyfunc flavour loaded by the MLServer MLflow runtime.
reloaded = mlflow.pyfunc.load_model(str(model_path))
np.testing.assert_array_equal(reloaded.predict(example), np.array([20.0]))
print("Built and reloaded tiny-regressor with expected prediction 20.0")

# Package the pinned Hugging Face weights and tokenizer for offline inference.
snapshot = bundle.parent / "huggingface-snapshot"
classifier_path = bundle.parent / "tiny-classifier" / "model"
if classifier_path.exists():
    shutil.rmtree(classifier_path)
classifier = pipeline(
    "text-classification",
    model=str(snapshot),
    tokenizer=str(snapshot),
    framework="pt",
    device=-1,
    model_kwargs={"use_safetensors": True},
)
request = json.loads((root / "../../examples/huggingface/request.json").read_text())
expected = json.loads((root / "../../examples/huggingface/expected.json").read_text())
example = pd.DataFrame({"text": request["inputs"][0]["data"]})
mlflow.transformers.save_model(
    classifier,
    str(classifier_path),
    input_example=example,
    save_pretrained=True,
    pip_requirements=[
        "mlflow-skinny==2.22.2",
        "pandas==2.2.3",
        "torch==2.7.1",
        "transformers==4.41.2",
    ],
)
reloaded = mlflow.pyfunc.load_model(str(classifier_path))
prediction = reloaded.predict(example).iloc[0]
np.testing.assert_equal(prediction["label"], expected["label"])
np.testing.assert_allclose(prediction["score"], expected["score"], atol=0.0001)
print("Built and reloaded tiny-classifier with expected label and score")
