defmodule SbCascadeWeb.ComicLive.Index do
  use SbCascadeWeb, :live_view

  import SbCascadeWeb.Components.Flop.FilterForm

  alias SbCascade.Content
  alias SbCascade.Content.Comic
  alias SbCascade.Deployments

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(SbCascade.PubSub, "deployments")
    {:ok, socket}
  end

  @impl true
  def handle_params(params, _url, socket) when socket.assigns.live_action in [:edit, :new] do
    socket = assign(socket, :page_title, page_title(socket.assigns.live_action))
    {:noreply, apply_action(socket, socket.assigns.live_action, params)}
  end

  def handle_params(params, _url, socket) do
    socket
    |> assign(:page_title, page_title(:index))
    |> assign(params: params)
    |> fetch_data()
  end

  defp fetch_data(socket) do
    case Content.list_comics(socket.assigns.params) do
      {:ok, {comics, meta}} ->
        {:noreply, assign(socket, %{comics: comics, meta: meta})}

      {:error, _meta} ->
        {:noreply, push_navigate(socket, to: ~p"/comics")}
    end
  end

  defp apply_action(socket, :edit, %{"id" => id}) do
    socket
    |> assign(:comic, Content.get_comic!(id, preload: [:comic_tags]))
  end

  defp apply_action(socket, :new, _params) do
    socket
    |> assign(:comic, %Comic{})
  end

  defp page_title(:index), do: "Listing Comics"
  defp page_title(:edit), do: "Edit Comic"
  defp page_title(:new), do: "New Comic"

  @impl true
  def handle_event("delete", %{"id" => id}, socket) do
    comic = Content.get_comic!(id)
    {:ok, _} = Content.delete_comic(comic, actor_id: socket.assigns.current_user.id)

    socket =
      if comic.published do
        put_flash(socket, :info, "Comic deleted successfully; site build requested")
      else
        put_flash(socket, :info, "Comic deleted successfully")
      end

    fetch_data(socket)
  end

  def handle_event("deploy-site", _params, socket) do
    case Deployments.request_manual_deployment(socket.assigns.current_user.id) do
      {:ok, _event} ->
        {:noreply, put_flash(socket, :info, "Site build requested")}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Could not request a site build")}
    end
  end

  def handle_event("update-filter", params, socket) do
    params = Map.delete(params, "_target")
    {:noreply, push_patch(socket, to: ~p"/comics?#{params}")}
  end

  @impl true
  def handle_info({SbCascadeWeb.ComicLive.FormComponent, {:saved, _comic}}, socket) do
    fetch_data(socket)
  end

  def handle_info({:deployment_failed, deployment_id}, socket) do
    deployment = Deployments.get_deployment!(deployment_id)

    if Enum.any?(deployment.events, &(&1.actor_id == socket.assigns.current_user.id)) do
      {:noreply,
       put_flash(
         socket,
         :error,
         "Site build failed: #{deployment.error_summary || "see build output"}"
       )}
    else
      {:noreply, socket}
    end
  end

  def handle_info({:deployment_completed, deployment_id}, socket) do
    deployment = Deployments.get_deployment!(deployment_id)

    if Enum.any?(deployment.events, &(&1.actor_id == socket.assigns.current_user.id)) do
      {:noreply, put_flash(socket, :info, "Site build completed successfully")}
    else
      {:noreply, socket}
    end
  end
end
