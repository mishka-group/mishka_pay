# Glossary

The words Mishka Pay uses for one thing each, in code, docs and messages.

- **Provider**: who takes the money, as a plugin (`MishkaPay.Provider`): Stripe, PayPal, offline.
- **Tenant**: one site or shop of the host. It picks the keys. A name in a webhook's path is asked
  for, not proven.
- **Keys**: what a tenant uses a provider with (`MishkaPay.Credentials`), answered by the host's plugin
  at runtime.
- **Credential field**: one thing a provider needs in its keys, described for a form
  (`MishkaPay.Credentials.Field`).
- **Owner of the keys**: whose the keys that checked a webhook are. An event is kept once per owner
  (`MishkaPay.Credentials.keys_owner/1`).
- **Inbox**: the resource that keeps each checked event once and works it with retries.
- **Offline payment**: one not made by card online: cash on delivery, a bank transfer, paid at pickup.
- **Settled by hand** (`:by_hand`): a person marks it paid, cancels it or gives money back.
- **Money received**: one amount a person took for a payment (`MishkaPay.MoneyReceived`).
- **Reference**: the host's own id for a sale, a refund or money received. The same one counts once.
- **Payout**: money the provider sends from the balance to the seller's bank.
