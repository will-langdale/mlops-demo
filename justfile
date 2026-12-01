set shell := ["bash", "-euo", "pipefail", "-c"]
set positional-arguments

shell_files := "bin/* test/*.sh"
formatted_files := "README.md AGENTS.md compose.yaml config/*.yaml config/*.json examples/*/*.json models/mlflow/*.json models/mlflow/README.md test/fixtures/*.json"

# Build the small MLflow fixture in its own uv environment
build-models:
    uv run --locked --project models/mlflow models/mlflow/build.py

# Build, bootstrap and start the demo
up:
    bin/platform up

# Upload a model version to S3
upload-model name version bundle:
    bin/model upload "$@"

# Select a model version for the next restart
enable-model name version:
    bin/model enable "$@"

# Remove a model from serving on the next restart
retire-model name:
    bin/model retire "$@"

# Give a local JWT user access on the next restart
add-user name:
    bin/add-user "$@"

# Copy the serving files from S3 and recreate Envoy and the MLServer replicas
restart:
    bin/platform restart

# Run the authentication and inference walkthrough
test:
    test/walkthrough.sh

# Exercise model and access changes across restarts
test-lifecycle:
    test/lifecycle.sh

# Format the shell scripts, configuration and documentation
format:
    just --fmt --unstable
    uvx --from shfmt-py==4.2.0 shfmt -i 4 -ci -bn -w {{ shell_files }}
    bunx prettier@3.6.2 --write {{ formatted_files }}

# Check formatting, shell syntax and Compose configuration
check:
    just --fmt --unstable --check
    uvx --from shfmt-py==4.2.0 shfmt -i 4 -ci -bn -d {{ shell_files }}
    uvx --from shellcheck-py==0.11.0.1 shellcheck -x -P SCRIPTDIR {{ shell_files }}
    bunx prettier@3.6.2 --check {{ formatted_files }}
    docker compose config --quiet

# Stop the demo and retain its S3 data
down:
    bin/platform down
