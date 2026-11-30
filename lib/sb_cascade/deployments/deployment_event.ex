defmodule SbCascade.Deployments.DeploymentEvent do
  use Ecto.Schema

  import Ecto.Changeset

  alias SbCascade.Accounts.User
  alias SbCascade.Content.Comic
  alias SbCascade.Deployments.Deployment

  schema "deployment_events" do
    field :comic_title, :string
    field :event_type, :string

    belongs_to :deployment, Deployment
    belongs_to :comic, Comic
    belongs_to :actor, User

    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  def changeset(event, attrs) do
    event
    |> cast(attrs, [:deployment_id, :comic_id, :actor_id, :comic_title, :event_type])
    |> validate_required([:event_type])
  end
end
