# SPDX-FileCopyrightText: 2026 Mishka Group contributors <https://github.com/mishka-group/mishka_pay/graphs/contributors>
#
# SPDX-License-Identifier: Apache-2.0

defmodule MishkaPay.CredentialsTest do
  # The credentials event is compiled once for the whole node.
  use ExUnit.Case, async: false

  doctest MishkaPay.Credentials

  alias GuardedStruct.Errors.Validation
  alias MishkaPay.{Credentials, Errors}
  alias MishkaPay.Credentials.Field
  alias MishkaPay.Providers.{Offline, PayPal, Stripe}
  alias MishkaPay.Support.{Acme, FallbackKeys, SiteKeys}

  test "with no plugin answering, the keys are missing" do
    assert {:error, %Errors.MissingCredentials{provider: "acme", tenant: "site-a"} = error} =
             Credentials.fetch("acme", "site-a")

    assert error.reason == :no_answer
  end

  test "a host plugin answers one tenant's keys, checked as the struct" do
    MishkaPay.Test.start_plugin!(SiteKeys)

    assert {:ok, %Credentials{} = keys} = Credentials.fetch("acme", "site-a")
    assert keys.provider == "acme"
    assert keys.tenant == "site-a"
    assert keys.mode == :test
    assert keys.secret_key == "sk_test_site_a"
    assert keys.extra == %{"account" => "acct_1"}

    assert {:error, %Errors.MissingCredentials{reason: :no_answer}} =
             Credentials.fetch("acme", "site-b")
  end

  test "inspect never shows a key" do
    MishkaPay.Test.start_plugin!(SiteKeys)
    {:ok, keys} = Credentials.fetch("acme", "site-a")

    refute inspect(keys) =~ "sk_test"
    refute inspect(keys) =~ "whsec"
    assert inspect(keys) =~ "site-a"
  end

  test "a platform key answers each site's connected account, which must be a plain id" do
    MishkaPay.Test.put_keys(
      "acme",
      %{secret_key: "sk_platform", account_id: " acct_1 "},
      "site-b"
    )

    assert {:ok, %Credentials{account_id: "acct_1"}} = Credentials.fetch("acme", "site-b")

    MishkaPay.Test.put_keys("acme", %{secret_key: "sk_platform"}, "platform")
    assert {:ok, %Credentials{account_id: nil}} = Credentials.fetch("acme", "platform")

    for id <- ["acct_1\r\nx-other: 1", "acct 1", "", 7] do
      MishkaPay.Test.put_keys("acme", %{secret_key: "sk_platform", account_id: id}, "site-b")

      assert {:error, %Errors.Invalid{errors: [%Validation{field: :account_id} | _]}} =
               Credentials.fetch("acme", "site-b")
    end
  end

  test "the first plugin that answers wins" do
    MishkaPay.Test.start_plugin!(FallbackKeys)
    MishkaPay.Test.start_plugin!(SiteKeys)

    assert {:ok, %{secret_key: "sk_test_site_a"}} = Credentials.fetch("acme", "site-a")
    assert {:ok, %{secret_key: "sk_test_fallback"}} = Credentials.fetch("acme", "site-z")
  end

  test "an answer that is not valid keys is refused on its field" do
    MishkaPay.Test.start_plugin!(SiteKeys)

    assert {:error, %Errors.Invalid{errors: [%Validation{field: :mode}]}} =
             Credentials.fetch("acme", "site-unknown-mode")

    assert {:error, %Errors.Invalid{errors: [%Validation{field: :token}]}} =
             Credentials.fetch("acme", "site-extra-key")
  end

  test "an answer that is not a map is refused, never a crash" do
    MishkaPay.Test.start_plugin!(SiteKeys)

    assert {:error, %Errors.Invalid{errors: [%Validation{field: :credentials}]}} =
             Credentials.fetch("acme", "site-not-a-map")
  end

  test "an answer read from JSON works, and cannot change the provider it is for" do
    MishkaPay.Test.start_plugin!(SiteKeys)

    assert {:ok, keys} = Credentials.fetch("acme", "site-from-json")
    assert keys.provider == "acme"
    assert keys.mode == :live
    assert keys.secret_key == "sk_live_json"
    assert keys.extra == %{}
  end

  test "a tenant's refund rule is read at runtime: once by default, many when its settings say so" do
    MishkaPay.Test.put_keys("acme", %{secret_key: "sk_test_a"})
    assert {:ok, %{refunds: :once}} = Credentials.fetch("acme", "site-a")

    MishkaPay.Test.put_keys("acme", %{secret_key: "sk_test_a", refunds: "many"})
    assert {:ok, %{refunds: :many}} = Credentials.fetch("acme", "site-a")

    MishkaPay.Test.put_keys("acme", %{secret_key: "sk_test_a", refunds: "sometimes"})

    assert {:error, %Errors.Invalid{errors: [%Validation{field: :refunds}]}} =
             Credentials.fetch("acme", "site-a")
  end

  test "older webhook secrets are kept beside the current one, checked and never shown" do
    MishkaPay.Test.put_keys("acme", %{secret_key: "sk_test_a"})
    assert {:ok, %{webhook_secrets: []} = keys} = Credentials.fetch("acme", "site-a")
    assert Credentials.webhook_secrets(keys) == []

    MishkaPay.Test.put_keys("acme", %{
      secret_key: "sk_test_a",
      webhook_secret: "whsec_new",
      webhook_secrets: [" whsec_old ", "whsec_new"]
    })

    assert {:ok, keys} = Credentials.fetch("acme", "site-a")
    assert Credentials.webhook_secrets(keys) == ["whsec_new", "whsec_old"]
    refute inspect(keys) =~ "whsec"

    MishkaPay.Test.put_keys("acme", %{secret_key: "sk_test_a", webhook_secrets: ["whsec_old"]})
    assert {:ok, keys} = Credentials.fetch("acme", "site-a")
    assert Credentials.webhook_secrets(keys) == ["whsec_old"]

    for bad <- [["whsec_old", ""], ["whsec_old", 42], "whsec_old"] do
      MishkaPay.Test.put_keys("acme", %{secret_key: "sk_test_a", webhook_secrets: bad})

      assert {:error, %Errors.Invalid{errors: [%Validation{field: :webhook_secrets}]}} =
               Credentials.fetch("acme", "site-a")
    end
  end

  defp watch_fetches,
    do: :telemetry_test.attach_event_handlers(self(), [[:mishka_pay, :credentials, :stop]])

  @tag :capture_log
  test "a plugin that exits or throws is a missing-keys error, and the caller lives on" do
    MishkaPay.Test.start_plugin!(SiteKeys)
    ref = watch_fetches()

    for tenant <- ["site-exit", "site-throw"] do
      assert {:error, %Errors.MissingCredentials{reason: :exited}} =
               Credentials.fetch("acme", tenant)

      assert_received {[:mishka_pay, :credentials, :stop], ^ref, _,
                       %{tenant: ^tenant, outcome: :exited}}
    end
  end

  # No time passes here: with a limit of 0 the hanging plugin cannot answer, and the stop event
  # says why the fetch ended.
  test "a plugin that never answers is stopped at the time limit" do
    MishkaPay.Test.start_plugin!(SiteKeys)
    ref = watch_fetches()

    assert {:error, %Errors.MissingCredentials{reason: :timeout}} =
             Credentials.fetch("acme", "site-hang", timeout: 0)

    assert_received {[:mishka_pay, :credentials, :stop], ^ref, _,
                     %{tenant: "site-hang", outcome: :timeout}}
  end

  test "every fetch tells its outcome, never a key" do
    MishkaPay.Test.start_plugin!(SiteKeys)
    ref = watch_fetches()

    assert {:ok, _keys} = Credentials.fetch("acme", "site-a")

    assert_received {[:mishka_pay, :credentials, :stop], ^ref, _,
                     %{tenant: "site-a", outcome: :ok} = meta}

    refute inspect(meta) =~ "sk_test"
  end

  test "a time limit that is not milliseconds or :infinity is refused" do
    for timeout <- [-1, nil, "5s"] do
      assert_raise ArgumentError, ~r/timeout/, fn ->
        Credentials.fetch("acme", nil, timeout: timeout)
      end
    end
  end

  @tag :capture_log
  test "a plugin that raises leaves the keys missing, never half read" do
    MishkaPay.Test.start_plugin!(SiteKeys)

    assert {:error, %Errors.MissingCredentials{reason: :raised}} =
             Credentials.fetch("acme", "site-boom")
  end

  describe "whose the keys are" do
    defp owned(keys, tenant) do
      MishkaPay.Test.put_keys("acme", Map.merge(%{secret_key: "sk_test_a"}, keys), tenant)
      {:ok, keys} = Credentials.fetch("acme", tenant)
      Credentials.keys_owner(keys)
    end

    test "the tenant the answer names owns them, and the call's tenant stays on the keys" do
      assert owned(%{tenant: 42}, "a-name") == %{tenant: "42", keys_owner: "tenant:42"}
      assert owned(%{"tenant" => nil}, "b-name") == %{tenant: nil, keys_owner: "all"}
      assert {:ok, %{tenant: "a-name"}} = Credentials.fetch("acme", "a-name")
    end

    test "unsaid, the webhook secret owns them, never shown, and a new one changes it later" do
      a = owned(%{webhook_secret: "whsec_a"}, "a")
      b = owned(%{webhook_secret: "whsec_a"}, "b")
      other = owned(%{webhook_secret: "whsec_other"}, "c")
      rolling = owned(%{webhook_secret: "whsec_new", webhook_secrets: ["whsec_a"]}, "d")

      assert a.keys_owner == b.keys_owner
      assert {a.tenant, b.tenant} == {"a", "b"}
      assert a.keys_owner == rolling.keys_owner
      refute a.keys_owner == other.keys_owner
      refute a.keys_owner =~ "whsec"
    end
  end

  describe "the form of a provider's keys" do
    test "a provider says its fields, and one that does not gets the usual ones" do
      assert [%Field{key: :secret_key, secret: true, required: true, label: label} | _rest] =
               Credentials.fields(Stripe)

      assert label == "Secret key"

      assert for(field <- Credentials.fields(PayPal), field.required, do: field.key) ==
               [:publishable_key, :secret_key]

      assert Credentials.fields(Offline) == []
      assert [%Field{key: :secret_key, required: true} | _usual] = Credentials.fields(Acme)
    end

    test "a field tells a test key from a live one" do
      [secret | _rest] = Credentials.fields(Stripe)

      assert Field.mode_of(secret, "sk_test_1") == :test
      assert Field.mode_of(secret, " rk_live_1") == :live
      assert Field.mode_of(secret, "whatever") == nil
      assert Field.mode_of(secret, nil) == nil
    end

    test "what the form took becomes the keys, without empty and unknown ones" do
      values = %{"secret_key" => " sk_test_1 ", "publishable_key" => "", "admin" => "x"}

      assert Credentials.from_fields(Credentials.fields(Stripe), values) == %{
               secret_key: "sk_test_1"
             }
    end

    test "a host asks by the provider's id" do
      MishkaPay.Test.start_plugin!(Acme)
      assert {:ok, [%Field{key: :secret_key} | _usual]} = MishkaPay.credential_fields("acme")
      assert {:error, %Errors.UnknownProvider{}} = MishkaPay.credential_fields("nope")
    end

    test "a provider that needs a secret key is refused without one" do
      MishkaPay.Test.put_keys("acme", %{mode: :test}, "no-key")

      assert {:error, %Errors.Invalid{errors: [%{field: :secret_key}]}} =
               Credentials.fetch("acme", "no-key")
    end
  end
end
