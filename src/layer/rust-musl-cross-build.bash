#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# rust-musl-cross-build.bash
#
# preDockerPrepare hook from layer-rust-musl-cross-build. Builds the consuming
# project's Rust binaries for linux/amd64 and linux/arm64 and puts each in its
# platform's Docker build context, so the Dockerfile only has to copy it in:
#
#   1. Runs the image-rust-musl-cross image on this machine, natively, with
#      the project's Rust source mounted read-only. It cross compiles both
#      architectures, statically linked against musl.
#   2. Copies each binary into <output>/docker-linux-amd64/substituted/ and
#      <output>/docker-linux-arm64/substituted/, which are the folders the
#      Docker build copies the Dockerfile into next and builds from.
#
# Nothing is compiled during the Docker build, so neither platform's build
# runs a compiler under emulation.
#
# Consumer config, all optional, under user-data.rust-musl-cross-build in
# kaptainpm/final/KaptainPM.yaml:
#
#   sourceSubPath  Where the Rust project is: the folder holding Cargo.toml
#                  and Cargo.lock (default: src/rust)
#   binaries       The binaries to build and copy, as a list (default: one,
#                  named for the project)
#   builderImage   The image-rust-musl-cross image to build with (default:
#                  the version pinned below)
#   copyToContext  What else of the project to copy into each Docker build
#                  context, for the Dockerfile to copy in beside the binary.
#                  A list of:
#                    from  A file or folder, relative to the repository root
#                    to    Its path in the Docker build context. A folder's
#                          contents go into a folder of that name.
#
# Inputs (environment variables):
#   PROJECT_NAME                        - Project name (the default binary)
#   IMAGE_BUILD_COMMAND                 - podman or docker
#   OUTPUT_SUB_PATH                     - Build output directory (default: kaptain-out)
#   DOCKER_CONTEXT_SUB_PATH_LINUX_AMD64 - amd64 Docker build context
#   DOCKER_CONTEXT_SUB_PATH_LINUX_ARM64 - arm64 Docker build context
#
set -euo pipefail

# The builder this layer version is known to work with. Raise it here, and
# only to a release at least two weeks old. The digest is the one the tag
# names for both platforms together.
DEFAULT_BUILDER_IMAGE="ghcr.io/kube-kaptain/image/image-rust-musl-cross:1.100.0.2@sha256:6b42f8962b6b12f739ddaf4cd7600a3fd73ff9fbcfe7bd38211ee2867e48dfdd"
DEFAULT_SOURCE_SUB_PATH="src/rust"

PROJECT_NAME="${PROJECT_NAME:?PROJECT_NAME is required}"
IMAGE_BUILD_COMMAND="${IMAGE_BUILD_COMMAND:?IMAGE_BUILD_COMMAND is required}"
OUTPUT_SUB_PATH="${OUTPUT_SUB_PATH:-kaptain-out}"
DOCKER_CONTEXT_SUB_PATH_LINUX_AMD64="${DOCKER_CONTEXT_SUB_PATH_LINUX_AMD64:-${OUTPUT_SUB_PATH}/docker-linux-amd64/substituted}"
DOCKER_CONTEXT_SUB_PATH_LINUX_ARM64="${DOCKER_CONTEXT_SUB_PATH_LINUX_ARM64:-${OUTPUT_SUB_PATH}/docker-linux-arm64/substituted}"

FINAL_KPM="kaptainpm/final/KaptainPM.yaml"
USER_DATA_KEY="rust-musl-cross-build"

if [[ ! -f "${FINAL_KPM}" ]]; then
  echo "KaptainPM file not found: ${FINAL_KPM}" >&2
  exit 1
fi

# Print a user-data value, empty if unset
user_data() {
  yq ".user-data.${USER_DATA_KEY}.$1 // \"\"" "${FINAL_KPM}"
}

source_sub_path="$(user_data sourceSubPath)"
source_sub_path="${source_sub_path:-${DEFAULT_SOURCE_SUB_PATH}}"

builder_image="$(user_data builderImage)"
builder_image="${builder_image:-${DEFAULT_BUILDER_IMAGE}}"

binaries=()
while IFS= read -r binary; do
  [[ -n "${binary}" ]] || continue
  binaries+=("${binary}")
done < <(yq ".user-data.${USER_DATA_KEY}.binaries // [] | .[]" "${FINAL_KPM}")
if (( ${#binaries[@]} == 0 )); then
  binaries=("${PROJECT_NAME}")
fi

if [[ ! -f "${source_sub_path}/Cargo.toml" ]]; then
  echo "No Cargo.toml in ${source_sub_path}" >&2
  echo "Put the Rust project there, or set user-data.${USER_DATA_KEY}.sourceSubPath in KaptainPM.yaml" >&2
  exit 1
fi

echo "=== Rust Musl Cross Build ==="
echo "Source: ${source_sub_path}"
echo "Binaries: ${binaries[*]}"
echo "Builder: ${builder_image}"
echo "============================="

binaries_dir="${OUTPUT_SUB_PATH}/rust-musl-cross-build/binaries"
mkdir -p "${binaries_dir}"

# The source is mounted read-only. The builder compiles inside the container
# and writes only to the output folder.
"${IMAGE_BUILD_COMMAND}" run --rm \
  -v "$(pwd)/${source_sub_path}:/work:ro" \
  -v "$(pwd)/${binaries_dir}:/out" \
  "${builder_image}" build-musl-binaries "${binaries[@]}"

# Each platform's binaries, and the Docker build context they belong in
for pairing in "linux-amd64 ${DOCKER_CONTEXT_SUB_PATH_LINUX_AMD64}" "linux-arm64 ${DOCKER_CONTEXT_SUB_PATH_LINUX_ARM64}"; do
  platform_dir="${pairing%% *}"
  context_dir="${pairing#* }"
  mkdir -p "${context_dir}"
  for binary in "${binaries[@]}"; do
    cp "${binaries_dir}/${platform_dir}/${binary}" "${context_dir}/${binary}"
    echo "Copied ${platform_dir}/${binary} to ${context_dir}/"
  done
  while IFS=$'\t' read -r from to; do
    [[ -n "${from}" ]] || continue
    if [[ -z "${to}" ]]; then
      echo "user-data.${USER_DATA_KEY}.copyToContext: ${from} has no to" >&2
      exit 1
    fi
    # Both stay where they belong: from inside the repository, to inside the
    # context. A path that starts at the root, or climbs with .., could be
    # anywhere.
    for given in "${from}" "${to}"; do
      case "/${given}/" in
        //*|*/../*)
          echo "user-data.${USER_DATA_KEY}.copyToContext: ${given} must be a path within, with no .. in it" >&2
          exit 1
          ;;
      esac
    done
    if [[ -d "${from}" ]]; then
      mkdir -p "${context_dir}/${to}"
      cp -R "${from}/." "${context_dir}/${to}/"
    elif [[ -f "${from}" ]]; then
      mkdir -p "$(dirname "${context_dir}/${to}")"
      cp "${from}" "${context_dir}/${to}"
    else
      echo "There is no ${from} in the repository, which user-data.${USER_DATA_KEY}.copyToContext asks for" >&2
      exit 1
    fi
    echo "Copied ${from} to ${context_dir}/${to}"
  done < <(yq ".user-data.${USER_DATA_KEY}.copyToContext // [] | .[] | [.from, .to // \"\"] | @tsv" "${FINAL_KPM}")
done

echo "Rust musl cross build complete"
