# Claude Code guide

The shared project guide is imported below. Keep durable project knowledge in `AGENTS.md`, which Codex also reads. Put only Claude-specific instructions in this file.

@AGENTS.md

Local operational context, untracked and absent on other machines:

@tmp/codex-context.md

## Starting a session

- `./ai_resume.sh claude [task]` starts a session with the local context and the newest handoff sections in the prompt. When Claude is started any other way, read the top sections of `tmp/codex-handoff.md` before substantive work.
- The `codex-` filenames are historical. Codex and Claude share both files, so update them in place rather than creating Claude copies.

## Running commands

- Shell state does not persist between Bash calls. Load the environment in each call that needs Rails, PostgreSQL, or source PDFs: `set -a; source .envrc; set +a`. Never print its values.
- Redirect stdin for `rails runner` (`</dev/null`) and filter stderr. `pdftotext -v` prints a version banner for every PDF, which can push real output out of `tail`.
- For analysis against the database, wrap queries in a transaction with `SET TRANSACTION READ ONLY`.
- Do not start paid AI conversions, production commands, or data repairs unless the current task asks for them. Earlier approvals recorded in the handoff do not carry over.
