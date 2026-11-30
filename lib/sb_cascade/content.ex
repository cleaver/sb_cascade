defmodule SbCascade.Content do
  @moduledoc """
  The Content context.
  """

  import Ecto.Query, warn: false
  import SbCascade.Helpers.Param

  alias Ecto.Changeset
  alias SbCascade.Content.Comic
  alias SbCascade.Content.ComicTag
  alias SbCascade.Content.File
  alias SbCascade.Content.Tag
  alias SbCascade.Deployments
  alias SbCascade.Helpers.File, as: FileHelper
  alias SbCascade.Helpers.Slug
  alias SbCascade.Repo

  @doc """
  Returns the list of comics.

  ## Examples

      iex> list_comics()
      [%Comic{}, ...]

  """
  def list_comics do
    Comic
    |> order_by([p], desc: p.post_date)
    |> where([p], p.published == true)
    |> Repo.all()
  end

  def list_comics(params) do
    params =
      params
      |> string_keys_to_atom_keys()
      |> set_admin_default_page_size()
      |> set_default_order(:post_date, :desc)

    Flop.validate_and_run(Comic, params, for: Comic)
  end

  @doc """
  Returns the list of comics with preloaded associations.
  """
  def list_comics_preloaded(%{"page" => _page} = params) do
    params =
      params
      |> string_keys_to_atom_keys()
      |> convert_page_numbers_to_integer()
      |> set_api_default_page_size()

    offset = (params.page - 1) * params.page_size
    limit = params.page_size

    Comic
    |> where([p], p.published == true)
    |> order_by([p], desc: p.post_date, asc: p.id)
    |> preload([:tags, :media])
    |> offset(^offset)
    |> limit(^limit)
    |> Repo.all()
  end

  def list_comics_preloaded(%{}) do
    list_comics_preloaded(%{"page" => 1})
  end

  @doc """
  Returns the list of comics with a specific column selected.
  """
  def list_comics_column(column) when is_binary(column),
    do: list_comics_column(String.to_existing_atom(column))

  def list_comics_column(column) do
    Comic
    |> select([c], field(c, ^column))
    |> where([c], c.published == true)
    |> order_by([c], desc: c.post_date)
    |> Repo.all()
  end

  @doc """
  Gets a single comic.

  Raises `Ecto.NoResultsError` if the Comic does not exist.

  ## Examples

      iex> get_comic!(123)
      %Comic{}

      iex> get_comic!(456)
      ** (Ecto.NoResultsError)

  """
  def get_comic!(id) do
    Comic
    |> Repo.get!(id)
    |> Repo.preload([:comic_tags])
  end

  def get_comic!(id, preload: preload) do
    Comic
    |> Repo.get!(id)
    |> Repo.preload(preload)
  end

  @doc """
  Gets a single comic by slug.
  """
  def get_comic_by_slug("_front") do
    Comic
    |> order_by([c], desc: c.post_date)
    |> limit(1)
    |> preload([:tags, :media])
    |> Repo.one()
  end

  def get_comic_by_slug(slug) do
    Comic
    |> where([c], c.slug == ^slug)
    |> Repo.one()
    |> Repo.preload([:tags, :media])
  end

  @doc """
  Generates a slug for a comic.
  """
  def generate_comic_slug(changeset) do
    title = Changeset.get_field(changeset, :title)
    slug = Slug.generate(title)
    Changeset.put_change(changeset, :slug, slug)
  end

  @doc """
  Counts the number of comics.
  """
  def count_comics do
    query = from c in Comic, select: count(c.id), where: c.published == true
    Repo.one!(query)
  end

  @doc """
  Creates a comic.

  ## Examples

      iex> create_comic(%{field: value})
      {:ok, %Comic{}}

      iex> create_comic(%{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def create_comic(attrs \\ %{}, opts \\ []) do
    actor_id = Keyword.get(opts, :actor_id)

    result = Repo.transaction(fn -> insert_comic_with_event(attrs, actor_id) end)

    case result do
      {:ok, comic} ->
        if comic.published, do: Deployments.notify_worker()
        {:ok, comic}

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  @doc """
  Updates a comic.

  ## Examples

      iex> update_comic(comic, %{field: new_value})
      {:ok, %Comic{}}

      iex> update_comic(comic, %{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def update_comic(%Comic{} = comic, attrs, opts \\ []) do
    actor_id = Keyword.get(opts, :actor_id)

    result = Repo.transaction(fn -> update_comic_with_event(comic, attrs, actor_id) end)

    case result do
      {:ok, updated_comic} ->
        if public_change?(comic, updated_comic), do: Deployments.notify_worker()
        {:ok, updated_comic}

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  defp public_change?(before, after_comic) do
    (before.published or after_comic.published) and before != after_comic
  end

  defp insert_comic_with_event(attrs, actor_id) do
    case Repo.insert(Comic.changeset(%Comic{}, attrs)) do
      {:ok, comic} ->
        if comic.published do
          Deployments.record_event!(%{
            comic_id: comic.id,
            comic_title: comic.title,
            actor_id: actor_id,
            event_type: "publish"
          })
        end

        comic

      {:error, changeset} ->
        Repo.rollback(changeset)
    end
  end

  defp update_comic_with_event(comic, attrs, actor_id) do
    case Repo.update(Comic.changeset(comic, attrs)) do
      {:ok, updated_comic} ->
        record_update_event(comic, updated_comic, actor_id)
        updated_comic

      {:error, changeset} ->
        Repo.rollback(changeset)
    end
  end

  defp record_update_event(comic, updated_comic, actor_id) do
    if public_change?(comic, updated_comic) do
      Deployments.record_event!(%{
        comic_id: updated_comic.id,
        comic_title: updated_comic.title,
        actor_id: actor_id,
        event_type: if(updated_comic.published, do: "publish", else: "unpublish")
      })
    end
  end

  @doc """
  Deletes a comic.

  ## Examples

      iex> delete_comic(comic)
      {:ok, %Comic{}}

      iex> delete_comic(comic)
      {:error, %Ecto.Changeset{}}

  """
  def delete_comic(%Comic{} = comic, opts \\ []) do
    actor_id = Keyword.get(opts, :actor_id)

    result =
      Repo.transaction(fn ->
        if comic.published do
          Deployments.record_event!(%{
            comic_id: comic.id,
            comic_title: comic.title,
            actor_id: actor_id,
            event_type: "delete"
          })
        end

        case Repo.delete(comic) do
          {:ok, deleted} -> deleted
          {:error, changeset} -> Repo.rollback(changeset)
        end
      end)

    case result do
      {:ok, deleted} ->
        if comic.published, do: Deployments.notify_worker()
        {:ok, deleted}

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for tracking comic changes.

  ## Examples

      iex> change_comic(comic)
      %Ecto.Changeset{data: %Comic{}}

  """
  def change_comic(%Comic{} = comic, attrs \\ %{}) do
    Comic.changeset(comic, attrs)
  end

  @doc """
  Returns the list of files.

  ## Examples

      iex> list_files()
      [%File{}, ...]

  """
  def list_files do
    Repo.all(File)
  end

  def list_files(params) do
    params =
      params
      |> string_keys_to_atom_keys()
      |> set_admin_default_page_size()
      |> set_default_order(:inserted_at, :desc)

    Flop.validate_and_run(File, params, for: File)
  end

  @doc """
  Gets a single file.

  Raises `Ecto.NoResultsError` if the File does not exist.

  ## Examples

      iex> get_file!(123)
      %File{}

      iex> get_file!(456)
      ** (Ecto.NoResultsError)

  """
  def get_file!(id), do: Repo.get!(File, id)

  @doc """
  Creates a file.

  ## Examples

      iex> create_file(%{field: value})
      {:ok, %File{}}

      iex> create_file(%{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def create_file(attrs \\ %{}) do
    %File{}
    |> File.changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Updates a file record and the filesystem.

  ## Examples

      iex> update_file(file, %{field: new_value})
      {:ok, %File{}}

      iex> update_file(file, %{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def update_file(%File{} = file, attrs) do
    new_file_url = attrs["url"]

    file
    |> File.changeset(attrs)
    |> Repo.update()
    |> case do
      {:ok, file} ->
        if file.url != new_file_url do
          FileHelper.delete_uploaded_file(new_file_url)
        end

        {:ok, file}

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  @doc """
  Deletes a file.

  ## Examples

      iex> delete_file(file)
      {:ok, %File{}}

      iex> delete_file(file)
      {:error, %Ecto.Changeset{}}

  """
  def delete_file(%File{} = file) do
    Repo.delete(file)
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for tracking file changes.

  ## Examples

      iex> change_file(file)
      %Ecto.Changeset{data: %File{}}

  """
  def change_file(%File{} = file, attrs \\ %{}) do
    File.changeset(file, attrs)
  end

  @doc """
  Returns the list of tags.

  ## Examples

      iex> list_tags()
      [%Tag{}, ...]

  """
  def list_tags do
    Repo.all(Tag)
  end

  def list_tags(params) do
    params =
      params
      |> string_keys_to_atom_keys()
      |> set_admin_default_page_size()
      |> set_default_order(:inserted_at, :desc)

    Flop.validate_and_run(Tag, params, for: Tag)
  end

  @doc """
  Returns the list of tags with preloaded associations.
  """
  def list_tags_preloaded do
    Tag
    |> order_by([t], desc: t.inserted_at)
    |> preload([:comics])
    |> Repo.all()
  end

  def list_tags_column(column) when is_binary(column),
    do: list_tags_column(String.to_existing_atom(column))

  def list_tags_column(column) do
    Tag
    |> select([t], field(t, ^column))
    |> order_by([t], desc: t.inserted_at)
    |> Repo.all()
  end

  @doc """
  Returns a list of tag options for select inputs.
  """
  def list_tag_options do
    Tag
    |> order_by([t], asc: t.name)
    |> Repo.all()
    |> Enum.map(&{&1.name, &1.id})
  end

  @doc """
  Gets a single tag.

  Raises `Ecto.NoResultsError` if the Tag does not exist.

  ## Examples

      iex> get_tag!(123)
      %Tag{}

      iex> get_tag!(456)
      ** (Ecto.NoResultsError)

  """
  def get_tag!(id), do: Repo.get!(Tag, id)

  @doc """
  Gets a single tag by slug with associated Comics.
  """
  def get_tag_by_slug(slug) do
    query =
      from t in Tag,
        left_join: ct in ComicTag,
        on: ct.tag_id == t.id,
        left_join: c in Comic,
        on: ct.comic_id == c.id and c.published == true,
        where: t.slug == ^slug,
        order_by: [desc: c.post_date],
        preload: [comics: c]

    Repo.one(query)
  end

  @doc """
  Generates a slug for a tag.
  """
  def generate_tag_slug(changeset) do
    name = Changeset.get_field(changeset, :name)
    slug = Slug.generate(name)
    Changeset.put_change(changeset, :slug, slug)
  end

  @doc """
  Creates a tag.

  ## Examples

      iex> create_tag(%{field: value})
      {:ok, %Tag{}}

      iex> create_tag(%{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def create_tag(attrs \\ %{}) do
    %Tag{}
    |> Tag.changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Updates a tag.

  ## Examples

      iex> update_tag(tag, %{field: new_value})
      {:ok, %Tag{}}

      iex> update_tag(tag, %{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def update_tag(%Tag{} = tag, attrs) do
    tag
    |> Tag.changeset(attrs)
    |> Repo.update()
  end

  @doc """
  Deletes a tag.

  ## Examples

      iex> delete_tag(tag)
      {:ok, %Tag{}}

      iex> delete_tag(tag)
      {:error, %Ecto.Changeset{}}

  """
  def delete_tag(%Tag{} = tag) do
    Repo.delete(tag)
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for tracking tag changes.

  ## Examples

      iex> change_tag(tag)
      %Ecto.Changeset{data: %Tag{}}

  """
  def change_tag(%Tag{} = tag, attrs \\ %{}) do
    Tag.changeset(tag, attrs)
  end

  alias SbCascade.Content.Page

  @doc """
  Returns the list of pages.

  ## Examples

      iex> list_pages()
      [%Page{}, ...]

  """
  def list_pages do
    Page
    |> order_by([p], desc: p.title)
    |> Repo.all()
  end

  def list_pages(params) do
    params =
      params
      |> string_keys_to_atom_keys()
      |> set_admin_default_page_size()
      |> set_default_order(:title, :asc)

    Flop.validate_and_run(Page, params, for: Page)
  end

  @doc """
  Gets a single page.

  Raises `Ecto.NoResultsError` if the Page does not exist.

  ## Examples

      iex> get_page!(123)
      %Page{}

      iex> get_page!(456)
      ** (Ecto.NoResultsError)

  """
  def get_page!(id) do
    Page
    |> Repo.get!(id)
    |> Repo.preload([:media])
  end

  @doc """
  Gets a single page by slug.
  """
  def get_page_by_slug(slug) do
    Page
    |> where([p], p.slug == ^slug)
    |> Repo.one()
    |> Repo.preload([:media])
  end

  @doc """
  Creates a page.

  ## Examples

      iex> create_page(%{field: value})
      {:ok, %Page{}}

      iex> create_page(%{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def create_page(attrs \\ %{}) do
    %Page{}
    |> Page.changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Updates a page.

  ## Examples

      iex> update_page(page, %{field: new_value})
      {:ok, %Page{}}

      iex> update_page(page, %{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def update_page(%Page{} = page, attrs) do
    page
    |> Page.changeset(attrs)
    |> Repo.update()
  end

  @doc """
  Deletes a page.

  ## Examples

      iex> delete_page(page)
      {:ok, %Page{}}

      iex> delete_page(page)
      {:error, %Ecto.Changeset{}}

  """
  def delete_page(%Page{} = page) do
    Repo.delete(page)
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for tracking page changes.

  ## Examples

      iex> change_page(page)
      %Ecto.Changeset{data: %Page{}}

  """
  def change_page(%Page{} = page, attrs \\ %{}) do
    Page.changeset(page, attrs)
  end
end
