# Repository instructions

## Purpose

This repo is a minimal local demo of authenticated model serving on ECS, including scaling of ECS tasks.

## Constraints

- Keep the demo a minimal MVP and follow YAGNI principles.
- Write all documentation in British English without colons or semicolons.
- Use shell scripts and curl for commands and tests. Allow Python only under models for building demo artefacts in isolated uv environments. Do not add Python elsewhere or inline Python.
- Use just for tasks and uvx or bunx for additional development tools.
- Use Dockerfiles and portable Docker Compose configuration.
- Base all Dockerfiles on generic upstream images.
- Use public upstream base images for all Dockerfile runtimes.
- Demonstrate staff SSO, locally signed JWTs and remote JWKS authentication.
- Use MiniStack for local AWS emulation.
- Comment demo behaviour and supporting infrastructure where they are defined, including local shortcuts.
- Put plans and temporary notes in the Git-ignored [scratch directory](./scratch/).

## README voice and scope

- Write for someone at their terminal who wants to run the demo and see what it does. Open with what the demo lets them do, then give them the prerequisites and commands to get started.
- Speak directly to the reader in plain, matter-of-fact language. Pair copyable commands and browser steps with what the reader should see, such as a prediction, a model version or a sign-in message.
- Follow the order of the experience. Get the demo running, show how to change what is live, then briefly explain how the components work together.
- Spell out local shortcuts and side effects when they affect the walkthrough, such as accepting the self-signed certificate or keeping S3 data after shutdown. Link to the relevant script or configuration for implementation detail.
