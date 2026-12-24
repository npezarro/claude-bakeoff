# Sandboxed arms and the suite runner

## Sandboxed arms (`BAKE_SANDBOX=1`, `bake-n`)

An isolated `CLAUDE_CONFIG_DIR` stops host guidance from loading, but an arm still runs as the operator and can read the operator's files, including a task's answer key. With `BAKE_SANDBOX=1`, each arm runs as a separate unprivileged user.

- **Setup (once, as root):** `sudo bash bin/sandbox-setup.sh <operator-user> <claude-code-version>` creates users `bakearm1`/`bakearm2`, installs the pinned CLI under `/opt/bakeoff-cli/`, and adds the sudoers rule. It refuses unless the operator's home is mode 700, 750 or 710. Each arm user then needs an `~/oauth.env` setup-token file (command in the script header).
- **Scripts:** `platforms/cli.sh` hands off to `bin/sandbox-arm.sh`, which runs the installed copy of `bin/sandbox-inner.sh`. Re-run setup after editing `sandbox-inner.sh`.
- **Instructions load differently:** the recipe is installed as the user-level `CLAUDE.md` and the workspace keeps its own project `CLAUDE.md`. Unsandboxed bakes copy the recipe over the workspace `CLAUDE.md`.
- **Env vars:** `BAKE_SANDBOX_USERS` (default `bakearm1 bakearm2`), `BAKE_DISALLOWED_TOOLS` (default blocks notification, remote-trigger, cron and message tools).
- Users are assigned to arms in order and reused: with more arms than users, two arms share a user and are not isolated from each other.

## Suite runner (`bin/suite.sh`, not an `arena` subcommand)

```bash
bin/suite.sh <manifest> --envs BASELINE CANDIDATE [--prefix ID] [--workers 3] [--raw DIR]
bin/suite.sh <manifest> --envs BASELINE CANDIDATE --report   # aggregate only, safe mid-run
```

- **Manifest:** one `<task> <replicates> <category>` per line, `#` comments.
- **Resumable:** re-running the same command skips finished items. An infra failure is re-baked once.
- **Output:** `suite-runs/<prefix>/` (log, per-item logs, `report.md`). This directory is not in `.gitignore`; do not commit it.
- **Graders:** a task with a `grader/` dir is graded with `grader_cmd:` from its `task.yaml` (default `python3 grade.py`).
- **Env vars:** `JUDGES` (`model:tag` list, default two Fable judges), `SUITE_REPS` (overrides replicate counts), `USAGE_GATE_CMD` (unset means no gate; waits when 5h usage is over 75), `STOP_7D` (default 70), `MEM_MIN_MB` (default 1800), `BAKE_SANDBOX`, `BAKE_EFFORT`.
- **`JUDGE_DUMP=changed`** (the suite's default; `judge-cap.sh` alone defaults to `full`): judges see only new, modified and deleted files relative to the task's seed workspace.
- **Verdict rules** are in the `bin/suite-report.py` docstring.
