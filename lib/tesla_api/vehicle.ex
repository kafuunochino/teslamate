defmodule TeslaApi.Vehicle do
  alias __MODULE__.State.{Charge, Climate, Drive, VehicleConfig, VehicleState}
  alias TeslaApi.{Auth, Error}

  @derive {Inspect, only: [:state, :in_service, :api_version]}
  defstruct id: nil,
            vehicle_id: nil,
            vin: nil,
            tokens: [],
            state: "unknown",
            option_codes: [],
            in_service: false,
            display_name: nil,
            color: nil,
            calendar_enabled: nil,
            backseat_token: nil,
            backseat_token_updated_at: nil,
            api_version: nil,
            charge_state: nil,
            climate_state: nil,
            drive_state: nil,
            gui_settings: nil,
            vehicle_config: nil,
            vehicle_state: nil

  def list(%Auth{} = auth) do
    endpoint_url =
      case Auth.region(auth) do
        :chinese -> System.get_env("TESLA_API_HOST", "https://owner-api.vn.cloud.tesla.cn")
        _global -> System.get_env("TESLA_API_HOST", "https://owner-api.teslamotors.com")
      end

    TeslaApi.get(endpoint_url <> "/api/1/products",
      opts: [access_token: auth.token]
    )
    |> handle_response(:list)
  end

  def get(%Auth{} = auth, id) do
    endpoint_url =
      case Auth.region(auth) do
        :chinese -> System.get_env("TESLA_API_HOST", "https://owner-api.vn.cloud.tesla.cn")
        _global -> System.get_env("TESLA_API_HOST", "https://owner-api.teslamotors.com")
      end

    TeslaApi.get(endpoint_url <> "/api/1/vehicles/#{id}",
      opts: [access_token: auth.token]
    )
    |> handle_response(:vehicle)
  end

  def get_with_state(%Auth{} = auth, id) do
    endpoint_url =
      case Auth.region(auth) do
        :chinese -> System.get_env("TESLA_API_HOST", "https://owner-api.vn.cloud.tesla.cn")
        _global -> System.get_env("TESLA_API_HOST", "https://owner-api.teslamotors.com")
      end

    TeslaApi.get(
      endpoint_url <> "/api/1/vehicles/#{id}/vehicle_data",
      query: [
        endpoints:
          "charge_state;climate_state;closures_state;drive_state;gui_settings;location_data;vehicle_config;vehicle_state;vehicle_data_combo"
      ],
      opts: [access_token: auth.token]
    )
    |> handle_response(:vehicle)
  end

  def list_result(result) do
    result
    |> Enum.filter(&match?(%{"vehicle_id" => _}, &1))
    |> Enum.map(&result/1)
  end

  def result(v) when is_map(v) do
    state = if is_map(v["vehicle_state"]), do: VehicleState.result(v["vehicle_state"])
    codes = v["option_codes"]

    %__MODULE__{
      id: v["id"],
      vehicle_id: v["vehicle_id"],
      vin: v["vin"],
      tokens: v["tokens"],
      state: v["state"] || "unknown",
      option_codes: if(is_binary(codes), do: String.split(codes, ","), else: []),
      in_service: v["in_service"],
      display_name: (state && state.vehicle_name) || v["display_name"],
      color: v["color"],
      calendar_enabled: v["calendar_enabled"],
      backseat_token: v["backseat_token"],
      backseat_token_updated_at: v["backseat_token_updated_at"],
      api_version: v["api_version"],
      charge_state: if(is_map(v["charge_state"]), do: Charge.result(v["charge_state"])),
      climate_state: if(is_map(v["climate_state"]), do: Climate.result(v["climate_state"])),
      drive_state: if(is_map(v["drive_state"]), do: Drive.result(v["drive_state"])),
      vehicle_config:
        if(is_map(v["vehicle_config"]), do: VehicleConfig.result(v["vehicle_config"])),
      vehicle_state: state
    }
  end

  defp handle_response({:ok, %Tesla.Env{} = env}, shape) do
    case env do
      %Tesla.Env{status: status, body: %{"response" => res}} when status in 200..299 ->
        case {shape, res} do
          {:list, rows} when is_list(rows) -> {:ok, list_result(rows)}
          {:vehicle, row} when is_map(row) -> {:ok, result(row)}
          _ -> {:error, %Error{reason: :invalid_response}}
        end

      %Tesla.Env{status: 401} = env ->
        {:error, %Error{reason: :unauthorized, env: env}}

      %Tesla.Env{status: 404, body: %{"error" => "not_found"}} = env ->
        {:error, %Error{reason: :vehicle_not_found, env: env}}

      %Tesla.Env{status: 405, body: %{"error" => "vehicle is currently in service"}} = env ->
        {:error, %Error{reason: :vehicle_in_service, env: env}}

      %Tesla.Env{status: 408, body: %{"error" => "vehicle unavailable:" <> _}} = env ->
        {:error, %Error{reason: :vehicle_unavailable, env: env}}

      %Tesla.Env{status: 429} = response ->
        value = Tesla.get_header(response, "retry-after")
        {:error, %Error{reason: :too_many_request, message: retry_seconds(value)}}

      %Tesla.Env{status: 403, body: %{"error" => "account disabled: EXCEEDED_LIMIT"}} ->
        # Tesla sends no retry-after header for this error, so back off for 15
        # minutes instead of falling through to the :unknown handler's 10-30s retry.
        {:error, %Error{reason: :too_many_request, message: 900}}

      %Tesla.Env{status: 504} = env ->
        {:error, %Error{reason: :timeout, env: env}}

      %Tesla.Env{status: status, body: %{"error" => msg}} = env when status >= 500 ->
        {:error, %Error{reason: :unknown, message: msg, env: env}}

      %Tesla.Env{body: body} = env ->
        {:error, %Error{reason: :unknown, message: inspect(body), env: env}}
    end
  end

  defp handle_response({:error, reason}, _opts) when is_atom(reason) do
    {:error, %Error{reason: reason}}
  end

  defp handle_response({:error, reason}, _opts) do
    {:error, %Error{reason: :unknown, message: reason}}
  end

  # Retry-After may be missing or an HTTP date rather than seconds.
  # Never schedule a tight retry loop on a malformed or zero delay.
  defp retry_seconds(value) when is_binary(value) and byte_size(value) <= 10 do
    case Integer.parse(value) do
      {n, ""} when n > 0 -> min(n, 4_294_967)
      _ -> 300
    end
  end

  defp retry_seconds(_), do: 300
end
