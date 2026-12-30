# cypher-ci

Runs GitHub Actions jobs for private repos on an Apple Silicon Mac. Every job gets its own
Linux VM, which is deleted when the job ends.

## How it works

1. `supervisor.sh` asks GitHub for queued jobs on the enrolled repos.
2. For each one, `run-job.sh` clones a prepared Ubuntu image with [Tart](https://tart.run) and boots it.
3. It checks that the VM cannot reach this Mac or the private network. If it can, the job does not start.
4. It asks GitHub for a single-use runner config and passes only that to the VM.
5. The VM runs one job. Then it is deleted, also after a cancel, a crash or the 60 minute limit.

The GitHub token stays in a file on the Mac that only your user can read. The VM never sees it.

**Private repos only.** A public repo takes pull requests from strangers, and their code would run
on this Mac. `enroll.sh` refuses a public repo, and `run-job.sh` checks again before every job.

## Set up

Needs macOS 26 or later, Tart 2.42, softnet 0.26, `jq` and `gh`.

1. Install softnet: `sudo bash softnet-root-setup.sh /path/to/softnet`
2. Make a fine-grained GitHub token for the repos you will enroll, with Administration read and
   write and Actions read. Store it in `~/.config/cypher-ci/token` with mode 600. The keychain does not work here: it is locked for background jobs.
3. Write `~/.config/cypher-ci/config.sh`:

   ```bash
   OWNER=your-github-user
   ALERT_CMD=/path/to/a/program/that/takes/one/message
   # Live private addresses that no VM may reach.
   BLOCKED_TARGETS="192.0.2.10 22
   192.0.2.20 443"
   ```

4. `./build-image.sh`
5. `./selftest.sh`. Stop here if it fails.
6. `./install.sh` loads the launchd jobs: the supervisor, and an image rebuild every Sunday.

## Move a repo

In the repo's workflows, change `runs-on: ubuntu-latest` to:

```yaml
runs-on: ${{ fromJSON(vars.CI_RUNS_ON || '"ubuntu-latest"') }}
```

Then `./enroll.sh REPO`. It refuses a repo whose workflows also name `self-hosted` runners, because
GitHub matches jobs by label and could mix them up. To go back, `./unenroll.sh REPO`. `./status.sh` shows what is running.

Keep releases, deploys and any job with a write secret on GitHub's runners.

## Limits

- **The VMs are ARM64.** GitHub's `ubuntu-latest` is x86-64. A job that needs x86 tools or images fails here.
- The image is small. Workflows must install their tools with `setup-*` steps.
- If this Mac is off, jobs for enrolled repos wait. Nothing moves them back automatically yet.
- GitHub stops accepting old runner versions. `./status.sh` shows the pinned and the latest one.
  To update, change the version and hash in `guest/provision.sh` and rebuild.

## Tests

`bats test` uses a fake Tart and a fake GitHub, and needs macOS for `lockf`. `selftest.sh` uses a real VM.
