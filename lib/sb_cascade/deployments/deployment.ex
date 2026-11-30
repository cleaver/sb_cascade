defmodule SbCascade.Deployments.Deployment do
  use Ecto.Schema

  import Ecto.Changeset

  alias SbCascade.Deployments.DeploymentEvent

  schema "deployments" do
    field :status, :string, default: "pending"
    field :build_uuid, :string
    field :branch, :string
    field :error_summary, :string
    field :logs, :string
    field :requested_at, :utc_datetime_usec
    field :started_at, :utc_datetime_usec
    field :finished_at, :utc_datetime_usec
    field :last_synced_at, :utc_datetime_usec

    has_many :events, DeploymentEvent
    timestamps(type: :utc_datetime_usec)
  end

  def changeset(deployment, attrs) do
    deployment
    |> cast(attrs, [
      :status,
      :build_uuid,
      :branch,
      :error_summary,
      :logs,
      :requested_at,
      :started_at,
      :finished_at,
      :last_synced_at
    ])
    |> validate_required([:status, :requested_at])
  end
end
