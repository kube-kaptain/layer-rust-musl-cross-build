# Layer Rust Musl Cross Build

A Kaptain layer that builds a project's Rust binaries for `linux/amd64` and
`linux/arm64` ahead of its Docker build, so neither platform's image build
compiles anything.

In a `preDockerPrepare` hook it:

1. Runs [image-rust-musl-cross](https://github.com/kube-kaptain/image-rust-musl-cross)
   on the build machine, natively, with the project's Rust source mounted
   read-only. It cross compiles both architectures, statically linked against
   musl.
2. Copies each binary into its platform's Docker build context,
   `docker-linux-amd64/substituted/` and `docker-linux-arm64/substituted/`
   within the configured or default output dir.

It also sets the build to both platforms, with one `src/docker` shared by
them.


## What Your Project Provides

A Rust project in `src/rust`, with its `Cargo.toml` and its `Cargo.lock`. The
build is locked: the lock file decides every version, and a lock that is
missing or out of step fails the build.

And a Dockerfile in `src/docker` that copies the binary in. It can start from
nothing, since the binary is static:

```dockerfile
FROM scratch

COPY my-service /my-service

USER 4242
ENTRYPOINT ["/my-service"]
```

The one Dockerfile serves both platforms. Each is built from its own context,
and the binary in each is the one for that platform.


## Configuration

All optional, in your `KaptainPM.yaml`:

```yaml
user-data:
  rust-musl-cross-build:
    sourceSubPath: src/rust
    binaries:
      - my-service
    builderImage: ghcr.io/kube-kaptain/image/image-rust-musl-cross:1.100.0.2
    copyToContext:
      - from: src/schemas/my-service/request.json
        to: schemas/request.json
```

| Setting         | Default                       | What it is                                         |
|-----------------|-------------------------------|----------------------------------------------------|
| `sourceSubPath` | `src/rust`                    | The folder holding `Cargo.toml` and `Cargo.lock`   |
| `binaries`      | One, named for the project    | The binaries to build and copy into the contexts   |
| `builderImage`  | The version this layer pins   | The builder to use, to try another Rust version    |
| `copyToContext` | Nothing                       | What else to copy into the contexts, see below     |


## Other Files for the Image

A program often needs files beside it that live elsewhere in the repository.
`copyToContext` puts them in each platform's Docker build context, where the
Dockerfile can copy them in as it does the binary:

```dockerfile
COPY my-service /my-service
COPY schemas/ /schemas/
```

Each entry has:

- `from`: a file or folder, relative to the repository root
- `to`: its path in the Docker build context. A file is copied to exactly
  that path, so it can be given another name. A folder's contents go into a
  folder of that name.

Neither may start at the root or have `..` in it. A `from` that is not there
fails the build.


## Usage

Most projects take this through
[layerset-rust-musl-cross-build](https://github.com/kube-kaptain/layerset-rust-musl-cross-build),
which pairs it with the usual quality checks. To take it by itself:

```yaml
spec:
  layers:
    - layer-rust-musl-cross-build:[1.1]
```
