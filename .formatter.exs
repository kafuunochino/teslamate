[
  import_deps: [:ecto, :phoenix, :phoenix_live_view, :tesla],
  inputs: ["*.{heex,ex,exs}", "priv/*/seeds.exs", "{config,lib,test}/**/*.{heex,ex,exs}"],
  plugins: [Phoenix.LiveView.HTMLFormatter],
  migrate_eex_to_curly_interpolation: false,
  subdirectories: ["priv/*/migrations"]
]
