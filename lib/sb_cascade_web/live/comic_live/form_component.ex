defmodule SbCascadeWeb.ComicLive.FormComponent do
  alias SbCascade.Content.ComicTag
  use SbCascadeWeb, :live_component

  require Logger

  alias SbCascade.Content
  alias SbCascadeWeb.Components.MediaBrowser

  @impl true
  def update(%{comic: comic} = assigns, socket) do
    changeset = Content.change_comic(comic)

    socket =
      socket
      |> assign(assigns)
      |> assign_form(changeset)
      |> assign_media(comic)
      |> assign_tags()
      |> assign(show_media_browser: false)

    {:ok, socket}
  end

  defp assign_form(socket, %Ecto.Changeset{} = changeset) do
    if Ecto.Changeset.get_field(changeset, :comic_tags) == [] do
      comic_tag = %ComicTag{}
      changeset = Ecto.Changeset.put_change(changeset, :comic_tags, [comic_tag])
      assign(socket, :form, to_form(changeset))
    else
      assign(socket, :form, to_form(changeset))
    end
  end

  defp assign_media(socket, %{media_id: media_id}) when is_number(media_id) do
    media_image = Content.get_file!(media_id)
    assign(socket, media_image: media_image)
  end

  defp assign_media(socket, _params) do
    assign(socket, media_image: %Content.File{})
  end

  defp assign_tags(socket) do
    tags = Content.list_tag_options()
    assign(socket, tags: tags)
  end

  @impl true
  def handle_event("show-media-browser", _params, socket) do
    {:noreply, assign(socket, show_media_browser: true)}
  end

  def handle_event("hide-media-browser", _params, socket) do
    {:noreply, assign(socket, show_media_browser: false)}
  end

  def handle_event("select-media", %{"media_id" => media_id}, socket) do
    media_image = Content.get_file!(media_id)

    socket =
      socket
      |> assign(media_image: media_image)
      |> assign(show_media_browser: false)

    {:noreply, socket}
  end

  def handle_event("validate", %{"comic" => comic_params}, socket) do
    comic_form =
      socket.assigns.comic
      |> Content.change_comic(comic_params)
      |> maybe_generate_slug(socket.assigns.action, comic_params)
      |> Map.put(:action, :validate)
      |> to_form()

    {:noreply, assign(socket, :form, comic_form)}
  end

  def handle_event("save", %{"comic" => comic_params}, socket) do
    save_comic(socket, socket.assigns.action, comic_params)
  end

  defp maybe_generate_slug(changeset, action, params) do
    if action == :new and Map.has_key?(params, "_unused_slug") do
      Content.generate_comic_slug(changeset)
    else
      changeset
    end
  end

  defp save_comic(socket, :edit, comic_params) do
    comic_params = set_media_id(socket, comic_params)

    case Content.update_comic(socket.assigns.comic, comic_params,
           actor_id: socket.assigns.actor_id
         ) do
      {:ok, comic} ->
        notify_parent({:saved, comic})

        message =
          if site_build_requested?(socket.assigns.comic, comic) do
            "Comic updated successfully; site build requested"
          else
            "Comic updated successfully"
          end

        {:noreply,
         socket
         |> put_flash(:info, message)
         |> push_patch(to: socket.assigns.patch)}

      {:error, %Ecto.Changeset{} = changeset} ->
        Logger.error("Failed to update comic: #{inspect(changeset)}")
        {:noreply, assign(socket, form: to_form(changeset))}
    end
  end

  defp save_comic(socket, :new, comic_params) do
    comic_params = set_media_id(socket, comic_params)

    case Content.create_comic(comic_params, actor_id: socket.assigns.actor_id) do
      {:ok, comic} ->
        notify_parent({:saved, comic})

        message =
          if comic.published do
            "Comic created successfully; site build requested"
          else
            "Comic created successfully"
          end

        {:noreply,
         socket
         |> put_flash(:info, message)
         |> push_patch(to: socket.assigns.patch)}

      {:error, %Ecto.Changeset{} = changeset} ->
        Logger.error("Failed to create comic: #{inspect(changeset)}")
        {:noreply, assign(socket, form: to_form(changeset))}
    end
  end

  defp set_media_id(socket, params) do
    Map.put(params, "media_id", socket.assigns.media_image.id)
  end

  defp site_build_requested?(before, after_comic) do
    (before.published or after_comic.published) and before != after_comic
  end

  defp notify_parent(msg), do: send(self(), {__MODULE__, msg})
end
