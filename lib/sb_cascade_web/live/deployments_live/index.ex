defmodule SbCascadeWeb.DeploymentsLive.Index do
  use SbCascadeWeb, :live_view

  alias SbCascade.Deployments
  alias SbCascade.Deployments.Worker

  @refresh_interval 5_000

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Phoenix.PubSub.subscribe(SbCascade.PubSub, "deployments")
      Process.send_after(self(), :refresh_deployments, @refresh_interval)
    end

    {:ok, load_deployments(socket)}
  end

  @impl true
  def handle_event("publish-site", _params, socket) do
    case Deployments.request_manual_deployment(socket.assigns.current_user.id) do
      {:ok, _event} ->
        {:noreply,
         socket
         |> put_flash(:info, "Site build requested")
         |> load_deployments()}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Could not request a site build")}
    end
  end

  def handle_event("retry", %{"id" => id}, socket) do
    case Deployments.request_retry(socket.assigns.current_user.id, id) do
      {:ok, _event} ->
        {:noreply,
         socket
         |> put_flash(:info, "A new build was requested")
         |> load_deployments()}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Could not request another build")}
    end
  end

  def handle_event("refresh", _params, socket) do
    Worker.refresh()
    {:noreply, put_flash(socket, :info, "Build status refresh requested")}
  end

  @impl true
  def handle_info(:refresh_deployments, socket) do
    Worker.refresh()
    Process.send_after(self(), :refresh_deployments, @refresh_interval)
    {:noreply, load_deployments(socket)}
  end

  def handle_info({:deployment_failed, deployment_id}, socket) do
    deployment = Deployments.get_deployment!(deployment_id)

    if initiated_by_current_user?(deployment, socket) do
      {:noreply,
       socket
       |> put_flash(
         :error,
         "Site build failed: #{deployment.error_summary || "see build output"}"
       )
       |> load_deployments()}
    else
      {:noreply, load_deployments(socket)}
    end
  end

  def handle_info({:deployment_completed, deployment_id}, socket) do
    deployment = Deployments.get_deployment!(deployment_id)

    if initiated_by_current_user?(deployment, socket) do
      {:noreply,
       socket
       |> put_flash(:info, "Site build completed successfully")
       |> load_deployments()}
    else
      {:noreply, load_deployments(socket)}
    end
  end

  defp load_deployments(socket) do
    deployments_config = Application.get_env(:sb_cascade, :deployments, [])

    assign(socket,
      deployments: Deployments.list_deployments(),
      pending_event_count: Deployments.pending_event_count(),
      deploy_hook_configured?:
        is_binary(deployments_config[:deploy_hook]) and deployments_config[:deploy_hook] != ""
    )
  end

  defp initiated_by_current_user?(deployment, socket) do
    Enum.any?(deployment.events, &(&1.actor_id == socket.assigns.current_user.id))
  end
end
