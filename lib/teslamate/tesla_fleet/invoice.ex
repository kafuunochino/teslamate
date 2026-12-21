defmodule TeslaMate.TeslaFleet.Invoice do
  @moduledoc "Short-lived invoice downloads restricted to the car and grant that returned the invoice."
  alias TeslaMate.{Accounts, TeslaFleet}
  alias TeslaMate.TeslaFleet.{Client, Scopes}
  alias TeslaMateWeb.Endpoint
  @salt "fleet-invoice-v1"

  def links(%{"data" => rows}, user, session, car) when is_list(rows) and is_binary(session) do
    with %{id: grant_id, updated_at: version} = grant <- TeslaFleet.connection(user),
         :ok <- TeslaFleet.current_grant(user, session, grant, car.vin) do
      for %{"vin" => vin, "invoices" => invoices} = row <- rows,
          vin == car.vin,
          is_list(invoices),
          %{"contentId" => id} <- invoices,
          valid_id?(id) do
        payload = {user.id, hash(session), car.id, grant_id, version, id}

        %{
          site: row["siteLocationName"],
          date: row["chargeStartDateTime"],
          proof: Phoenix.Token.encrypt(Endpoint, @salt, payload)
        }
      end
    else
      _ -> []
    end
  end

  def links(_, _, _, _), do: []

  def fetch(user, token, ticket)
      when is_binary(token) and is_binary(ticket) and byte_size(ticket) <= 1500 do
    session = hash(token)
    uid = user.id

    with {:ok, {^uid, ^session, car_id, grant_id, version, id}} <-
           Phoenix.Token.decrypt(Endpoint, @salt, ticket, max_age: 300),
         true <- valid_id?(id),
         %{id: ^uid} <- Accounts.get_user_by_session_token(token),
         %{id: ^grant_id, updated_at: ^version} <- TeslaFleet.connection(user),
         %{vin: vin} <- Enum.find(TeslaFleet.connected_cars(user), &(&1.id == car_id)) do
      TeslaFleet.with_grant(user, fn grant ->
        with true <- grant.id == grant_id and "vehicle_charging_cmds" in Scopes.effective(grant),
             :ok <- TeslaFleet.current_grant(user, token, grant, vin),
             {:ok, "%PDF-" <> _ = pdf} when byte_size(pdf) <= 12_000_000 <-
               Client.invoice(id, grant.access),
             :ok <- TeslaFleet.current_grant(user, token, grant, vin) do
          {:ok, pdf}
        else
          _ -> {:error, :invalid_invoice}
        end
      end)
    else
      _ -> {:error, :invalid_invoice}
    end
  end

  def fetch(_, _, _), do: {:error, :invalid_invoice}
  defp hash(token), do: :crypto.hash(:sha256, token)
  defp valid_id?(id), do: is_binary(id) and Regex.match?(~r/\A[A-Za-z0-9_-]{1,180}\z/, id)
end
