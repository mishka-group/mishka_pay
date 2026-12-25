# Known gaps

A gap (something that cannot be done yet, or a proposed decision the code does not follow) has a line here. Delete the
line and every mention of the gap in the commit that fixes it.

- [ ] The shared checks of my-ai-project-setup (its Credo checks, the policy check, the usage-rules links, recon and erlfmt as
  dependencies) are not here yet; then `docs/guardrails.md` gets their rows.
- [ ] `reuse lint` names files of `examples/shop` and `test/support/gettext/de/LC_MESSAGES/mishka_pay.po`: they have no SPDX header and no
  entry in `REUSE.toml`.
- [ ] `guides/telemetry.md` does not name `[:mishka_pay, :inbox, :skipped]`, which `MishkaPay.Ash.Inbox.Skip` emits.
