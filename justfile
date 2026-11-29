set shell := ["bash", "-euo", "pipefail", "-c"]

shell_files := "bin/* test/*.sh"
formatted_files := "README.md AGENTS.md compose.yaml config/*.json examples/*/*.json models/mlflow/*.json models/mlflow/README.md test/fixtures/*.json"

# Build the small MLflow fixture in its own uv environment
build-models:
    uv run --locked --project models/mlflow models/mlflow/build.py

# Build, bootstrap and start the demo
up:
    bin/platform up

# Apply the desired S3 configuration to the serving tier
apply:
    bin/demo apply

# Run the authentication and inference walkthrough
test:
    test/walkthrough.sh

# Exercise changes, failure handling and recovery against the demo bucket
test-lifecycle:
    test/lifecycle.sh

# Format the shell scripts, configuration and documentation
format:
    just --fmt --unstable
    uvx --from shfmt-py==4.2.0 shfmt -i 4 -ci -bn -w {{ shell_files }}
    bunx prettier@3.6.2 --write {{ formatted_files }}

# Check formatting, shell syntax and gateway configuration generation
check:
    just --fmt --unstable --check
    uvx --from shfmt-py==4.2.0 shfmt -i 4 -ci -bn -d {{ shell_files }}
    uvx --from shellcheck-py==0.11.0.1 shellcheck -x -P SCRIPTDIR {{ shell_files }}
    bunx prettier@3.6.2 --check {{ formatted_files }}
    jq -e --arg kind bootstrap --arg runtime /runtime --slurpfile platform config/platform.json -f config/gateway.jq config/desired.json > /dev/null
    jq -e --arg kind listener --arg runtime /runtime --slurpfile platform config/platform.json -f config/gateway.jq config/desired.json > /dev/null

# Stop the demo and retain its S3 data
down:
    bin/platform down
