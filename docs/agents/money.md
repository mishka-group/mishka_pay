# Money: for an agent who touches an amount

Every amount is ex_money's `Money`: a `Decimal` and an ISO 4217 currency. `MishkaPay.Money` (`lib/mishka_pay/money.ex`) is the check
each one passes before it reaches a provider. There is no money type of our own, and no ash_money.

## Which call

| For | Call |
|---|---|
| an amount from outside, or a text | `MishkaPay.Money.new/2`: amount, then currency; it answers `{:ok, money}` or an `:invalid` error |
| a money field of a guarded_struct | `field :amount, Money.t(), validator: {MishkaPay.Money, :field}`; `:signed_field` where it may be below zero, `:list_field` for a list, `:currency_field` for a currency alone |
| the smallest unit, as a provider counts | `MishkaPay.Money.from_minor/2`, `signed_from_minor/2`, `to_minor/1`; with a number of digits where a provider counts otherwise |
| whether it has more decimals than a provider takes | `MishkaPay.Money.fits?/2` |
| add, take away, multiply | ex_money's `Money.add!/2`, `sub!/2`, `mult!/2` |
| nothing, or more than nothing | ex_money's `Money.zero?/1`, `Money.positive?/1` |

## The rules

1. **An amount carries its currency.** A function takes a `Money`, never a number and a currency apart.
2. **A float is refused.** So is an amount below zero (a refund is its own record with a positive one), one with more than twenty
   digits before the point, and one with more decimals than its currency has.
3. **Never make one from outside with ex_money's `Money.new/2`.** It reads a text as the reader's language does, and it checks none of
   rule 2. `MishkaPay.Money.new/2` reads no language.
4. **Never `==`, `>` or `Enum.max/1` on an amount.** Elixir compares the structs and raises nothing. Use ex_money's functions, or
   `Decimal`'s on the amounts when the currency is known to be the same. Test with 9.00 and 10.00.
5. **Two currencies are never added.** ex_money's `!` functions raise; check the currency before, where it came from outside.
6. **A provider's own counting stays in its adapter**: which currencies it takes with no decimals, or in steps of ten, is in
   `providers/__<id>/mapper.ex` and nowhere else.
7. **The Ash layer keeps two columns**, a `:decimal` and the `:currency`, and answers a `Money` through a calculation
   (`ash/__payment/money.ex`). An amount the provider has not given yet is `nil`, not zero.
8. **Read what is left from the provider's record**, not from our own sum: `MishkaPay.ProviderKit.refundable/3` does for a refund.

## Where it is wired

- No exchange rate is fetched: `config :ex_money, auto_start_exchange_rate_service: false` in this repo. A host that wants rates
  starts them itself.
- Only English comes with `localize`. A project that shows money in another language downloads its data once
  (`mix localize.download_locales`), or `Money.to_string/2` answers in English with no error.
