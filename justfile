set shell := ["bash", "-euo", "pipefail", "-c"]

shell_files := "bin/* docker/sync/snapshot test/*.sh"
formatted_files := "README.md AGENTS.md compose.yaml config/*.json examples/*/*.json models/mlflow/*.json models/mlflow/README.md test/fixtures/*.json"

# Build the small MLflow fixture in its own uv environment
build-models:
    uv run --locked --project models/mlflow models/mlflow/build.py

# Build, bootstrap and start the demo
up:
    bin/demo up

# Synchronise the desired S3 configuration and restart serving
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

# Check formatting, shell syntax, Compose and Envoy configuration
check:
    just --fmt --unstable --check
    uvx --from shfmt-py==4.2.0 shfmt -i 4 -ci -bn -d {{ shell_files }}
    uvx --from shellcheck-py==0.11.0.1 shellcheck -x -P SCRIPTDIR {{ shell_files }}
    bunx prettier@3.6.2 --check {{ formatted_files }}
    docker compose config --quiet
    bin/demo validate

# Stop the demo and retain its S3 data
down:
    docker compose down
