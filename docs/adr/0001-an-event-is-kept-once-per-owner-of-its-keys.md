# An event is kept once per owner of its keys

Status: accepted.

A provider sends every event of an account to every webhook endpoint of that account. Two tenants
that share one account each have their own endpoint, so one event arrives twice, once for each. The
inbox kept an event once per provider and event id: the first tenant to get it won, and the other's
payment was never synced.

Adding the tenant to the identity is not enough. The tenant comes from the webhook's path, and the
signature covers the body only. Where one set of keys answers for more than one name (one site, or
keys from the environment), a signed message sent again to another path would pass the check and be
worked twice.

So the identity is the provider, the **owner of the keys** and the event id
(`MishkaPay.Credentials.keys_owner/1`):

- The keys plugin may say whose the keys are, `tenant:` in its answer (`nil` for one set). That is the
  owner, and the tenant the event carries, whatever the path said.
- Without it the owner is the webhook secret the message was checked with, as a hash: an endpoint has
  one secret, so tenants with their own endpoints stay apart and shared keys count once. The event
  keeps the path's tenant, as before.
- A name the plugin has no keys for is refused with 400, as before.

An event a tenant has already kept under another owner is not kept again: a replaced webhook secret,
or a row from before owners, does not work an event twice.

## Considered

- The path's tenant in the identity: counts a replayed message once per path. Refused.
- Requiring `tenant:` in the answer: every host's plugin would break, or silently lose its tenants.
- Only the webhook secret: safe, but the event would still carry a tenant nobody proved.

## Consequences

- A host runs `mix ash.codegen` and migrates. Every row kept under the old key fits the wider one.
  Between the new code and the migration a webhook cannot be stored: it answers 500 and the provider
  sends it again.
- Nulls count as equal in the index (`NULLS NOT DISTINCT`, Postgres 15 and newer, which the rejection
  counter needs already), so rows without an owner still are once per provider and event id.
- Tenants that say their own name but were given one webhook secret between them each take a message
  signed with it: the plugin vouches for the name, so it must look the tenant up.
- Payments, subscriptions and the other rows keep their own identity, provider and object id. With a
  shared account a row stays with the tenant that synced it first, and a host tells its own payments
  by their reference.
