# Repository instructions

- Keep the demo a minimal MVP and follow YAGNI principles.
- Write all documentation in British English without colons or semicolons.
- Use shell scripts and curl for commands and tests. Allow Python only under models for building demo artefacts in isolated uv environments. Do not add Python elsewhere or inline Python.
- Use just for tasks and uvx or bunx for additional development tools.
- Use Dockerfiles and portable Docker Compose configuration.
- Use public upstream base images for the MLServer and Envoy runtimes.
- Keep serving images generic and store model artefacts and application configuration in S3.
- Demonstrate staff SSO, locally signed JWTs and remote JWKS authentication.
- Use MiniStack for local S3 emulation.
- Comment demo behaviour and supporting infrastructure where they are defined, including local shortcuts.
- Put plans and temporary notes in the Git-ignored [scratch directory](./scratch/).
