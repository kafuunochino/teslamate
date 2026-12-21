# Render only hard-coded fixtures; --no-start keeps Repo and vehicle services off.
{:ok, _} = Application.ensure_all_started(:tzdata)
{:ok, _} = Application.ensure_all_started(:phoenix)
# Verified route helpers require initialized endpoint metadata even when
# writing static HTML. No HTTP listener, watchers or database are started.
{:ok, _} = TeslaMateWeb.Endpoint.start_link(server: false, watchers: [], code_reloader: false)
[directory] = System.argv()
File.mkdir_p!(Path.join(directory, "preview"))

for page <- ["home", "trips", "trip", "charging"] do
  File.write!(
    Path.join([directory, "preview", page <> ".html"]),
    TeslaMateWeb.PortalPreview.document(page)
  )
end

html =
  Phoenix.View.render_to_string(TeslaMateWeb.PortalView, "index.html",
    current_user: nil,
    registration_policy: %{allow_registration: true, require_invitation: true}
  )

File.write!(Path.join(directory, "portal.html"), html)
