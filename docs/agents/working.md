# Working here: clones, tests, who uses this, gaps

## Tests on their own

`mix test`, with no `MIX_ENV` exported. A fresh clone needs, in this order:

1. `mix deps.get`.
2. Postgres and Stripe's mock server: the two `docker run` lines of `AGENTS.md`, "Run it". Without the mock server the tests
   tagged `stripe_mock` are left out, and the rest runs.
3. The migrations of the test resources, which are in no commit: `MIX_ENV=test POSTGRES_PORT=5433 mix ash.codegen <name>`.
4. `POSTGRES_PORT=5433 mix test`, which makes the database itself.

## Which repo a fix goes to

Put each fix in the repo that owns the behaviour (the table of `AGENTS.md`). Nothing is pushed to `master` directly:
`.claude/hooks/block-dangerous-git.sh` refuses `git push` from an agent's shell: leave the branch
committed and say so, and the owner (or a session the owner allows) pushes it and opens the PR.
When a fix needs another package's new release, that package is released first.

## Skills

`.claude/skills/` holds Mishka's skills (code design, CI, release, localize, verify), the Elixir skill and Matt
Pocock's engineering skills (MIT).

What the tree does not say:

- `examples/shop` is a Phoenix app of its own, with its own `mix.exs`, formatter and database. CI only compiles it and checks its format. It has
  its own `.env`, which is in no commit.
- `documentation/dsls/` is written by `mix spark.cheat_sheets`, and `priv/repo/migrations` and `priv/resource_snapshots` by
  `mix ash.codegen`; the last two are ignored by git.
- `test/support/mix/tasks/` holds two checks that `mix ci` runs, `mishka_pay.credence` and `mishka_pay.usage_rules`. They are not
  in the package.
- `.mnesia/` is the plugin registry of a test run, on disk and ignored by git.
- The skill of this repo alone is `mishka-pay-provider`: adding a provider or a capability, end to end.

## Who uses it

`docs/STRUCTURE.md` shows who depends on this library. Before you change what others call, search the callers in the sibling
checkouts (`../<name>`) or on GitHub. A caller with a sibling checkout compiles it, one without it takes the Hex release: say which
one you tried.

## Working in parallel

The owner's checkouts are read only. Each agent works in its own clone or worktree. A task is done when everything it made is
committed on its PR branch. A worktree is removed only after its commits are proven to be there
(`git branch --contains <commit>`, `git status` clean, no stash), so no code is lost.

**One branch per repo.** Before a task ends, check every worktree and temporary branch: each commit is on the repo's one PR branch.

## Learn from the existing code

Hard rule 3 in full. Before writing a new piece, find the same shape already built and follow it:

| For | Read |
|---|---|
| a Spark DSL with its formatter entry, cheat sheets and docs | `guarded_struct/lib/guarded_struct/dsl/`, `mishka_gervaz/lib/mishka_gervaz/dsl/` |
| events, hooks, a registry kept on every node | `mishka_installer/lib/event/` |
| a provider behind a contract, stand-ins for it, a test kit shipped in `lib/` | `mishka_pay/lib/mishka_pay/` (`test.ex`, `provider_case.ex`, `__test/`) |
| Igniter tasks and their tests | `mishka_chelekom/lib/mix/tasks/` |
| an optional dependency, compiled only when the project has it | `mishka_slug/lib/mishka_slug/` (`ash.ex`, `change.ex`) |

## Known gaps

A gap is a limit, a missing piece or a TODO written anywhere. The commit that writes one adds its line to `TODO.md`, with the
GitHub issue's link; search the issues first. The PR that fixes it removes the line and updates every place that names it.
