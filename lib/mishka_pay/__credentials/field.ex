# SPDX-FileCopyrightText: 2026 Mishka Group contributors <https://github.com/mishka-group/mishka_pay/graphs/contributors>
#
# SPDX-License-Identifier: Apache-2.0

defmodule MishkaPay.Credentials.Field do
  @moduledoc """
  One field of the form a host draws for a provider's keys (`MishkaPay.credential_fields/1`), so a
  settings page takes the keys of any provider without knowing it. A guarded_struct the provider
  fills in.

    * `:key`: the name its value has in `MishkaPay.Credentials`, such as `:secret_key`; with
      `extra: true` its name inside `:extra`.
    * `:label`, `:help`: what a person reads, in the locale of the calling process: what the field
      is, and where to find its value.
    * `:secret`: `true` for a value that must stay private: show it as a password, never print or
      log it, and keep it encrypted. `false` for one that may be seen (a publishable key, a client
      id).
    * `:required`: `true` when the provider cannot work without it.
    * `:modes`: where it applies, `[:test, :live]` unless the provider says less.
    * `:prefixes`: how its value starts in each mode, when the provider tells test from live in the
      value itself: `%{test: ["sk_test_"], live: ["sk_live_"]}`. `mode_of/2` reads it, so a form can
      say that a live key was put in test mode. `%{}` when the value does not say.
  """

  use GuardedStruct

  guardedstruct authorized_fields: true do
    field :key, atom(), enforce: true, derives: "validate(not_nil_value, atom)"
    field :label, String.t(), enforce: true, derives: "validate(not_nil_value, string, not_empty)"
    field :help, String.t(), derives: "validate(string)"
    field :secret, boolean(), default: false, derives: "validate(not_nil_value, boolean)"
    field :required, boolean(), default: false, derives: "validate(not_nil_value, boolean)"
    field :extra, boolean(), default: false, derives: "validate(not_nil_value, boolean)"
    field :modes, [:test | :live], default: [:test, :live], validator: {__MODULE__, :modes}
    dynamic_field :prefixes
  end

  @modes [:test, :live]

  @doc false
  def modes(field, [_ | _] = modes) do
    case modes -- @modes do
      [] -> {:ok, field, modes}
      _unknown -> {:error, field, "modes are :test and :live"}
    end
  end

  def modes(field, _other), do: {:error, field, "modes are :test and :live"}

  @doc """
  The mode `value` belongs to, `:test` or `:live`, as its prefix says; `nil` when the field has no
  prefixes or the value has none of them.
  """
  @spec mode_of(t(), term()) :: :test | :live | nil
  def mode_of(%__MODULE__{prefixes: prefixes}, value) when is_binary(value) do
    text = String.trim(value)

    Enum.find(@modes, fn mode ->
      prefixes |> Kernel.||(%{}) |> Map.get(mode, []) |> Enum.any?(&String.starts_with?(text, &1))
    end)
  end

  def mode_of(%__MODULE__{}, _none), do: nil
end
