defmodule Shop.Accounts.Staff do
  @moduledoc """
  A person who works for one site (`:tenant`) of the demo shop. Kept apart from
  `Shop.Accounts.Member`: a member is whoever typed an email, and typing a staff member's must give
  nobody their rights.

  The demo's gate is one code for all staff, `STAFF_CODE` in the environment (`code?/1`); without
  one nobody is staff. A real host puts its own login and roles here, a password or a passkey for
  each person, and keeps the rest: the staff member is the Ash actor, the policies of
  `Shop.Pay.Payment` ask for them (`Shop.Accounts.StaffOfSite`), and the payment keeps their id as
  who did it. Destroying the row takes the rights away, also from a page that is open.
  """

  use Ash.Resource, domain: Shop.Accounts, data_layer: AshPostgres.DataLayer

  postgres do
    table "staff"
    repo Shop.Repo
  end

  actions do
    defaults [:read, :destroy]

    create :sign_in do
      accept [:email, :tenant]
      upsert? true
      upsert_identity :unique_email
      upsert_fields []
      change {Shop.Accounts.Member.Email, []}
    end
  end

  attributes do
    uuid_primary_key :id
    attribute :email, :string, allow_nil?: false, public?: true, constraints: [max_length: 254]
    attribute :tenant, :string, allow_nil?: false, public?: true
    timestamps()
  end

  identities do
    identity :unique_email, [:tenant, :email]
  end

  @doc "Whether `code` is the shop's staff code. Always `false` when the shop has none."
  def code?(code) when is_binary(code) do
    case Application.get_env(:shop, :staff_code) || System.get_env("STAFF_CODE") do
      kept when is_binary(kept) and kept != "" -> Plug.Crypto.secure_compare(code, kept)
      _none -> false
    end
  end

  def code?(_code), do: false
end

defmodule Shop.Accounts.StaffOfSite do
  @moduledoc """
  The policy check of what only staff may do to a payment: the actor is a `Shop.Accounts.Staff` of
  the payment's own site. It decides before the action starts, so a refusal never reaches the
  payment's provider.
  """

  use Ash.Policy.SimpleCheck

  alias Shop.Accounts.Staff

  @impl true
  def describe(_opts), do: "a staff member of the payment's site"

  @impl true
  def match?(%Staff{tenant: site}, %{changeset: %{data: %{tenant: site}}}, _opts), do: true
  def match?(_actor, _context, _opts), do: false
end
