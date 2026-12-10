#!/bin/sh
set -eu

# Run from the Jido package root, with its dev dependencies installed.
export MIX_ENV=dev
mix compile
if mix help doctor >/dev/null 2>&1; then
  exec mix doctor "$@"
fi

doctor_dir=$(mktemp -d "${TMPDIR:-/tmp}/jido-doctor.XXXXXX")
trap 'rm -rf -- "$doctor_dir"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Match the Doctor version in Jido's lock file when this fallback was added.
mix hex.package fetch doctor 0.23.0 --unpack --output "$doctor_dir/doctor"
decimal_ebin=$(mix run --no-compile --no-start -e 'IO.puts(:code.lib_dir(:decimal, :ebin))')
mkdir "$doctor_dir/ebin"
find "$doctor_dir/doctor/lib" -name '*.ex' -exec \
  elixirc -pa "$decimal_ebin" -o "$doctor_dir/ebin" {} +

# Keep the temporary Doctor code path throughout the task's compile step.
MIX_PATH="$doctor_dir/ebin${MIX_PATH:+:$MIX_PATH}" \
  mix do compile --no-prune-code-paths + doctor "$@"
