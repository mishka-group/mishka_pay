defmodule Shop.Accounts.Staff do
  @moduledoc """
  A person who works for one site (`:tenant`) of the demo shop. Kept apart from
  `Shop.Accounts.Member`: a member is whoever typed an email, and typing a staff member's must give
  nobody their rights.

  `:hire` adds one with a code of their own, kept only as a salted hash (`Shop.Accounts.Staff.Code`);
  the seeds hire the first, and signing in never makes anybody. `:disable` takes the rights away and
  closes that person's open pages. The row stays, since payments name it, and hiring the same person
  again gives a new code, not the rights.

  A stand-in, to show the pattern around it: a copied session cookie stays valid until the person is
  disabled, so a real host uses its own accounts with revocable sessions here.
  """

  use Ash.Resource, domain: Shop.Accounts, data_layer: AshPostgres.DataLayer

  alias Shop.Accounts.Staff.Code

  postgres do
    table "staff"
    repo Shop.Repo
  end

  actions do
    defaults [:read]

    create :hire do
      accept [:email, :tenant]
      argument :code, :string, allow_nil?: false, sensitive?: true, constraints: [min_length: 12]
      upsert? true
      upsert_identity :unique_email
      upsert_fields [:code_hash]
      change {Shop.Accounts.Member.Email, []}
      change {Code, []}
    end

    update :disable do
      accept []
      require_atomic? false
      change set_attribute(:active, false)

      change after_transaction(fn
               _changeset, {:ok, staff}, _context ->
                 ShopWeb.StaffAuth.disconnect(staff.id)
                 {:ok, staff}

               _changeset, error, _context ->
                 error
             end)
    end
  end

  attributes do
    uuid_primary_key :id
    attribute :email, :string, allow_nil?: false, public?: true, constraints: [max_length: 254]
    attribute :tenant, :string, allow_nil?: false, public?: true
    attribute :active, :boolean, allow_nil?: false, public?: true, default: true
    attribute :code_hash, :string, allow_nil?: false, sensitive?: true
    timestamps()
  end

  identities do
    identity :unique_email, [:email]
  end
end

defmodule Shop.Accounts.Staff.Code do
  @moduledoc """
  A staff member's code as it is kept: PBKDF2 with a salt of its own, never the code. As a change it
  hashes the `:code` argument.
  """

  use Ash.Resource.Change

  @rounds 600_000

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.before_action(changeset, fn changeset ->
      code = Ash.Changeset.get_argument(changeset, :code)
      Ash.Changeset.force_change_attribute(changeset, :code_hash, hash(code))
    end)
  end

  @doc "Whether `code` is the one `kept`, in constant time; with none kept, as slow and `false`."
  def match?(code, nil) do
    _same_work = derive(code, <<0::128>>)
    false
  end

  def match?(code, kept) do
    <<salt::binary-16, hash::binary>> = Base.decode64!(kept)
    code |> derive(salt) |> Plug.Crypto.secure_compare(hash)
  end

  defp hash(code) do
    salt = :crypto.strong_rand_bytes(16)
    Base.encode64(salt <> derive(code, salt))
  end

  defp derive(code, salt), do: :crypto.pbkdf2_hmac(:sha256, code, salt, @rounds, 32)
end

defmodule Shop.Accounts.StaffOfSite do
  @moduledoc """
  The policy check of what only staff may do to a payment: the actor is a `Shop.Accounts.Staff` at
  work in the payment's own site. It decides before the action starts, so a refusal never reaches the
  payment's provider.
  """

  use Ash.Policy.SimpleCheck

  alias Shop.Accounts.Staff

  @impl true
  def describe(_opts), do: "a staff member of the payment's site"

  @impl true
  def match?(%Staff{active: true, tenant: site}, %{changeset: %{data: %{tenant: site}}}, _opts),
    do: true

  def match?(_actor, _context, _opts), do: false
end
