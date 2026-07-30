defmodule SymphonyElixir.Jira.AgentTool do
  @moduledoc """
  Provider-native Jira Cloud REST tool exposed to Codex app-server turns.
  """

  alias SymphonyElixir.Jira.Client

  @jira_rest_tool "jira_rest"
  @default_agent_tool_mode "read_only"
  @agent_tool_modes ["read_only", "full_access", "disabled"]
  @read_only_methods ["GET"]
  @full_access_methods ["GET", "POST", "PUT", "DELETE"]

  @spec validate_config(map()) :: :ok | {:error, :invalid_jira_agent_tool_mode}
  def validate_config(tracker_settings) do
    if agent_tool_mode(tracker_settings) in @agent_tool_modes do
      :ok
    else
      {:error, :invalid_jira_agent_tool_mode}
    end
  end

  @spec execute(String.t() | nil, term(), keyword()) :: map()
  def execute(tool, arguments, opts) do
    tracker_settings = Keyword.get(opts, :tracker_settings, %{})
    mode = agent_tool_mode(tracker_settings)

    case {tool, mode} do
      {@jira_rest_tool, "disabled"} ->
        failure_response(tool_error_payload(:jira_agent_tool_disabled))

      {@jira_rest_tool, mode} when mode in ["read_only", "full_access"] ->
        execute_jira_rest(arguments, opts, mode)

      {@jira_rest_tool, _invalid_mode} ->
        failure_response(tool_error_payload(:invalid_jira_agent_tool_mode))

      {other, _mode} ->
        unsupported_tool_response(other, tracker_settings)
    end
  end

  @spec tool_specs(map()) :: [map()]
  def tool_specs(tracker_settings \\ %{}) do
    case agent_tool_mode(tracker_settings) do
      "disabled" ->
        []

      mode when mode in ["read_only", "full_access"] ->
        [
          %{
            "name" => @jira_rest_tool,
            "description" => tool_description(mode),
            "inputSchema" => input_schema(mode)
          }
        ]

      _invalid_mode ->
        []
    end
  end

  defp execute_jira_rest(arguments, opts, mode) do
    jira_client = Keyword.get(opts, :jira_client, &Client.request/5)
    client_opts = Keyword.take(opts, [:tracker_settings])

    with {:ok, method, path, query, body} <- normalize_arguments(arguments, mode),
         {:ok, %{status: status, body: response_body}} <-
           jira_client.(method, path, query, body, client_opts),
         true <- is_integer(status) do
      rest_response(status, response_body)
    else
      {:error, reason} -> failure_response(tool_error_payload(reason))
      _ -> failure_response(tool_error_payload(:jira_unknown_payload))
    end
  end

  defp normalize_arguments(arguments, mode) when is_map(arguments) do
    with {:ok, method} <- normalize_method(Map.get(arguments, "method"), mode),
         {:ok, path} <- normalize_path(Map.get(arguments, "path")),
         {:ok, query} <- normalize_query(Map.get(arguments, "query")),
         :ok <- validate_body(Map.get(arguments, "body"), mode) do
      {:ok, method, path, query, Map.get(arguments, "body")}
    end
  end

  defp normalize_arguments(_arguments, _mode), do: {:error, :invalid_arguments}

  defp normalize_method(method, mode) when is_binary(method) do
    normalized = method |> String.trim() |> String.upcase()
    allowed_methods = allowed_methods(mode)

    cond do
      normalized not in @full_access_methods ->
        {:error, :invalid_method}

      normalized not in allowed_methods ->
        {:error, {:jira_method_not_allowed, normalized, mode, allowed_methods}}

      true ->
        {:ok, normalized}
    end
  end

  defp normalize_method(_method, _mode), do: {:error, :invalid_method}

  defp normalize_path(path) when is_binary(path) do
    trimmed = String.trim(path)

    if String.starts_with?(trimmed, "/rest/api/3/") and
         not String.contains?(trimmed, ["://", "\n", "\r", <<0>>]) do
      {:ok, trimmed}
    else
      {:error, :invalid_path}
    end
  end

  defp normalize_path(_path), do: {:error, :invalid_path}

  defp normalize_query(nil), do: {:ok, %{}}
  defp normalize_query(query) when is_map(query), do: {:ok, query}
  defp normalize_query(_query), do: {:error, :invalid_query}

  defp validate_body(nil, _mode), do: :ok
  defp validate_body(_body, "full_access"), do: :ok
  defp validate_body(_body, "read_only"), do: {:error, :jira_read_only_body_not_allowed}

  defp rest_response(status, body) do
    dynamic_tool_response(status in 200..299, encode_payload(%{"status" => status, "body" => body}))
  end

  defp failure_response(payload), do: dynamic_tool_response(false, encode_payload(payload))

  defp dynamic_tool_response(success, output) do
    %{
      "success" => success,
      "output" => output,
      "contentItems" => [%{"type" => "inputText", "text" => output}]
    }
  end

  defp encode_payload(payload) do
    case Jason.encode(payload, pretty: true) do
      {:ok, output} -> output
      {:error, _reason} -> inspect(payload)
    end
  end

  defp unsupported_tool_response(tool, tracker_settings) do
    failure_response(%{
      "error" => %{
        "message" => "Unsupported dynamic tool: #{inspect(tool)}.",
        "supportedTools" => supported_tool_names(tracker_settings)
      }
    })
  end

  defp tool_error_payload(:invalid_arguments) do
    %{"error" => %{"message" => "jira_rest expects an object with method and path."}}
  end

  defp tool_error_payload(:invalid_method) do
    %{"error" => %{"message" => "jira_rest.method must be GET, POST, PUT, or DELETE."}}
  end

  defp tool_error_payload({:jira_method_not_allowed, method, mode, allowed_methods}) do
    %{
      "error" => %{
        "message" => "jira_rest method #{method} is not allowed in #{mode} mode.",
        "allowedMethods" => allowed_methods
      }
    }
  end

  defp tool_error_payload(:jira_read_only_body_not_allowed) do
    %{"error" => %{"message" => "jira_rest does not accept a request body in read_only mode."}}
  end

  defp tool_error_payload(:jira_agent_tool_disabled) do
    %{"error" => %{"message" => "jira_rest is disabled by tracker.provider.agent_tool_mode."}}
  end

  defp tool_error_payload(:invalid_jira_agent_tool_mode) do
    %{"error" => %{"message" => "Invalid tracker.provider.agent_tool_mode."}}
  end

  defp tool_error_payload(:invalid_path) do
    %{"error" => %{"message" => "jira_rest.path must begin with /rest/api/3/."}}
  end

  defp tool_error_payload(:invalid_query) do
    %{"error" => %{"message" => "jira_rest.query must be a JSON object when provided."}}
  end

  defp tool_error_payload(:missing_jira_api_token) do
    %{
      "error" => %{
        "message" => "Symphony is missing Jira auth. Set tracker.provider.api_token or export JIRA_API_TOKEN."
      }
    }
  end

  defp tool_error_payload({:jira_api_request, reason}) do
    %{
      "error" => %{
        "message" => "Jira API request failed before receiving a successful response.",
        "reason" => inspect(reason)
      }
    }
  end

  defp tool_error_payload(reason) do
    %{"error" => %{"message" => "Jira REST tool execution failed.", "reason" => inspect(reason)}}
  end

  defp input_schema(mode) do
    properties = %{
      "method" => %{
        "type" => "string",
        "enum" => allowed_methods(mode),
        "description" => "Jira REST method."
      },
      "path" => %{
        "type" => "string",
        "description" => "Jira REST v3 path beginning with /rest/api/3/."
      },
      "query" => %{
        "type" => ["object", "null"],
        "description" => "Optional query parameters.",
        "additionalProperties" => true
      }
    }

    properties =
      if mode == "full_access" do
        Map.put(properties, "body", %{"description" => "Optional JSON request body."})
      else
        properties
      end

    %{
      "type" => "object",
      "additionalProperties" => false,
      "required" => ["method", "path"],
      "properties" => properties
    }
  end

  defp tool_description("read_only") do
    "Execute a read-only Jira Cloud REST v3 GET request using Symphony's configured auth."
  end

  defp tool_description("full_access") do
    "Execute a Jira Cloud REST v3 request using Symphony's configured auth."
  end

  defp allowed_methods("read_only"), do: @read_only_methods
  defp allowed_methods("full_access"), do: @full_access_methods

  defp agent_tool_mode(%{provider: provider}) when is_map(provider) do
    provider
    |> Map.get("agent_tool_mode", Map.get(provider, :agent_tool_mode))
    |> normalize_agent_tool_mode()
  end

  defp agent_tool_mode(_tracker_settings), do: @default_agent_tool_mode

  defp normalize_agent_tool_mode(nil), do: @default_agent_tool_mode

  defp normalize_agent_tool_mode(mode) when is_binary(mode) do
    mode
    |> String.trim()
    |> String.downcase()
  end

  defp normalize_agent_tool_mode(_mode), do: :invalid

  defp supported_tool_names(tracker_settings) do
    Enum.map(tool_specs(tracker_settings), & &1["name"])
  end
end
