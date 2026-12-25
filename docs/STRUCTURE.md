# The map: our repos, and where a file goes

Two questions: **which repo** holds the thing, and **which folder** of this one. Read it before you add a file, a folder or a
dependency, and before you write something another repo may have already.

## The repos

All on `https://github.com/mishka-group/<name>`. To read one: a sibling checkout (`../<name>`) first, then `deps/<name>`, then GitHub.

| Repo | What it is for | Go there when |
|---|---|---|
| **The CMS** | | |
| `mishka_cms` | the Phoenix app that people run: config, installed extensions, demo image, the shared CI workflows | wiring an extension in, CI |
| `mishka_cms_core` | the engine: sites (tenants), accounts, permissions, settings, runtime pages and components, translations, mail, notifications, jobs | anything every extension needs; the reference for patterns |
| `mishka_cms_builder` | the visual editor of pages, layouts and components | the canvas, its panels, drag and drop |
| **Extensions of the CMS** | | |
| `mishka_blog` | posts, bloggers, comments, ratings, feeds | the reference for an extension |
| `mishka_document` | versioned docs in many languages, with reviews | the reference for an extension |
| `mishka_automation` | workflows, AI models and agents, MCP, channels, knowledge | anything with AI: other extensions ask it |
| `mishka_commerce` | the shop: products, stock, carts, orders | selling; still being built |
| `mishka_cms_migration` | brings a WordPress site into the CMS | imports from another system |
| `mishka_cms_auth_google`, `_github`, `_slack`, `_discord` | one sign-in provider each, as a plugin | the smallest real examples of a plugin |
| **Libraries, usable without the CMS** | | |
| `mishka_installer` | plugins, events and hooks | an extension point |
| `mishka_gervaz` | admin tables and forms as a DSL on Ash resources | a table, a form, a field type, an error a person sees |
| `guarded_struct` | structs with validation, sanitizing and nesting | the shape of an input, an option or an answer |
| `mishka_pay` | payments: Stripe, PayPal, more as plugins | any payment; the model for a package's `mix ci`, `AGENTS.md` and test kit |
| `mishka_slug` | slugs that keep the script of the language | an address made from a title |
| `mishka_chelekom` | UI components for Phoenix and LiveView | a component; also how we write Igniter tasks |

Private repos are not listed here, since this page may stand in a public one.

### Who depends on whom

```
guarded_struct
  ├─ mishka_installer ── mishka_pay
  ├─ mishka_slug
  └─ mishka_chelekom
mishka_gervaz

mishka_cms_core          uses installer, guarded_struct, gervaz, slug; so do most extensions
  ├─ mishka_cms_builder
  ├─ mishka_cms_auth_*
  └─ the extensions      blog, document, automation, migration; commerce also uses pay
        └─ mishka_cms    the host; ships with the builder, blog, document and the sign-ins
```

A dependency points up in this tree, never down: the core knows no extension, and a library knows no CMS. What two extensions
share goes into the core or a library. One extension reaches another as an optional dependency only: through its events, or with
modules that are compiled only when the other one is there. Such optional ones today: automation knows the builder, migration the blog.

## This project

```
mishka_pay/
├── AGENTS.md                    the rules, read first; CLAUDE.md, GEMINI.md, .cursorrules only point to it
├── README.md                    what a person gets, how to install
├── GLOSSARY.md                  one word for one idea
├── FRICTION.md  TODO.md         what an agent had to guess; the known gaps
├── CHANGELOG.md  SECURITY.md
├── usage-rules.md, usage-rules/ for who builds on this package; ships with it
├── guides/                      the guides of the package's docs
├── documentation/dsls/          the page of the `mishka_pay` DSL, written by a task
├── dependency-rules.md          for links to the rules of the dependencies; none yet
├── mix.exs                      siblings through mishka_dep/2; the `ci` alias
│
├── lib/
│   ├── mishka_pay.ex            the calls
│   ├── mishka_pay/
│   │   ├── provider.ex  provider_kit.ex   the contract of a provider, and the rules all share
│   │   ├── providers/           stripe.ex, paypal.ex, offline.ex; __<id>/ is each one's own code, mapper.ex reads its answers
│   │   ├── client.ex            the one way to a provider over HTTP: retries, keys of a call, telemetry
│   │   ├── webhook.ex           the webhook Plug
│   │   ├── credentials.ex       the keys of a tenant, asked from the host; __credentials/: a field of their form
│   │   ├── events.ex            every "mishka_pay:*" event name, written once
│   │   ├── money.ex             the check of an amount
│   │   ├── checkout.ex, refund.ex, payment.ex …   one guarded_struct for each thing a call takes or answers
│   │   ├── errors.ex, __errors/  messages.ex, gettext.ex   Splode errors; every sentence and its Gettext backend
│   │   ├── ash.ex, ash/         the optional Ash layer: resource.ex is the DSL, a `__` folder for each part
│   │   ├── test.ex, provider_case.ex, __test/   the test kit a host uses
│   │   ├── check.ex             what `mix mishka_pay.check` asks
│   │   └── __helpers/           code more than one part uses
│   └── mix/tasks/               the installer, the checks, and tasks for a sandbox
├── priv/gettext/                the English catalog and its template, domain mishka_pay
├── config/                      only to run and test this repo alone
├── test/
│   ├── mishka_pay/              the same paths as lib/; agent_files_test.exs keeps the files for agents true
│   ├── support/                 agents/testing.md says what is in it
│   └── fixtures/                answers of Stripe
├── examples/shop/               the demo app, not in the package
│
├── docs/
│   ├── INDEX.md                 every page, start here
│   ├── STRUCTURE.md             this page
│   ├── principles/              how we write Elixir in any project
│   ├── agents/                  how it is done here, one topic a page
│   ├── adr/                     decisions, with their reasons
│   ├── artifacts/  handoffs/    illustrated guides; work passed on
│   └── REVIEW.md  contracts.md  guardrails.md
├── .claude/
│   ├── skills/                  the steps of a job
│   ├── hooks/                   stops commands that lose work
│   └── settings.json            what an agent may do
├── .github/                     CI, thin callers of the shared workflows, and the live Stripe tests
├── .githooks/                   the check before a commit, the notes before a push
└── LICENSES/  REUSE.toml        the licence of each file
```

## Where does it go?

| You have | It goes to |
|---|---|
| a new provider, or a capability of one | the steps of the `mishka-pay-provider` skill |
| a rule every provider follows | `provider_kit.ex` or `client.ex`, never one provider's file |
| the shape of what a call takes or answers | a guarded_struct of its own in `lib/mishka_pay/`, built by `builder/1` |
| something a host keeps in its database | a kind in `ash/__resource/kinds.ex` |
| a point where a host may join in | an event: its name and its doc in `events.ex`, its line in `usage-rules/` |
| a sentence a person reads | `messages.ex`, then `mix gettext.extract --merge` |
| code one part uses | that part's `__` folder |
| code two parts use | the closest folder that holds both; the table of helpers has the details |
| a rule for agents | the page of its topic; one line in `AGENTS.md` only when every task needs it |
| a reason somebody will ask for | a decision in `adr/` |

How a folder with `__` names its module, the rules for helpers, and the trees of the core, the builder and the host: the
`mishka-code-design` skill, `references/structure.md`.
