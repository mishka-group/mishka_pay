# Guardrails

The full gate is `mix ci` (it runs in the test env; the steps are the `ci` alias of `mix.exs`). CI on GitHub
(`.github/workflows/ci.yml`, see `.claude/skills/mishka-ci/`) runs its own set through the shared Mishka workflow: the audits, the compile, the
format, Credence, Sobelow and the tests, with Postgres and Stripe's mock server, and it compiles the demo. What only `mix ci` runs is
marked below. No rule a tool holds is repeated in `AGENTS.md`.

One-time per clone: `git config core.hooksPath .githooks`.

| Step | Tool | Catches |
|---|---|---|
| Dangerous git | `.claude/hooks/block-dangerous-git.sh` | push, hard reset, clean, forced branch delete by an agent. It matches text: the rule is what holds |
| Not to be undone | `permissions` in `.claude/settings.json` | a forced push, a lost stash, a Hex release, a read of a `.env` file; a PR merge asks |
| Commit hook | `.githooks/pre-commit` | format and `credo --strict` on staged files |
| Push hook | `.githooks/pre-push` | says how far the branch is behind `master`, and that code changed with no test; it never stops a push |
| Audit | `mix hex.audit`, `mix deps.audit`; in CI also `mix deps.unlock --check-unused` | retired or vulnerable packages, unused locks |
| Compile | `mix compile --warnings-as-errors` | every warning |
| Format | `mix format --check-formatted` | style drift |
| Spark DSL | `mix spark.formatter --check`, `mix spark.cheat_sheets --check` | stale `locals_without_parens`, a stale DSL page |
| Lint | `mix credo --strict` (with `ex_slop` and `jump_credo_checks`, `.credo.exs`) | bugs, smells, patterns written by habit |
| Patterns | `mix mishka_pay.credence` (`test/support/mix/tasks/`) | code that works but is written the slow or roundabout way |
| Messages | `mix gettext.extract --check-up-to-date`, only in `mix ci` | a sentence that is not in the template |
| Security | `mix sobelow --config` (`.sobelow-conf`) | unsafe code and config |
| Types | `mix dialyzer` (exceptions in `.dialyzer_ignore.exs`), only in `mix ci` | wrong shapes |
| Copies | `mix ex_dna --max-clones 0`, only in `mix ci` | copied code |
| Tests | `mix test`; in CI with `--warnings-as-errors` | behaviour |
| Stripe for real | `.github/workflows/stripe-live.yml` | a sandbox that answers otherwise than our stand-ins |
| Licenses | `reuse lint` (`.github/workflows/reuse.yml`, started by hand) | a file with no SPDX header or entry; it names older ones today (`TODO.md`) |

**What the first two rows do not hold.** Both match the text of a command, not what it does: a script, an
alias or `git -C <dir> push --force` passes, and an `Edit`
rule does not see a program that writes the file itself, nor a `Read` rule a `grep -r` or a script that prints it. They stop a slip. What must hold whoever runs
it needs branch protection on GitHub. A command that is refused goes to the owner, never to another
spelling. The settings count only in a session started at the root of this repo.

## Project checks

Rules no general tool knows become tests here. A `FRICTION.md` row seen twice becomes one.

| Check | Where | Catches |
|---|---|---|
| The files for agents are true | `test/mishka_pay/agent_files_test.exs` | a hard rule taken out, renamed or renumbered; a page under `docs/` the index cannot reach, an ADR missing from the list or a heading, a number used twice, a link or path to nothing; `AGENTS.md` over 2,600 words, a page of `docs/principles/` over 600 or without its line |
| The usage rules are true | `mix mishka_pay.usage_rules` (`test/support/mix/tasks/`), in `mix ci` | a module, a function or a page that `usage-rules.md`, `usage-rules/` or `AGENTS.md` names and that is not there |
| A provider keeps its contract | `use MishkaPay.ProviderCase`, in the test of each provider | a missing callback, a capability with no call, a webhook taken without a signature |
| The DSL has its entries | `mix spark.formatter --check`, `mix spark.cheat_sheets --check` | a kind or an option added without its page |
