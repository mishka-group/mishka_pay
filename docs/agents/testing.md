# Testing

`test/test_helper.exs` starts the plugin registry (`MishkaPay.Test.start_registry!/0`), the repo, Oban, and the test kit, as a project that uses
Mishka Pay does. What a fresh clone needs first: [working.md](working.md).

| In `test/support/` | For |
|---|---|
| `ash/` | the repo, one resource for each kind of `MishkaPay.Ash.Resource`, the listeners of its events, and `MishkaPay.DataCase`: a sandboxed connection for each test |
| `providers/` | made-up providers: a whole one, one that only takes checkouts, a broken and a hidden one |
| `credentials/`, `gates/`, `listeners/` | plugins of a host: its keys, a gate before a checkout, one that hears events |
| `stripe/` | whether Stripe's mock server answers |

- HTTP is answered by `MishkaPay.Test.stub_http/1`; `config/test.exs` points every call of `MishkaPay.Client` at it, so a test
  without a stub fails and reaches nobody.
- PayPal's stand-in is `MishkaPay.Test.PayPal`; Stripe's is its own mock server, tag `:stripe_mock`.
- `:stripe_live` and `:paypal_live` talk to a sandbox and run only when its key is in the environment (`STRIPE_SECRET_KEY`,
  `PAYPAL_CLIENT_SECRET`). `.github/workflows/stripe-live.yml` runs Stripe's on a PR.
- `test/fixtures/stripe/` holds answers of Stripe.
- `start_plugin!/1` changes an event every test sees, so its test is `async: false`; `put_keys/3` and `stub_http/1` belong to the test
  process and may be async.


- How a test waits, stays async and is proved: the `mishka-code-design` skill, `references/testing.md`, and `docs/principles/testing.md`.
- `async: true` by default. A test is `async: false` only when it changes something every test sees, and the reason is written at
  the top of the module.
- No network: outside calls go through a stub or a stand-in; live tests are tagged and excluded without their key.
- Every mix task and installer is tested with `Igniter.Test`, including that a second run changes nothing.
- When a test waits on a message that never comes, watch the running node before guessing: [insider.md](insider.md), or
  [recon.md](recon.md) for one question.

## A feature comes with the tests that help build on it

A test here is not a check of one output after the fact. What a project writes against this library (a plugin, a provider, a DSL
extension, a shape) gets a case it can run: one `use` line that runs the whole contract, as `use MishkaPay.ProviderCase` does.
The kit lives in `lib/`, so a project tests with what this suite runs on.

- A public function is tested by what it answers for a good input, a wrong one and none, not by its inner calls.
- A macro or a DSL is tested in a module the test defines: what it makes, and the error a person sees when they write it wrong.
- An error is asserted by its kind and fields, never by its whole text.
- An optional dependency is tested both ways where it can be: with it, and without it.

## Speed

Run `mix test --slowest 10` on what the change touched. A test over about one second is investigated before the commit: a sleep,
a real call, `async: false` without need, a compile in the test. What made it slow, if it can come back, becomes a `FRICTION.md` row
and then a check.
