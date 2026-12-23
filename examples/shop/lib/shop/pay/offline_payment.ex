defmodule Shop.Pay.OfflinePayment do
  @moduledoc """
  Where the offline provider (`MishkaPay.Providers.Offline`) keeps the shop's payments that are not
  made by card online, on Mishka Pay's `:offline_payment` kind.
  """

  use Ash.Resource,
    domain: Shop.Pay,
    data_layer: AshPostgres.DataLayer,
    extensions: [MishkaPay.Ash.Resource]

  mishka_pay do
    kind :offline_payment
  end

  postgres do
    table "offline_payments"
    repo Shop.Repo
  end
end
