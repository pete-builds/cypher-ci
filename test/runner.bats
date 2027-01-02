#!/usr/bin/env bats

setup() {
  ROOT="$BATS_TEST_DIRNAME/.."
  export FAKE="$BATS_TEST_TMPDIR/fake" CYPHER_CI_CONFIG="$BATS_TEST_TMPDIR/config" CYPHER_CI_STATE="$BATS_TEST_TMPDIR/state"
  export PATH="$BATS_TEST_DIRNAME/stubs:$PATH"
  mkdir -p "$FAKE/vms" "$CYPHER_CI_CONFIG" "$CYPHER_CI_STATE"
  touch "$FAKE/calls" "$FAKE/alerts"
  echo demo >"$CYPHER_CI_CONFIG/repos"
  (umask 077 && echo SECRET-TOKEN >"$CYPHER_CI_CONFIG/token")
  cat >"$CYPHER_CI_CONFIG/config.sh" <<CFG
OWNER=someone
BLOCKED_TARGETS="\${TEST_TARGETS-192.0.2.1 22}"
JOB_POLL_SECONDS=0.2
IDLE_TIMEOUT=\${TEST_IDLE:-60}
JOB_TIMEOUT=\${TEST_TIMEOUT:-60}
ALERT_CMD="$BATS_TEST_DIRNAME/stubs/alert"
CFG
  job 101 queued '"cypher"'
}

job() { echo "{\"jobs\":[{\"id\":$1,\"status\":\"$2\",\"labels\":[$3]}]}" >"$FAKE/jobs.json"; }
no_vms() { [ -z "$(ls "$FAKE/vms")" ]; }
called() { grep -qF -- "$1" "$FAKE/calls"; }

@test "a job runs in an isolated VM and the VM is deleted" {
  run "$ROOT/run-job.sh" demo 101 1
  [ "$status" -eq 0 ]
  [ "$(cat "$FAKE/jit")" = JITBLOB ]
  called '--net-softnet-block=out @host'
  no_vms
}

@test "the token never appears in curl arguments" {
  run "$ROOT/run-job.sh" demo 101 1
  grep -qF SECRET-TOKEN "$FAKE/curl-stdin"
  ! grep -qF SECRET-TOKEN "$FAKE/curl-args" || false
}

refuses_token() {
  run "$ROOT/run-job.sh" demo 101 1
  [ "$status" -ne 0 ]
  [ ! -e "$FAKE/curl-stdin" ]
  ! called 'tart clone' || false
}

@test "a token file that others can read is refused" {
  chmod 640 "$CYPHER_CI_CONFIG/token"
  refuses_token
}

@test "a token file with an ACL is refused" {
  chmod +a "everyone allow read" "$CYPHER_CI_CONFIG/token"
  refuses_token
}

@test "a link to a token file is refused" {
  mv "$CYPHER_CI_CONFIG/token" "$CYPHER_CI_CONFIG/real"
  ln -s real "$CYPHER_CI_CONFIG/token"
  chmod -h 600 "$CYPHER_CI_CONFIG/token"
  refuses_token
}

@test "a token file its owner cannot read is refused" {
  chmod 200 "$CYPHER_CI_CONFIG/token"
  refuses_token
}

@test "a missing token file stops the job" {
  rm "$CYPHER_CI_CONFIG/token"
  refuses_token
}

@test "a public repo is refused before any VM starts" {
  PRIVATE=false run "$ROOT/run-job.sh" demo 101 1
  [ "$status" -ne 0 ]
  ! called 'tart clone' || false
}

@test "an API failure counts as not private" {
  API_FAILS=1 run "$ROOT/run-job.sh" demo 101 1
  [ "$status" -ne 0 ]
  ! called 'tart clone' || false
}

@test "a failed isolation check stops before GitHub gives us a runner" {
  PROBE_EXIT=1 run "$ROOT/run-job.sh" demo 101 1
  [ "$status" -ne 0 ]
  ! called generate-jitconfig || false
  no_vms
}

@test "a full disk stops the job" {
  FREE_GB=5 run "$ROOT/run-job.sh" demo 101 1
  [ "$status" -ne 0 ]
  ! called 'tart clone' || false
}

@test "a job over the time limit loses its VM and its runner" {
  TEST_TIMEOUT=1 JOB_SECONDS=30 run "$ROOT/run-job.sh" demo 101 1
  [ "$status" -ne 0 ]
  called 'DELETE /repos/someone/demo/actions/runners/55'
  no_vms
}

@test "a runner with nothing to do gives up its slot" {
  BUSY=false TEST_IDLE=1 JOB_SECONDS=30 run "$ROOT/run-job.sh" demo 101 1
  [ "$status" -eq 0 ]
  no_vms
}

@test "a busy runner outlives the idle limit" {
  BUSY=true TEST_IDLE=1 JOB_SECONDS=3 run "$ROOT/run-job.sh" demo 101 1
  [ "$status" -eq 0 ]
  [[ "$output" == *finished* ]]
}

@test "stopping a worker deletes its VM" {
  JOB_SECONDS=30 "$ROOT/run-job.sh" demo 101 1 >/dev/null 2>&1 3>&- &
  pid=$!
  for _ in $(seq 50); do [ ! -s "$FAKE/jit" ] || break; sleep 0.1; done
  [ -s "$FAKE/jit" ]
  kill "$pid"
  wait "$pid" || true
  no_vms
}

@test "a VM that cannot be deleted raises an alert" {
  DELETE_FAILS=1 run "$ROOT/run-job.sh" demo 101 1 3>&-
  grep -qF 'could not confirm that VM' "$FAKE/alerts"
  rm -f "$FAKE"/vms/*
}

@test "the supervisor runs a queued job and frees the slot" {
  SUPERVISOR_ONCE=1 run "$ROOT/supervisor.sh"
  [ "$status" -eq 0 ]
  [ "$(cat "$FAKE/jit")" = JITBLOB ]
  [ ! -e "$CYPHER_CI_STATE/supervisor.pid" ]
  no_vms
}

@test "the supervisor ignores jobs meant for other runners" {
  for labels in '"ubuntu-latest"' '"self-hosted"' '"self-hosted","cypher"' '"cypher","x64"'; do
    job 101 queued "$labels"
    SUPERVISOR_ONCE=1 run "$ROOT/supervisor.sh"
    [ "$status" -eq 0 ]
  done
  ! called 'tart clone' || false
}

@test "the supervisor removes only its own leftover VMs" {
  job 101 completed '"cypher"'
  touch "$FAKE/vms/ci-job-1-9" "$FAKE/vms/ci-golden"
  SUPERVISOR_ONCE=1 run "$ROOT/supervisor.sh"
  [ "$(ls "$FAKE/vms")" = ci-golden ]
}

@test "a runner failure alerts once and pauses the repo" {
  PROBE_EXIT=1 SUPERVISOR_ONCE=1 run "$ROOT/supervisor.sh"
  PROBE_EXIT=1 SUPERVISOR_ONCE=1 run "$ROOT/supervisor.sh"
  [ "$(wc -l <"$FAKE/alerts")" -eq 1 ]
}

@test "a second supervisor refuses to start" {
  exec 8>"$CYPHER_CI_STATE/supervisor.lock"
  lockf -s -t 0 8
  SUPERVISOR_ONCE=1 run "$ROOT/supervisor.sh" 8>&-
  [ "$status" -ne 0 ]
  ! called 'tart' || false
}

@test "a pid file left by a crash does not block a restart" {
  echo $$ >"$CYPHER_CI_STATE/supervisor.pid"
  SUPERVISOR_ONCE=1 run "$ROOT/supervisor.sh"
  [ "$status" -eq 0 ]
}

@test "a queued job on the second page is found" {
  jq -nc '{jobs: [range(100) | {id: ., status: "completed", labels: ["cypher"]}]}' >"$FAKE/jobs2.json"
  mv "$FAKE/jobs.json" "$FAKE/keep"; mv "$FAKE/jobs2.json" "$FAKE/jobs.json"; mv "$FAKE/keep" "$FAKE/jobs2.json"
  SUPERVISOR_ONCE=1 run "$ROOT/supervisor.sh"
  called 'tart clone ci-golden ci-job-1-101'
}

@test "no private targets means no job" {
  TEST_TARGETS=' ' run "$ROOT/run-job.sh" demo 101 1
  [ "$status" -ne 0 ]
  ! called generate-jitconfig || false
}

@test "an unreadable VM list raises an alert" {
  LIST_FAILS=1 run "$ROOT/run-job.sh" demo 101 1
  grep -qF 'could not confirm that VM' "$FAKE/alerts"
}

@test "one unreadable repo alerts even while another works" {
  printf 'demo\nlost\n' >"$CYPHER_CI_CONFIG/repos"
  job 101 completed '"cypher"'
  mkdir -p "$CYPHER_CI_STATE/failures"
  echo 9 >"$CYPHER_CI_STATE/failures/lost"
  BROKEN_REPO=lost SUPERVISOR_ONCE=1 run "$ROOT/supervisor.sh"
  grep -qF 'cannot read lost' "$FAKE/alerts"
}

@test "an image build replaces the old image" {
  echo old >"$FAKE/vms/ci-golden"
  run "$ROOT/build-image.sh"
  [ "$status" -eq 0 ]
  [ "$(ls "$FAKE/vms")" = ci-golden ]
  [ ! -s "$FAKE/vms/ci-golden" ]
}

@test "a failed swap puts the old image back" {
  echo old >"$FAKE/vms/ci-golden"
  RENAME_FAILS_TO=ci-golden run "$ROOT/build-image.sh"
  [ "$status" -ne 0 ]
  [ "$(cat "$FAKE/vms/ci-golden")" = old ]
}

@test "a swap cut short by a crash is undone by the next build" {
  echo old >"$FAKE/vms/ci-golden-swap"
  PROBE_EXIT=1 run "$ROOT/build-image.sh"
  [ "$status" -ne 0 ]
  [ "$(cat "$FAKE/vms/ci-golden")" = old ]
}

@test "an unreadable VM list stops the build before it deletes anything" {
  echo old >"$FAKE/vms/ci-golden-swap"
  LIST_FAILS=1 run "$ROOT/build-image.sh"
  [ "$status" -ne 0 ]
  [ "$(cat "$FAKE/vms/ci-golden-swap")" = old ]
}

@test "enroll refuses a repo with its own self-hosted jobs" {
  echo $$ >"$CYPHER_CI_STATE/supervisor.pid"
  WORKFLOW='CI_RUNS_ON [Self-Hosted, Linux]' run "$ROOT/enroll.sh" other
  [ "$status" -ne 0 ]
  ! called 'gh variable set' || false
}

@test "enroll accepts a folder named Self-Hosted" {
  echo $$ >"$CYPHER_CI_STATE/supervisor.pid"
  WORKFLOW='vars.CI_RUNS_ON in apps/Self-Hosted/web' run "$ROOT/enroll.sh" other
  [ "$status" -eq 0 ]
  called 'gh variable set CI_RUNS_ON --repo someone/other'
}

@test "enroll refuses a self-hosted label beside such a folder" {
  echo $$ >"$CYPHER_CI_STATE/supervisor.pid"
  WORKFLOW='CI_RUNS_ON apps/Self-Hosted/web runs-on: self-hosted' run "$ROOT/enroll.sh" other
  [ "$status" -ne 0 ]
  ! called 'gh variable set' || false
}

@test "enroll refuses a public repo" {
  PRIVATE=false run "$ROOT/enroll.sh" other
  [ "$status" -ne 0 ]
  ! called 'gh variable set' || false
}

@test "enroll refuses when no workflow reads the switch" {
  echo $$ >"$CYPHER_CI_STATE/supervisor.pid"
  run "$ROOT/enroll.sh" other
  [ "$status" -ne 0 ]
  ! called 'gh variable set' || false
}

@test "enroll then unenroll" {
  echo $$ >"$CYPHER_CI_STATE/supervisor.pid"
  WORKFLOW='runs-on: vars.CI_RUNS_ON' run "$ROOT/enroll.sh" other
  [ "$status" -eq 0 ]
  called 'gh variable set CI_RUNS_ON --repo someone/other'
  grep -qx other "$CYPHER_CI_CONFIG/repos"
  run "$ROOT/unenroll.sh" other
  [ "$status" -eq 0 ]
  ! grep -qx other "$CYPHER_CI_CONFIG/repos" || false
  grep -qx demo "$CYPHER_CI_CONFIG/repos"
}
