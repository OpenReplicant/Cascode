defmodule CascodeWeb.Layouts do
  @moduledoc "The page around the window."
  use Phoenix.Component

  def root(assigns) do
    assigns = assign(assigns, :c, assigns.conn.private.cascode)

    ~H"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <meta name="csrf-token" content={Plug.CSRFProtection.get_csrf_token()} />
        <meta name="cascode-socket" content={@c.socket} />
        <.live_title suffix=" · Cascode">{assigns[:page_title]}</.live_title>
        <link rel="stylesheet" href={@c.base <> "/assets/app.css"} />
        <script defer src={@c.base <> "/assets/phoenix.min.js"}>
        </script>
        <script defer src={@c.base <> "/assets/phoenix_live_view.min.js"}>
        </script>
        <script defer src={@c.base <> "/assets/hooks.js"}>
        </script>
        <script defer src={@c.base <> "/assets/app.js"}>
        </script>
      </head>
      <body class="cascode-page">{@inner_content}</body>
    </html>
    """
  end
end
