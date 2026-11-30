defmodule SbCascade.CloudflareBuilds do
  @moduledoc "HTTP client for the Cloudflare Workers Builds Deploy Hook and API."

  @api_base "https://api.cloudflare.com/client/v4"

  def trigger(hook_url) when is_binary(hook_url) do
    request = Finch.build(:post, hook_url, [{"content-type", "application/json"}], "{}")

    case Finch.request(request, SbCascade.Finch, receive_timeout: 30_000) do
      {:ok, %{status: status, body: body}} when status in 200..299 ->
        case Jason.decode(body) do
          {:ok, %{"build_uuid" => uuid} = response} ->
            {:ok, %{build_uuid: uuid, branch: response["branch"]}}

          _ ->
            {:unknown, "Cloudflare accepted the request but returned no build UUID"}
        end

      {:ok, %{status: status}} when status in 400..499 ->
        {:error, "Cloudflare Deploy Hook returned HTTP #{status}"}

      {:ok, %{status: status}} ->
        {:unknown, "Cloudflare Deploy Hook returned HTTP #{status}; acceptance is uncertain"}

      {:error, _reason} ->
        {:unknown, "Could not confirm whether Cloudflare accepted the build request"}
    end
  end

  def build_status(build_uuid, config) do
    url =
      "#{@api_base}/accounts/#{config.account_id}/builds/workers/#{config.worker_tag}/builds"

    with {:ok, %{"result" => builds}} <- api_get(url, config),
         build when not is_nil(build) <- Enum.find(builds, &(&1["build_uuid"] == build_uuid)) do
      {:ok, normalize_status(build)}
    else
      nil -> {:error, "Cloudflare did not return this build"}
      {:error, reason} -> {:error, reason}
      _ -> {:error, "Cloudflare returned an invalid build list"}
    end
  end

  def build_logs(build_uuid, config) do
    url = "#{@api_base}/accounts/#{config.account_id}/builds/builds/#{build_uuid}/logs"

    case fetch_log_pages(url, config, nil, [], 0) do
      {:ok, lines, truncated?} ->
        suffix = if truncated?, do: "\n[Log output truncated at 400 KB]", else: ""
        {:ok, sanitize_logs(Enum.join(lines, "\n") <> suffix, config)}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp fetch_log_pages(_url, _config, _cursor, lines, size) when size >= 400_000,
    do: {:ok, lines, true}

  defp fetch_log_pages(url, config, cursor, lines, size) do
    page_url = if cursor, do: "#{url}?cursor=#{URI.encode_www_form(cursor)}", else: url

    case api_get(page_url, config) do
      {:ok, %{"result" => result}} ->
        append_log_page(url, config, cursor, lines, size, result)

      {:error, reason} ->
        partial_log_result(lines, reason)

      _ ->
        {:error, "Cloudflare returned invalid build logs"}
    end
  end

  defp append_log_page(url, config, cursor, lines, size, result) do
    page_lines =
      Enum.map_join(result["lines"] || [], "\n", fn
        [_timestamp, message] -> to_string(message)
        [message] -> to_string(message)
        value -> inspect(value)
      end)

    next_lines = lines ++ [page_lines]
    next_size = size + byte_size(page_lines)
    next_cursor = result["cursor"]

    if is_binary(next_cursor) and next_cursor != "" and next_cursor != cursor do
      fetch_log_pages(url, config, next_cursor, next_lines, next_size)
    else
      {:ok, next_lines, result["truncated"] == true or next_size >= 400_000}
    end
  end

  defp partial_log_result([], reason), do: {:error, reason}
  defp partial_log_result(lines, _reason), do: {:ok, lines, true}

  defp api_get(url, config) do
    if Enum.any?([config.api_token, config.account_id, config.worker_tag], &(&1 == "")) do
      {:error, "Cloudflare Builds API credentials are not configured"}
    else
      do_api_get(url, config)
    end
  end

  defp do_api_get(url, config) do
    request =
      Finch.build(:get, url, [{"authorization", "Bearer #{config.api_token}"}])

    case Finch.request(request, SbCascade.Finch, receive_timeout: 30_000) do
      {:ok, %{status: status, body: body}} when status in 200..299 ->
        case Jason.decode(body) do
          {:ok, %{"success" => true} = response} -> {:ok, response}
          _ -> {:error, "Cloudflare returned an invalid API response"}
        end

      {:ok, %{status: status}} ->
        {:error, "Cloudflare Builds API returned HTTP #{status}"}

      {:error, _reason} ->
        {:error, "Could not reach the Cloudflare Builds API"}
    end
  end

  defp normalize_status(build) do
    outcome = build["build_outcome"]
    status = build["status"]

    normalized =
      cond do
        outcome == "success" -> "deployed"
        outcome in ["fail", "failed", "cancelled", "terminated", "skipped"] -> "failed"
        status in ["success", "completed"] -> "deployed"
        status in ["failed", "failure", "cancelled", "terminated"] -> "failed"
        status in ["queued", "initializing", "building"] -> status
        true -> "building"
      end

    %{status: normalized, branch: get_in(build, ["build_trigger_metadata", "branch"])}
  end

  defp sanitize_logs(logs, config) do
    logs
    |> redact(config.api_token)
    |> redact(config.deploy_hook)
    |> String.slice(0, 400_000)
  end

  defp redact(text, secret) when is_binary(secret) and secret != "",
    do: String.replace(text, secret, "[REDACTED]")

  defp redact(text, _secret), do: text
end
