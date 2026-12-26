#!/usr/bin/env bash
# Measures Mix build-lock contention between concurrent local builds, and checks
# that a cancelled build leaves a concurrent build correct. See the "Concurrent
# local builds" section of CONTRIBUTING.md.
#
#   tools/build_isolation/check.sh contention   # two writers, one checkout
#   tools/build_isolation/check.sh cancel       # two revisions, one is killed
#   tools/build_isolation/check.sh all
#
# Both modes compare a shared build root with isolated roots set through Mix's
# own MIX_BUILD_ROOT variable. Mix locking stays enabled. Run from the
# repository root after `mix deps.get`. MIX_ENV defaults to dev. The first run
# of each isolated root compiles all dependencies, so expect several minutes.
# Each mode prints one result line per writer and exits non-zero when a check
# fails.
set -euo pipefail

repo=$(git rev-parse --show-toplevel)
export MIX_ENV=${MIX_ENV:-dev}
work=$(mktemp -d "${TMPDIR:-/tmp}/jido-build-isolation.XXXXXX")
failures=0
worktrees=()

cleanup() {
  for tree in "${worktrees[@]}"; do
    git -C "$repo" worktree remove --force "$tree" >/dev/null 2>&1 || true
  done
  if ((${#worktrees[@]})); then git -C "$repo" worktree prune; fi
  rm -rf "$work"
}
trap cleanup EXIT

now_ms() { echo $((${EPOCHREALTIME/./} / 1000)); }

# Prefixes each output line with a millisecond timestamp.
stamp() { while IFS= read -r line; do printf '%s %s\n' "$(now_ms)" "$line"; done; }

fail() {
  echo "FAIL $*" >&2
  failures=$((failures + 1))
}

# start_writer NAME DIR ROOT CMD... runs CMD in DIR in the background. An empty
# ROOT keeps the project's default build path. Sets writer_pid to the BEAM PID.
start_writer() {
  local name=$1 dir=$2 root=$3
  shift 3
  local -a env=(MIX_DEPS_PATH="$repo/deps")
  [[ -n $root ]] && env+=(MIX_BUILD_ROOT="$root")
  now_ms >"$work/$name.start"
  (cd "$dir" && exec env "${env[@]}" "$@") > >(stamp >"$work/$name.log") 2>&1 &
  writer_pid=$!
}

# Waits until the writer's log matches the extended regex PATTERN.
await_line() {
  local name=$1 pattern=$2 deadline=$(($(now_ms) + 600000))
  until grep -Eq -- "$pattern" "$work/$name.log" 2>/dev/null; do
    (($(now_ms) < deadline)) || { fail "$name never printed '$pattern'"; return 1; }
    sleep 0.05
  done
}

# finish_writer NAME PID waits for the writer and records its exit status.
finish_writer() {
  local rc=0
  wait "$2" || rc=$?
  now_ms >"$work/$1.end"
  echo "$rc" >"$work/$1.rc"
  sleep 0.2 # let the timestamping reader drain
}

# Prints one result line. lock_wait_ms runs from the first lock message to the
# next line, which Mix prints after it takes the lock. compile_ms is the rest.
report() {
  local name=$1 build=$2 start end wait_ms=0 first next
  start=$(<"$work/$name.start")
  end=$(<"$work/$name.end")
  first=$(grep -m1 'Waiting for lock' "$work/$name.log" | cut -d' ' -f1 || true)
  if [[ -n $first ]]; then
    next=$(awk -v t="$first" '$1 >= t && !/Waiting for lock/ {print $1; exit}' "$work/$name.log")
    wait_ms=$((${next:-$end} - first))
  fi
  printf '%-22s rc=%-3s lock_wait_ms=%-7s compile_ms=%-7s total_ms=%-7s disk_kb=%s\n' \
    "$name" "$(<"$work/$name.rc")" "$wait_ms" "$((end - start - wait_ms))" "$((end - start))" \
    "$(du -sk "$build" 2>/dev/null | cut -f1)"
}

waited() { grep -q 'Waiting for lock' "$work/$1.log"; }

# Builds ROOT for DIR once, so a race measures only the project compile.
warm() {
  local dir=$1 root=$2
  echo "warming ${root:-$dir/_build}"
  (cd "$dir" && env MIX_DEPS_PATH="$repo/deps" ${root:+MIX_BUILD_ROOT="$root"} mix compile >"$work/warm.log" 2>&1) ||
    { cat "$work/warm.log" >&2; fail "warm build of ${root:-$dir} failed"; return 1; }
}

# race LABEL ROOT_B: writer A uses the default build path, writer B uses ROOT_B
# (empty for shared). B starts once A holds the lock and is compiling.
race() {
  local label=$1 root_b=$2 pid_a pid_b
  start_writer "$label-a" "$repo" "" mix compile --force
  pid_a=$writer_pid
  await_line "$label-a" "Compiling" || true
  start_writer "$label-b" "$repo" "$root_b" mix compile --force
  pid_b=$writer_pid
  finish_writer "$label-a" "$pid_a"
  finish_writer "$label-b" "$pid_b"
  report "$label-a" "$repo/_build/$MIX_ENV"
  report "$label-b" "${root_b:-$repo/_build}/$MIX_ENV"
}

contention() {
  local isolated="$repo/_build/isolation-check"
  echo "== contention: two writers in one checkout (MIX_ENV=$MIX_ENV)"
  warm "$repo" ""
  rm -rf "$isolated"
  local cold_start cold_end
  cold_start=$(now_ms)
  warm "$repo" "$isolated"
  cold_end=$(now_ms)
  echo "isolated root cold build: total_ms=$((cold_end - cold_start)) disk_kb=$(du -sk "$isolated/$MIX_ENV" | cut -f1)"

  race shared ""
  waited shared-b || fail "shared writer B did not wait for the build lock"
  race isolated "$isolated"
  if waited isolated-b; then fail "isolated writer B waited for a lock"; fi
  for name in shared-a shared-b isolated-a isolated-b; do
    [[ $(<"$work/$name.rc") == 0 ]] || fail "$name exited $(<"$work/$name.rc")"
  done
  rm -rf "$isolated"
}

# Adds a detached worktree whose probe module reports REVISION.
make_tree() {
  local tree="$work/tree-$1"
  git -C "$repo" worktree add --quiet --detach "$tree" HEAD
  worktrees+=("$tree")
  mkdir -p "$tree/lib/jido"
  printf 'defmodule Jido.BuildIsolationProbe do\n  def revision, do: "%s"\nend\n' "$1" \
    >"$tree/lib/jido/build_isolation_probe.ex"
}

# Prints the probe revision and source file that ROOT loads for TREE.
probe() {
  (cd "$1" && env MIX_DEPS_PATH="$repo/deps" MIX_BUILD_ROOT="$2" mix run --no-compile --no-start -e \
    'm = Jido.BuildIsolationProbe; IO.puts("#{m.revision()} #{m.module_info(:compile)[:source]}")' 2>&1 | tail -1)
}

# cancel_race LABEL ROOT_A ROOT_B SIGNAL: A and B compile different revisions.
# A is killed while it compiles. B must exit 0 and load revision b from tree b.
cancel_race() {
  local label=$1 root_a=$2 root_b=$3 signal=$4 pid_a pid_b got
  start_writer "$label-a" "$work/tree-a" "$root_a" mix compile --force
  pid_a=$writer_pid
  await_line "$label-a" "Compiling" || true
  start_writer "$label-b" "$work/tree-b" "$root_b" mix compile --force
  pid_b=$writer_pid
  # Kill A only after B waits for the lock (shared) or compiles (isolated).
  await_line "$label-b" "Waiting for lock|Compiling" || true
  kill "-$signal" "$pid_a"
  finish_writer "$label-a" "$pid_a"
  finish_writer "$label-b" "$pid_b"
  report "$label-a" "$root_a/$MIX_ENV"
  report "$label-b" "$root_b/$MIX_ENV"
  if grep -q 'Generated jido app' "$work/$label-a.log"; then fail "$label-a finished before it was cancelled"; fi
  [[ $(<"$work/$label-b.rc") == 0 ]] || fail "$label-b exited $(<"$work/$label-b.rc") after A was cancelled"
  got=$(probe "$work/tree-b" "$root_b")
  echo "$label-b loads: $got"
  [[ $got == "b $work/tree-b/lib/jido/build_isolation_probe.ex" ]] || fail "$label-b loaded the wrong module: $got"
}

# After a cancelled race, A rebuilds without --force. Prints what A loads.
rebuild_a() {
  (cd "$work/tree-a" && env MIX_DEPS_PATH="$repo/deps" MIX_BUILD_ROOT="$1" mix compile >"$work/rebuild.log" 2>&1) ||
    fail "tree a rebuild in $1 failed"
  probe "$work/tree-a" "$1"
}

cancel() {
  local shared="$work/shared" signal=${CANCEL_SIGNAL:-KILL} got
  echo "== cancel: two revisions, writer A killed with SIG$signal (MIX_ENV=$MIX_ENV)"
  make_tree a
  make_tree b
  # Seed each root from the warm default build; Mix rebuilds anything stale.
  for root in "$shared" "$work/root-a" "$work/root-b"; do
    mkdir -p "$root"
    [[ -d $repo/_build/$MIX_ENV ]] && cp -a "$repo/_build/$MIX_ENV" "$root/"
  done
  warm "$work/tree-a" "$work/root-a"
  warm "$work/tree-b" "$work/root-b"
  warm "$work/tree-a" "$shared"

  cancel_race cancel-shared "$shared" "$shared" "$signal"
  waited cancel-shared-b || fail "shared writer B did not wait for the build lock"
  got=$(rebuild_a "$shared")
  echo "shared root, tree a rebuilt after B: loads $got"

  cancel_race cancel-isolated "$work/root-a" "$work/root-b" "$signal"
  if waited cancel-isolated-b; then fail "isolated writer B waited for a lock"; fi
  got=$(rebuild_a "$work/root-a")
  echo "isolated root, tree a rebuilt after cancel: loads $got"
  [[ $got == "a $work/tree-a/lib/jido/build_isolation_probe.ex" ]] || fail "tree a did not recover in its own root: $got"
}

case ${1:-all} in
  contention) contention ;;
  cancel) cancel ;;
  all) contention && cancel ;;
  *) echo "usage: $0 [contention|cancel|all]" >&2; exit 2 ;;
esac

if ((failures)); then
  echo "build isolation check FAILED ($failures)" >&2
  exit 1
fi
echo "build isolation check ok"
