#!/usr/bin/env bash
set -euo pipefail
if test "$(uname -s)" != Linux || test "$(uname -m)" != x86_64; then
  printf 'self-hosting qualification requires Linux x86_64\n' >&2
  exit 2
fi
repository=$(realpath "${1:?usage: self_hosting_successor.sh REPOSITORY INPUT_ROOT PREVIOUS_OUTPUT TOOLS_IMAGE XSH [replacement|installed-tools]}")
input_root=$(realpath "${2:?input root}")
previous_output=$(realpath "${3:?previous output root}")
tools_image=$(docker image inspect --format '{{.Id}}' "${4:?saved tools image}")
xsh=$(realpath "${5:?frozen host xsh}")
mode=${6:-replacement}
case "$mode" in
  replacement) ;;
  installed-tools) ;;
  *) exit 2 ;;
esac
case "$input_root" in "$repository"/.work/*) ;; *) exit 2 ;; esac
case "$previous_output" in "$repository"/.work/*) ;; *) exit 2 ;; esac
source "$repository/tests/integration/self_hosting_lock.sh"
self_hosting_lock "$input_root.lock" LAPUTA_SELF_HOSTING_INPUT_LOCK_FD
self_hosting_lock "${previous_output}.lock" LAPUTA_SELF_HOSTING_OUTPUT_LOCK_FD
self_hosting_disk_lock "$repository" "$previous_output"
export TMPDIR="$repository/.work/tmp"
mkdir -p "$TMPDIR"
work=$(mktemp -d "$TMPDIR/self-hosting-successor.XXXXXXXX")
build_uid=$(id -u)
build_gid=$(id -g)
docker run --rm --user 0:0 --network none --memory 1g \
  --mount "type=bind,src=$previous_output,dst=/input,readonly" \
  --mount "type=bind,src=$work,dst=/extract" \
  "$tools_image" /usr/sbin/debugfs -R 'rdump /successor /extract' /input/output.ext4
docker run --rm --user 0:0 --network none --memory 128m \
  --mount "type=bind,src=$work,dst=/extract" \
  "$tools_image" /bin/chown -R "$build_uid:$build_gid" /extract
successor_output="$work/successor"
test -f "$successor_output/current/generation.json"
cp "$successor_output/current/generation.json" "$input_root/inputs/generation-B.json"
runtime_input="$work/runtime-input"
mkdir -p "$runtime_input/inputs"
for name in laputa seed-A generation-A.json generation-B.json; do
  cp -R "$input_root/inputs/$name" "$runtime_input/inputs/$name"
done
if test "$mode" = installed-tools; then
  cp "$input_root/inputs/previous-os-release" "$runtime_input/inputs/previous-os-release"
  cp "$input_root/inputs/development-os-release" "$runtime_input/inputs/development-os-release"
fi
XSH_MODULE_PATH="$repository" "$xsh" "$repository/pm.xsh" -- store extract \
  "$successor_output/current/build-plan.json" --store "$input_root/inputs/artifacts-A" \
  --package linux --path boot/vmlinuz --output "$successor_output/selected-kernel"
# Keep the original Bash-owned descriptors open for the entire typed journey.
XSH_MODULE_PATH="$repository" "$xsh" "$repository/seed/self_hosting_successor.xsh" -- \
  "$mode" "$repository" "$runtime_input" "$previous_output" "$successor_output" "$work" "$tools_image" "$xsh"
