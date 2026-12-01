set shell := ["bash", "-euo", "pipefail", "-c"]
set positional-arguments

shell_files := "bin/* docker/model-sync/*.sh test/*.sh"
formatted_files := "README.md AGENTS.md compose.yaml config/*.yaml config/*.json examples/*/*.json models/mlflow/*.json models/mlflow/README.md test/fixtures/*.json"

# Build both MLflow fixtures in their isolated uv environment
build-models:
    bin/build-models

# Build, bootstrap and start the demo
up:
    bin/platform up

# Upload a bundle and register its next version in MLflow
upload-model name bundle:
    bin/model upload "$@"

# Give a local JWT user access on the next restart
add-user name:
    bin/add-user "$@"

# Load the local verification keys from S3 and recreate Envoy
restart:
    bin/platform restart

# Run the authentication and inference walkthrough
test:
    test/walkthrough.sh

# Exercise live model and access changes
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

# Stop the demo and retain the registry and S3 data
down:
    bin/platform down
