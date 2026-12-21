import Config

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :shop, Shop.Repo,
  username: "postgres",
  password: "postgres",
  hostname: "localhost",
  port: String.to_integer(System.get_env("POSTGRES_PORT", "5432")),
  database: "shop_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: System.schedulers_online() * 2

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :shop, ShopWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "PeSJLwP3OiIerezww1t5l/3MVCMNkQ8MgDD/peDxaJQzBZq+kjFQ4rhqsyP6Eai6",
  server: false

# Every Mishka Pay HTTP call answers from the test's own stub (`MishkaPay.Test.stub_http/1`):
# no test reaches Stripe, even with a key in `.env`.
config :mishka_pay, req_options: [plug: {Req.Test, MishkaPay.Client}]

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true

# What a person types to sign in as staff (`Shop.Accounts.Staff`), for the tests alone.
config :shop, staff_code: "staff-code-for-tests"

# No queue polls the database in a test: a test's own sandbox owns it.
config :shop, Oban, testing: :manual

# Every Mishka Pay HTTP call in a test is answered by its `MishkaPay.Test.stub_http/1`.
config :mishka_pay, req_options: [plug: {Req.Test, MishkaPay.Client}]
