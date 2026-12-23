# SPDX-FileCopyrightText: 2026 Mishka Group contributors <https://github.com/mishka-group/mishka_pay/graphs/contributors>
#
# SPDX-License-Identifier: Apache-2.0

defmodule MishkaPay.Credentials do
  @moduledoc """
  The keys of one provider for one tenant (a site, a shop, an account): the secret key, the
  publishable key, the webhook secret, test or live, and whatever else the provider needs in
  `:extra`.

  Mishka Pay keeps no keys itself. `fetch/3` fires `mishka_pay:credentials`
  (`MishkaPay.Events.credentials/0`) and the host answers through a plugin, from its settings, its
  database or the environment:

      defmodule MyApp.PayKeys do
        use MishkaPay.Credentials

        @impl MishkaPay.Credentials
        def credentials("stripe", nil),
          do: %{secret_key: System.fetch_env!("STRIPE_SECRET_KEY"), mode: :live, tenant: nil}

        def credentials(_provider, _tenant), do: nil
      end

  Supervise it like any other plugin. A project with one site calls without a tenant and answers
  `nil` for every other, as above; a multi-site one reads the tenant's own. When several plugins
  listen, the first one that answers wins, in the order of their `:priority` (50 by default).

  ## Whose keys they are

  A webhook's tenant is what its path says, and the signature does not cover the path. So answer
  only for a tenant that is really there, `nil` for any other name, and say in the answer whose the
  keys are:

      def credentials("stripe", site_id) do
        with %{} = site <- MyApp.Sites.get(site_id),
             do: %{secret_key: site.stripe_key, webhook_secret: site.stripe_hook, tenant: site.id}
      end

  `:tenant` is the one owner of these keys, whatever name asked for them; `nil` when one set serves
  the whole project. A webhook's event then carries that tenant, not the path's
  (`MishkaPay.Event`), and is kept once for it. Answer it only as looked up, never the asked name
  sent back. Without `:tenant` the event keeps the path's, and is kept once for the webhook secret
  that signed it (`keys_owner/1`): keys that answer to many names still take one event once, and
  tenants with an endpoint and a secret of their own each take theirs.

  Besides keys, the answer carries the provider's settings for the tenant:

    * `:merchant_of_record`: `true` or `false` turns selling as the merchant of record on or off
      for every checkout of this tenant (Stripe Managed Payments); left out, the provider
      account's own default applies. A checkout's own `:merchant_of_record` still wins.
    * `:automatic_tax`: `true` has the provider count the tax of this tenant's checkouts and
      payment links from the buyer's address (Stripe Tax); a checkout's own `:automatic_tax` still
      wins.
    * `:billing_mode`: how this tenant's new subscriptions count prorations and bill: `:flexible`
      (the default when left out, Stripe's recommended mode) or `:classic`. A checkout's or a
      schedule's own `:billing_mode` still wins. Mishka Pay sends it with every subscription it
      makes (a subscription checkout, a new schedule).
    * `:proration_discounts`: with the flexible mode, `:itemized` (the default when left out,
      Stripe's recommended way: a proration shows the full amount and its discount) or
      `:included` (the amount after the discount). A checkout's or a schedule's own still wins.
    * `:webhook_secrets`: other webhook secrets still accepted beside `:webhook_secret`, while a
      rolled secret runs out. Stripe keeps signing with the old secret for a while after a roll
      (up to a day), so a site lists the old one here and puts the new one in
      `:webhook_secret`; a message passes when any of them verifies it. Drop the old one once
      Stripe stops using it. Only for providers that check a shared secret (Stripe); PayPal checks
      its messages by `:webhook_secret`, the webhook id, alone.
    * `:refunds`: how this tenant refunds a payment. `:once` (the default): one refund, whole or
      in part, and a buyer who wants it again makes a new purchase. `:many`: part refunds until
      the payment is used up, as the provider itself allows; each refund then needs its own
      `:reference` (`MishkaPay.Refund`).
    * `:account_id`: the connected account this tenant acts for, at a provider with connected
      accounts (Stripe Connect, `acct_...`). A platform answers its own secret key with each site's
      connected account: every request is then made as that account (Stripe's `Stripe-Account`
      header), and a webhook message about any other account is refused. Left out, the tenant is
      the account that owns the secret key (the platform itself, or a plain site). It comes only
      from these keys: no call, request option or raw request can set the header. A provider
      without `:connect` (PayPal) never reads it. `MishkaPay.create_connected_account/1`
      makes one with the platform's keys.
    * `:connect_api`: which of the provider's APIs keeps this tenant's connected accounts, at a
      provider that has two. `:v2` (the default: Stripe's Accounts v2, the one Stripe recommends
      and the only one a platform that turned Connect on lately may use to make accounts) or
      `:v1` (Stripe's Accounts v1, still needed for OAuth, Treasury, card issuing and older
      capabilities). A call's own `:api` still wins (`MishkaPay.ConnectedAccount`,
      `MishkaPay.ConnectedAccount.Link`, `api:` on a read, a list or a close).
    * `:customer_api`: which of the provider's APIs makes this tenant's customers, at a provider
      that has two. `:v2` (the default: Stripe's Accounts v2, an account with the customer
      configuration, `acct_...`, the one Stripe recommends) or `:v1` (Stripe's Customers,
      `cus_...`). A customer's own `:api` (`MishkaPay.Customer`) and `api:` on a list or a search
      still win; a customer made with either is read, changed and sold to with either setting.
    * `:events`: how the provider sends this tenant's events, at a provider that has two kinds.
      `:thin` (the default: Stripe's thin events, the format Stripe recommends, a small
      notification Mishka Pay reads the rest for) or `:snapshot` (each event carries its object
      as it was). It picks the kind `MishkaPay.Providers.Stripe.WebhookEndpoint` sets up and the
      event API `MishkaPay.list_events/3` and `MishkaPay.replay_events/3` read; a call's own
      `events:` still wins. The webhook takes either kind whatever it says.
    * `:webhook_api`: which of the provider's APIs keeps this tenant's webhook endpoint. `:v2`
      (the default: Stripe's event destinations, `/v2/core/event_destinations`, the only one for
      thin events) or `:v1` (Stripe's `/v1/webhook_endpoints`, snapshot events only). A call's
      own `api:` still wins.

  These are read at runtime on every call, never from `config.exs`, so each tenant of a
  multi-site project carries its own and a change in its settings applies to the next call.

  The answer may use atom or string keys, and the mode may be `"test"` or `"live"`. Its own
  `:provider` is ignored, and the struct's `:tenant` is always the one the call named.

  `inspect/1` shows only the provider, the tenant and the mode, so a key never reaches a log line.

  ## A form for a provider's keys

  A provider says which of these it needs, each a `MishkaPay.Credentials.Field` with its label,
  help and whether it is secret, and `fields/1` gives them (`MishkaPay.credential_fields/1` by the
  provider's id). A provider that does not say gets the usual ones. `from_fields/2` turns what the
  form took back into the map a keys plugin answers. `:secret_key` is required unless the provider
  says it needs none.
  """

  alias MishkaPay.Helpers.Choice

  use GuardedStruct

  alias MishkaPay.Credentials.Field
  alias MishkaPay.{Errors, Events, Messages, Provider}
  alias MishkaPay.Helpers.Plugins

  @derive {Inspect, only: [:provider, :tenant, :mode]}

  guardedstruct authorized_fields: true, main_validator: {__MODULE__, :has_secret} do
    field :provider, String.t(),
      enforce: true,
      derives: "sanitize(trim) validate(not_nil_value, string, not_empty)"

    field :tenant, term()
    dynamic_field :owner

    field :mode, :test | :live,
      default: :test,
      derives: "validate(not_nil_value, enum=Atom[test::live])",
      validator: {__MODULE__, :mode}

    field :secret_key, String.t(), derives: "sanitize(trim) validate(string, not_empty)"

    field :publishable_key, String.t(), derives: "sanitize(trim) validate(string)"
    field :merchant_of_record, boolean(), derives: "validate(boolean)"
    field :automatic_tax, boolean(), derives: "validate(boolean)"

    field :billing_mode, :flexible | :classic,
      derives: "validate(enum=Atom[flexible::classic])",
      validator: {MishkaPay.Checkout, :billing_mode}

    field :proration_discounts, :itemized | :included,
      derives: "validate(enum=Atom[itemized::included])",
      validator: {MishkaPay.Checkout, :proration_discounts}

    field :refunds, :once | :many,
      default: :once,
      derives: "validate(not_nil_value, enum=Atom[once::many])",
      validator: {__MODULE__, :refunds}

    field :account_id, String.t(),
      derives: ~S"sanitize(trim) validate(string, max_len=255, regex=\A[A-Za-z0-9_]+\z)"

    field :connect_api, :v2 | :v1,
      default: :v2,
      derives: "validate(not_nil_value, enum=Atom[v2::v1])",
      validator: {__MODULE__, :api}

    field :customer_api, :v2 | :v1,
      default: :v2,
      derives: "validate(not_nil_value, enum=Atom[v2::v1])",
      validator: {__MODULE__, :api}

    field :events, :thin | :snapshot,
      default: :thin,
      derives: "validate(not_nil_value, enum=Atom[thin::snapshot])",
      validator: {__MODULE__, :events}

    field :webhook_api, :v2 | :v1,
      default: :v2,
      derives: "validate(not_nil_value, enum=Atom[v2::v1])",
      validator: {__MODULE__, :api}

    field :webhook_secret, String.t(), derives: "sanitize(trim) validate(string)"

    field :webhook_secrets, [String.t()],
      default: [],
      derives: "validate(list)",
      validator: {__MODULE__, :secret_list}

    dynamic_field :extra
  end

  @doc """
  Answers with a map of this struct's fields for `provider` and `tenant`, with `:tenant` whose the
  keys are (see "Whose keys they are"), or `nil` when this plugin has no keys for them.
  """
  @callback credentials(provider :: String.t(), tenant :: term()) :: map() | nil

  @doc false
  defmacro __using__(opts) do
    priority = Keyword.get(opts, :priority, 50)

    quote do
      use MishkaInstaller.Event.Hook,
        event: unquote(Events.credentials()),
        initial: %{priority: unquote(priority)}

      @behaviour MishkaPay.Credentials

      @impl true
      def call(%{credentials: nil, provider: provider, tenant: tenant} = state),
        do: {:reply, %{state | credentials: credentials(provider, tenant)}}

      def call(state), do: {:reply, state}
    end
  end

  @doc """
  The keys of `provider` for `tenant`, or a `MishkaPay.Errors.MissingCredentials` error when no
  plugin answers, the event cannot run, a plugin raises, exits or throws, or no answer comes within
  the time limit. An answer that is not valid keys is an `:invalid` class error naming the field.

  The plugins run in a task under `MishkaPay.TaskSupervisor`, not linked to the caller, so a
  plugin that fails or hangs never takes the caller down. The limit is `opts[:timeout]`, or
  `config :mishka_pay, credentials_timeout: ms`, 5 seconds by default; `0` gives no plugin time to
  answer, and anything other than milliseconds or `:infinity` raises an `ArgumentError`.

  Each fetch is a telemetry span, `[:mishka_pay, :credentials, :start | :stop]`, with `:provider`
  and `:tenant`, and on `:stop` the `:outcome`: `:ok`, `:invalid`, or the missing-keys reason
  (`:no_answer`, `:cannot_run`, `:raised`, `:exited`, `:timeout`). Never a key.
  """
  @spec fetch(String.t(), term(), keyword()) :: {:ok, t()} | {:error, Splode.Error.t()}
  def fetch(provider, tenant \\ nil, opts \\ []) when is_binary(provider) do
    timeout =
      opts
      |> Keyword.get_lazy(:timeout, fn ->
        Application.get_env(:mishka_pay, :credentials_timeout, 5_000)
      end)
      |> timeout!()

    meta = %{provider: provider, tenant: tenant}

    :telemetry.span([:mishka_pay, :credentials], meta, fn ->
      result = ask(provider, tenant, timeout)
      {result, Map.put(meta, :outcome, outcome(result))}
    end)
  end

  # A test's own keys (`MishkaPay.Test.put_keys/3`) answer before the project's plugins.
  defp ask(provider, tenant, timeout) do
    case MishkaPay.Test.Keys.credentials(provider, tenant) do
      nil -> ask_plugins(provider, tenant, timeout)
      keys -> answer(%{credentials: keys}, provider, tenant)
    end
  end

  defp ask_plugins(provider, tenant, timeout) do
    state = %{provider: provider, tenant: tenant, credentials: nil}

    case Plugins.call(Events.credentials(), state, timeout) do
      {:ok, answer} -> answer(answer, provider, tenant)
      {:error, reason} -> missing(provider, tenant, reason)
    end
  end

  defp outcome({:ok, _keys}), do: :ok
  defp outcome({:error, %Errors.MissingCredentials{reason: reason}}), do: reason
  defp outcome({:error, _invalid}), do: :invalid

  defp timeout!(:infinity), do: :infinity
  defp timeout!(ms) when is_integer(ms) and ms >= 0, do: ms

  defp timeout!(other),
    do:
      raise(
        ArgumentError,
        "timeout is milliseconds (0 or more) or :infinity, got: #{inspect(other)}"
      )

  # `:provider` and `:tenant` come from the call, whichever key form the answer used; the answer's
  # own `:tenant` is the keys' owner. An `extra` given as nil takes its default.
  defp answer(%{credentials: %{} = keys}, provider, tenant) do
    keys
    |> Map.drop([:provider, :tenant, :owner, "provider", "tenant", "owner"])
    |> Map.reject(fn {key, value} -> key in [:extra, "extra"] and is_nil(value) end)
    |> Map.merge(%{provider: provider, tenant: tenant, owner: owner(keys)})
    |> builder()
    |> Errors.from_builder()
  end

  defp answer(%{credentials: nil}, provider, tenant), do: missing(provider, tenant, :no_answer)

  defp answer(%{credentials: _not_a_map}, _provider, _tenant) do
    Errors.from_builder(
      {:error,
       [
         %{
           field: :credentials,
           action: :answer,
           message: Messages.text(:keys_answer)
         }
       ]}
    )
  end

  # What the answer says of whose keys they are; nil when it says nothing.
  defp owner(%{tenant: tenant}), do: %{tenant: text(tenant)}
  defp owner(%{"tenant" => tenant}), do: %{tenant: text(tenant)}
  defp owner(_unsaid), do: nil

  defp text(nil), do: nil
  defp text(tenant), do: to_string(tenant)

  @doc """
  Whose an event checked with `keys` is: the `:tenant` it carries, and the `:keys_owner` it is kept
  once for (`MishkaPay.Event`).

  Keys that say their tenant own it by that name. Keys that say none own it by their webhook secret
  (one provider endpoint has one; a hash of it, never the secret), so the same signed message sent to
  another tenant's path is the same event; keys without one, by their secret key and account; keys
  with neither, by the tenant asked for.
  """
  @spec keys_owner(t()) :: %{tenant: term(), keys_owner: String.t()}
  def keys_owner(%__MODULE__{owner: %{tenant: tenant}}),
    do: %{tenant: tenant, keys_owner: owner_named(tenant)}

  def keys_owner(%__MODULE__{tenant: tenant} = keys) do
    case {webhook_secrets(keys), keys.secret_key} do
      {[_ | _] = secrets, _key} -> %{tenant: tenant, keys_owner: hashed(List.last(secrets))}
      {[], nil} -> %{tenant: tenant, keys_owner: owner_named(tenant)}
      {[], key} -> %{tenant: tenant, keys_owner: hashed({key, keys.account_id})}
    end
  end

  @doc "The `:keys_owner` of an event that belongs to `tenant` by name."
  @spec owner_named(term()) :: String.t()
  def owner_named(nil), do: "all"
  def owner_named(tenant), do: "tenant:" <> to_string(tenant)

  defp hashed(material) do
    digest = :crypto.hash(:sha256, :erlang.term_to_binary({"mishka_pay owner", material}))
    "keys:" <> Base.url_encode64(digest, padding: false)
  end

  @doc """
  Every webhook secret `keys` accept: `:webhook_secret` first, then `:webhook_secrets`, each once,
  without empty ones. `[]` when the keys have none.
  """
  @spec webhook_secrets(t()) :: [String.t()]
  def webhook_secrets(%__MODULE__{webhook_secret: secret, webhook_secrets: secrets}),
    do: [secret | secrets] |> Enum.reject(&(&1 in [nil, ""])) |> Enum.uniq()

  @doc """
  What a form asks for `provider`'s keys (a provider module): its own `credential_fields/0`, or,
  when it has none, the secret key (required), the publishable key and, with `:webhook`, the
  webhook secret. The labels and the help are in the caller's locale.
  """
  @spec fields(module()) :: [Field.t()]
  def fields(provider) do
    case Code.ensure_loaded?(provider) and function_exported?(provider, :credential_fields, 0) do
      true -> provider.credential_fields()
      false -> usual_fields(provider)
    end
  end

  defp usual_fields(provider) do
    named = [provider: provider.label()]

    keys = [
      %Field{
        key: :secret_key,
        label: Messages.text(:field_secret_key),
        help: Messages.text(:field_secret_key_help, named),
        secret: true,
        required: true
      },
      %Field{
        key: :publishable_key,
        label: Messages.text(:field_publishable_key),
        help: Messages.text(:field_publishable_key_help, named)
      }
    ]

    case :webhook in provider.capabilities() do
      true ->
        keys ++
          [
            %Field{
              key: :webhook_secret,
              label: Messages.text(:field_webhook_secret),
              help: Messages.text(:field_webhook_secret_help, named),
              secret: true
            }
          ]

      false ->
        keys
    end
  end

  @doc """
  The map a keys plugin answers, from `values` (a form's params, by the field's name as an atom or
  a string): each value trimmed and under its field's own place (`:extra` for a field that says
  so), empty ones and those of no field left out. Add `:mode` and the site's other settings to it.

      iex> fields = [
      ...>   %MishkaPay.Credentials.Field{key: :secret_key, label: "Secret key"},
      ...>   %MishkaPay.Credentials.Field{key: :region, label: "Region", extra: true}
      ...> ]
      iex> MishkaPay.Credentials.from_fields(fields, %{"secret_key" => " sk_1 ", "region" => "eu"})
      %{secret_key: "sk_1", extra: %{region: "eu"}}
  """
  @spec from_fields([Field.t()], map()) :: map()
  def from_fields(fields, values) when is_list(fields) and is_map(values) do
    Enum.reduce(fields, %{}, fn %Field{key: key} = field, keys ->
      case value(values, key) do
        nil -> keys
        value when field.extra -> put_in(keys, [Access.key(:extra, %{}), key], value)
        value -> Map.put(keys, key, value)
      end
    end)
  end

  defp value(values, key) do
    case Map.get(values, key, Map.get(values, Atom.to_string(key))) do
      text when is_binary(text) -> text |> String.trim() |> filled()
      other -> other
    end
  end

  defp filled(""), do: nil
  defp filled(text), do: text

  # The secret key is there unless the provider says it needs none (one with no key at all).
  @doc false
  def has_secret(attrs) do
    case {Map.get(attrs, :secret_key), needs_secret?(attrs)} do
      {nil, true} ->
        {:error,
         %{field: :secret_key, action: :enforce, message: Messages.text(:field_secret_key_needed)}}

      _has_or_needs_none ->
        {:ok, attrs}
    end
  end

  defp needs_secret?(%{secret_key: key}) when not is_nil(key), do: true

  defp needs_secret?(attrs) do
    with id when is_binary(id) <- attrs[:provider],
         {:ok, provider} <- Provider.installed(id) do
      provider |> fields() |> Enum.any?(&(&1.key == :secret_key and &1.required))
    else
      _not_installed -> true
    end
  end

  @doc false
  def secret_list(field, nil), do: {:ok, field, []}

  def secret_list(field, secrets) when is_list(secrets) do
    trimmed = Enum.map(secrets, &(is_binary(&1) && String.trim(&1)))

    case Enum.all?(trimmed, &(is_binary(&1) and &1 != "")) do
      true -> {:ok, field, trimmed}
      false -> {:error, field, Messages.text(:webhook_secrets)}
    end
  end

  def secret_list(field, _other), do: {:error, field, Messages.text(:webhook_secrets)}

  # A plugin that reads its keys from JSON or settings answers the mode as a string.
  @doc false
  def mode(:mode, mode) when is_binary(mode),
    do: Choice.atom(:mode, mode, ~w(test live)a)

  def mode(:mode, mode), do: {:ok, :mode, mode}

  @doc false
  def refunds(:refunds, refunds) when is_binary(refunds),
    do: Choice.atom(:refunds, refunds, ~w(once many)a)

  def refunds(:refunds, refunds), do: {:ok, :refunds, refunds}

  @doc false
  def api(field, api), do: Choice.atom(field, api, ~w(v2 v1)a)

  @doc false
  def events(field, kind), do: Choice.atom(field, kind, ~w(thin snapshot)a)

  defp missing(provider, tenant, reason),
    do:
      {:error,
       Errors.MissingCredentials.exception(provider: provider, tenant: tenant, reason: reason)}
end
