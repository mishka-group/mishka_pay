# Offline payments live in the host's database

Status: accepted.

Every provider so far is the source of truth: Mishka Pay reads a payment again instead of trusting a
stored copy. Cash on delivery, a bank transfer and payment at pickup have no such place. Someone has
to hold the payment, who took the money and when.

`MishkaPay.Providers.Offline` is a provider like any other, and its books are a table of the host,
behind the `MishkaPay.Providers.Offline.Store` behaviour. The Ash layer has a kind for it,
`:offline_payment`. The `:payment` row stays a copy, read again from this provider as from Stripe.

- A payment is kept as movements (money received, money given back, a cancel), each with its own key.
  The status and the totals are counted from them, so a movement sent twice counts once.
- One payment changes at a time, under a row lock, in the host's database.
- What a person does has its own capability, `:by_hand`. The provider has no `:webhook`, so no public
  request can confirm a payment.

## Considered

- Settling the `:payment` row itself, with no provider: every reader of a payment would need a second
  path, and a sync would overwrite what the person wrote.
- `capture_payment/4` for "marked paid": a capture takes money already held, needs no person and has
  no reference to count a part once.
- A table of Mishka Pay's own: the library owns no repo and no migrations.

## Consequences

- The table is the only record of that money. It is backed up and never emptied.
- A data layer without transactions and row locks is refused.
- A host that takes offline payments adds one resource and migrates.
