# Keys, secrets, webhooks and calls to the outside

Read this before you touch a key, a webhook or a request to a provider. What a repeated call does:
[jobs-that-run-twice.md](jobs-that-run-twice.md).

| What | Where |
|---|---|
| the keys of a tenant | the host's, asked at runtime through `mishka_pay:credentials` (`lib/mishka_pay/credentials.ex`); we keep none |
| a request to a provider | `lib/mishka_pay/client.ex`, over Req; no other module calls out |
| a webhook | the Plug `lib/mishka_pay/webhook.ex`; the check of its signature is the provider's |
| PayPal's access token | `lib/mishka_pay/__helpers/token_cache.ex`, in memory until shortly before it ends |

## What must stay true

1. **We keep no key.** It comes with the call and goes to the client that uses it. No page, log, event, error or test output has it, and
   `inspect/1` of a request shows no `:auth`.
2. **Each call takes the keys of its own tenant.** With none, the answer is `MishkaPay.Errors.MissingCredentials`; there is no fallback to
   another tenant's.
3. **A request, and its key, can go nowhere but to the provider.** `base_url` has no user, query or fragment; `path` is one plain path with no dot
   segment or encoded slash. A value from outside never becomes part of either unchecked.
4. **A signature is checked on the raw body**, before anything reads it, so the Plug stands before `Plug.Parsers`.
5. **The path names a tenant, it does not prove one.** The event carries the tenant the keys say they are of, and is kept once for the
   owner of the keys (`docs/adr/0001-an-event-is-kept-once-per-owner-of-its-keys.md`).
6. **Every refusal looks the same from outside**: 400 for no keys, no secret and a wrong signature alike. The log says which, with the
   provider and the tenant's name, never the body, the signature or a secret.
7. **A body has a limit**, 1 MB, and is refused with 413 above it.
8. **The webhook does no work.** It hands the event over and answers; the work is the job of the inbox.
9. **An event is a hint, the provider is the truth.** What it is about is read again from the provider.
10. **A plugin of the host cannot take the caller down**: it runs in a task with a time limit (`MishkaPay.Helpers.Plugins`), and what it
    raised is told by its kind, never by its text.
11. **No live key anywhere here.** Tests use the stub, the mock server or a sandbox key from the environment; the demo's is in an
    ignored `.env`.

What a failure may say of a person: [errors.md](../principles/errors.md).

## To add

- **A call to a provider**: through `MishkaPay.Client.request/1`, with its key when it writes, its answer mapped in the provider's
  `mapper.ex`, a stubbed test for each answer, and one against the mock server or the sandbox.
- **A webhook of a new provider**: its check in the provider's `verify_webhook` callback, and `MishkaPay.ProviderCase`, which sends one that
  nobody signed. The steps: the `mishka-pay-provider` skill.
- **An event a host may hear**: its name and its doc in `lib/mishka_pay/events.ex`, its line in `usage-rules/`. A name that went out is
  never changed.
- **A field of the keys**: `MishkaPay.Credentials`, and the provider's own list of fields when a form must ask for it.

## Traps

- Two endpoints of one account each get every event. That is two tenants or one, and only the owner of the keys tells which.
- Events come late, twice and in the wrong order. A listener that counts on their order is wrong.
- A provider may send with an old secret for a while after a new one is made: `:webhook_secrets` takes both.
- A provider's status 200 can carry a refusal in its body. The mapper reads the body.
- The number of tries, their waits and the time limits add up: a listener has 15 seconds in a webhook (`webhook_timeout`) and 30 in the
  inbox (`event_process_timeout`).
