# Generators, macros and DSLs

Hard rules 12, 15 and 16 in detail: which Igniter task makes what, and what a macro or a DSL needs. Read it before you
add a dependency, a mix task, a macro or a DSL.

- `mix.exs` and `mix.lock` are committed together; the generated migrations stay uncommitted (the demo keeps its own).
- Before Igniter code, read how Mishka Chelekom does it
  (<https://github.com/mishka-group/mishka_chelekom>, its mix tasks).
- A dependency on a Mishka package in `mix.exs` uses `mishka_dep/2`, so a sibling checkout is picked up.

## The rules

Hard rules 12, 15 and 16 in full.

- **Generate with Igniter, never by hand or with plain mix**: every project, dependency, resource,
  domain, migration and install step comes from an Igniter task, never `mix new`, `mix phx.new` alone or a hand
  edit of `mix.exs`. **Every mix command we ship is an `Igniter.Mix.Task`** (owner, 2026-12-21), never a bare
  `Mix.Task`; only a check that writes no file, such as a Credo or CI task, may be one, and it says why. Edit
  what the task wrote; never write a migration or a snapshot yourself. The task for each, and what to read
  before writing Igniter code, are below. The task also does the wiring a hand edit forgets. Here
  `mix mishka_pay.install` is the installer and an Igniter task. The others are plain: they ask or tell a provider, or check, and write no
  file of the project.
- **Spark DSLs are kept current before every commit.** A change to a DSL of ours is committed with its formatter
  entry, cheat sheet and doc links (the commands are below), and `mix ci` checks them.
- **Every macro is a Spark DSL, an Ash extension when it can be** (owner, 2026-12-21: in every place that
  needs one): a DSL, a `use` that writes code
  or any `defmacro` that declares something is built with Spark (`Spark.Dsl`,
  `Spark.Dsl.Extension`: sections, entities, transformers, verifiers, an `Info` module), never
  hand-written macros. When it configures a resource or a domain, make it an Ash extension
  (`extensions: [...]`), as `GuardedStruct.AshResource` and `MishkaGervaz.Resource` are. Plain
  `defmacro` stays only where Spark has no place (an `ExUnit.CaseTemplate`, a one-line guard).
  Then rule 15 applies. Here
  the DSL is `mishka_pay do … end` of `MishkaPay.Ash.Resource`; the plain macros are the `use` of a contract (`MishkaPay.Provider`,
  `MishkaPay.Credentials`), of the test kit (`MishkaPay.ProviderCase`) and of the plugins the DSL writes for a resource.

## Which task

- a project: `mix igniter.new <name>` (Phoenix: `mix igniter.new <name> --with phx.new`);
- a dependency: `mix igniter.install <package>` (it runs the package's own installer);
- Ash: the migrations of the test resources come from `mix ash.codegen <name>`; a host makes its own the same way;
- a new mix task of our own: `mix igniter.gen.task`.

Run with `--dry-run` first when the change
is large.

## Before writing Igniter code

**Before writing any Igniter code** (our own task, an installer, a generator), read how
Mishka Chelekom does it: its mix tasks are the best source to learn Igniter from
(`mishka_chelekom/lib/mix/tasks/`: `mishka_chelekom.install.ex`, `mishka.ui.gen.component.ex`,
`mishka.ui.add.ex`, `mishka.assets.install.ex`, and the rest; repo
https://github.com/mishka-group/mishka_chelekom), with its docs (`README.md`, `usage-rules.md`,
https://hexdocs.pm/mishka_chelekom) and the Igniter docs (https://igniter.hexdocs.pm/readme.html).

## A macro

Every macro that declares something is a Spark DSL, an Ash extension when it can be (rule 16).

## The DSL of this repo

One Ash extension: `MishkaPay.Ash.Resource` (`lib/mishka_pay/ash/resource.ex`). What each `kind` adds to a resource, its attributes,
identities, actions and jobs, is `lib/mishka_pay/ash/__resource/kinds.ex`. After a change to the DSL, run and commit what they write:

```bash
mix spark.formatter --extensions MishkaPay.Ash.Resource
mix spark.cheat_sheets --extensions MishkaPay.Ash.Resource
mix format
```

`mix ci` runs both with `--check`. A change to a kind changes the tables of every host: its `CHANGELOG.md` line says that the host runs
`mix ash.codegen` and migrates.

## Usage rules of a library

Before using a library, read its rules, in `deps/<package>/usage-rules.md` and its `usage-rules/` folder when it ships them.
`dependency-rules.md` will link them all once the project has `usage_rules` (`TODO.md`); the list stays on that page, never in
`AGENTS.md`, which every session loads.
