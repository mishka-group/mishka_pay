defmodule ShopWeb.Router do
  use ShopWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {ShopWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/", ShopWeb do
    pipe_through :browser

    live "/", ShopLive
    live "/sell", SellLive
    post "/member", MemberController, :sign_in
    delete "/member", MemberController, :sign_out

    live "/staff/sign-in", StaffSignInLive
    post "/staff", StaffController, :sign_in
    delete "/staff", StaffController, :sign_out

    live_session :staff, on_mount: ShopWeb.StaffAuth do
      live "/staff", StaffLive
    end
  end

  # Other scopes may use custom stacks.
  # scope "/api", ShopWeb do
  #   pipe_through :api
  # end
end
