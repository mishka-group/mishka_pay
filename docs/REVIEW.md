# Reviewing a change to Mishka Pay

For a person or an agent who reviews. The rules a change follows are in [AGENTS.md](../AGENTS.md).

## Important

Report these first, and hold the change for them:

- **A caller breaks with no warning**: a public function, an option, a DSL word, an error or a generated file that changed
  shape and has no line in `CHANGELOG.md`.
- **An input from outside is trusted**: an atom made from it, a path, a template or HTML built from it, a size with no limit.
- **A failure is taken for a yes**: a check that answers `:ok` when it could not run.
- **A secret or personal data is written down**: in a log, an error, telemetry, or the state of a process, which a crash logs whole.
- **It works only in the CMS**: a name of the CMS, a site or an extension in the code; an optional dependency used where it may be missing.
- **Money moves twice**: a write to a provider without its idempotency key, a key made anew on a second try, an event or a movement
  that two rows may hold.
- **An amount is trusted**: one that did not go through `MishkaPay.Money`, a float, a missing currency, two currencies in one sum.
- **A webhook is believed before its signature is checked**, a tenant because the path says so, or a stored copy where the provider can be asked.
- **Keys of one tenant serve another**, or reach a host that is not the provider's.
- **A key, a body, a card or a buyer's e-mail address** in a log, telemetry, an error or `inspect/1`.
- **A provider answers a capability it does not have**: it is refused with `MishkaPay.Errors.Unsupported`, never left out in silence.
- **The Ash layer is needed**: a module outside `ash/` that does not compile without Ash.

## How

- Each finding names the file and line, the input that breaks it, and what the caller then sees; a rule of
  `AGENTS.md` or of the `mishka-code-design` skill is named by its number or heading.
- A claim you could not confirm is a question.
- Skip: generated files, copied skills in `.claude/skills/`, what `mix ci` checks, `mix.lock` and `dependency-rules.md`.
- At most five remarks on style, after everything else.
- Nothing important found is a good review: say what you checked.
