defmodule TeslaApi.Error do
  defexception [:reason, :message, :env]

  @redacted "[redacted]"
  # API providers and proxies can echo user input in arbitrary payloads,
  # including transport errors. Log only the error category and HTTP status.
  @impl true
  def message(%__MODULE__{reason: reason}), do: inspect(category(reason))

  def category(%__MODULE__{reason: reason}), do: category(reason)
  def category(reason) when is_atom(reason), do: reason
  def category(%exception{}), do: exception
  def category(_), do: :unknown

  def into(response, reason \\ :unknown)

  def into({:ok, %Tesla.Env{} = env}, reason) do
    message =
      case env.body do
        %{"error" => %{"message" => message}} when is_binary(message) ->
          message

        body when is_binary(body) ->
          case Floki.parse_document(body) do
            {:error, _} -> body
            {:ok, _} -> nil
          end

        _ ->
          nil
      end

    {:error, %__MODULE__{reason: reason, message: message, env: redact_env(env)}}
  end

  def into({:error, reason}, _reason) when is_atom(reason) do
    {:error, %__MODULE__{reason: reason}}
  end

  def into({:error, error}, reason) do
    {:error, %__MODULE__{reason: reason, message: error}}
  end

  def redacted(%__MODULE__{} = error) do
    %__MODULE__{
      reason: category(error.reason),
      message: if(error.message, do: @redacted),
      env: redact_env(error.env)
    }
  end

  defp redact_env(%Tesla.Env{} = env) do
    %Tesla.Env{
      method: env.method,
      status: env.status,
      url: redact_url(env.url),
      query: safe_pairs(env.query, ~w(endpoints)),
      headers: safe_pairs(env.headers, ~w(x-request-id content-type retry-after)),
      opts: safe_pairs(env.opts, ~w(receive_timeout connect_timeout)),
      body: if(env.body, do: @redacted)
    }
  end

  defp redact_env(nil), do: nil
  defp redact_env(_), do: @redacted

  defp safe_pairs(values, allowed) when is_list(values) do
    Enum.map(values, fn
      {key, value} when is_atom(key) or is_binary(key) ->
        if String.downcase(to_string(key)) in allowed, do: {key, value}, else: {key, @redacted}

      _ ->
        @redacted
    end)
  end

  defp safe_pairs(_, _), do: []

  def redact_url(url) when is_binary(url) do
    uri = URI.parse(url)
    path = String.replace(uri.path || "", ~r{(/vehicles/)[^/]+}, "\\1" <> @redacted)

    URI.to_string(%URI{
      uri
      | userinfo: nil,
        fragment: nil,
        path: path,
        query: if(uri.query, do: @redacted)
    })
  rescue
    _ -> @redacted
  end

  def redact_url(_), do: @redacted
end

defimpl Inspect, for: TeslaApi.Error do
  def inspect(error, opts) do
    error = TeslaApi.Error.redacted(error)
    fields = [%{field: :reason}, %{field: :message}, %{field: :env}]

    error
    |> Map.from_struct()
    |> Inspect.Map.inspect_as_struct("TeslaApi.Error", fields, opts)
  end
end
