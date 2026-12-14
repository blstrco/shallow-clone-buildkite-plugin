## Usage

```yml
steps:
  - command: buildkite-agent pipeline upload
    plugins:
      - blstrco/shallow-clone#v0.1.0:
          depth: 1
```

### Options

- `depth` (number, default `1`): Git clone/fetch depth.
- `reuse_mirror` (boolean, default `true`): Reuse an existing warm mirror under `BUILDKITE_GIT_MIRRORS_PATH` read-only via `--reference` when valid. On cold hosts (no mirror on disk), the `checkout` hook skips creating a full bare mirror and performs a direct shallow fetch instead, while preserving non-PR branch commit verification (`BUILDKITE_GIT_COMMIT_VERIFICATION`).

Consumers pinned to `#v0.0.1` keep the original `pre-checkout`-only behavior.
