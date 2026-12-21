# An event is kept once per tenant

Status: accepted.

A provider sends every event of an account to every webhook endpoint of that account. Two tenants
that share one account each have their own endpoint, so one event arrives twice, once per tenant.
The inbox kept an event once per provider and event id: the first tenant to get it won, and the
other's payment was never synced. The identity is now provider, tenant and event id.

The tenant is the one the webhook's path names, already proven by the signature when the event is
stored. An event that came to a path without a tenant has none, for good: nothing later tells the
inbox whose it was. Nulls count as equal in the index (`NULLS NOT DISTINCT`, Postgres 15 and
newer, which the rejection counter needs already), so such an event is still kept once.

## Consequences

- A host runs `mix ash.codegen` and migrates. Every row kept under the old key fits the wider one.
- Between the new code and the migration a webhook cannot be stored: it answers 500 and the
  provider sends it again.
- A project that moves its endpoint from a path without a tenant to one with it may get an event a
  second time. Listeners read the object again, so working it twice changes nothing.
- Payments, subscriptions and the other rows keep their own identity, provider and object id. With a
  shared account a row stays with the tenant that synced it first, and a host tells its own payments
  by their reference.
