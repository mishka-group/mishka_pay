# When a call or a job runs twice

A payment call, a webhook or a job can happen a second time. This page says when, what must happen then, and where Mishka Pay
holds it.

## When

- **A retry.** `MishkaPay.Client` tries a network error and the answers 408, 429, 500, 502, 503 and 504 again (`max_retries`, 2 by default). An
  answer that would be the same on another try, such as 400 or 404, is not tried again.
- **A second click**, or a host that asks again because the first answer never came.
- **A provider sends an event again**, until it gets a 2xx, and in any order.
- **A crash.** The server stops after the provider acted and before the answer was written down.
- **A person sends it again**: `mix mishka_pay.replay_events`, or `:bring_back` of an inbox row.

Give each repeat of the same work the same **key**, made of what the work is and never of the try.

## Where a key comes from

| The work | Its key |
|---|---|
| a call that a host names with `:reference` | `MishkaPay.ProviderKit.idempotency_key/3`: the operation, the tenant, the reference |
| the same, where a changed request must count as a new one | `MishkaPay.ProviderKit.request_key/4`: the parameters are in it too |
| a refund | `MishkaPay.ProviderKit.refund_key/2`: the payment alone when the tenant refunds `:once`; the payment and the reference, which is then needed, when `:many` |
| a call with no reference | a random one: it holds for the retries of that call, not for a second call |
| a provider event | its provider, the owner of the keys and its id: a unique row (ADR 0001) |
| money taken by hand | the `:reference` of `MishkaPay.MoneyReceived`, under a row lock (ADR 0002) |

A provider that reads no key gets no second try of a write: `MishkaPay.Client` sends a `POST`, `PUT`, `PATCH` or `DELETE` again only when
`idempotency_header` is set.

## What a repeat does

Say it for every call and every action that changes something:

| Word | What a repeat does | Here |
|---|---|---|
| **harmless** | nothing new, and the same answer | a read; `:sync` and `:resync`, which read the provider again |
| **ours** | its effect is a row written once by its key | `:receive` of the inbox, a movement of an offline payment |
| **keyed** | nothing new, if the provider honours the key | a checkout, a refund, a new subscription |
| **unsafe** | the effect may happen twice | a write with no key: tried once, and an uncertain end is told to the host |

**A time-out says nothing about what the provider did.** `MishkaPay.Errors.Unreachable` is not "it was refused": send the same
reference again, or read the object, and never undo a row because of it.

## The inbox

- `:receive` keeps an event once and starts its job. A second delivery finds the row and changes nothing in it.
- `:process` fires `mishka_pay:event:process` **before** the action's transaction, since a listener may call the provider. So a crash
  between the listener's work and the row's `:processed` runs the listener again: every listener is harmless or keyed.
- A failed try keeps its reason in `:last_error` and the job tries again, ten times in all; then `:fail`. A person has `:bring_back` and
  `:skip`.
- A listener reads the object again from the provider. It never writes what the event's body said, which may be old.

## In a test

Send the same thing twice and assert that nothing changed the second time: the same row, one request at the stub, the same key in both
(`MishkaPay.Test.stub_http/1` sees the header). For a webhook, `MishkaPay.Test.deliver_event/5` twice gives 200 and 200 and one row. Then the
same reference with another amount, and the same event for two tenants.
