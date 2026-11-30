defmodule SbCascade.Deployments.DeploymentCoordinator do
  use Ecto.Schema

  import Ecto.Changeset

  alias SbCascade.Deployments.Deployment

  @primary_key {:id, :id, autogenerate: false}
  schema "deployment_coordinator" do
    field :requested_revision, :integer, default: 0
    field :processed_revision, :integer, default: 0
    belongs_to :active_deployment, Deployment
    timestamps(type: :utc_datetime_usec)
  end

  def changeset(coordinator, attrs) do
    cast(coordinator, attrs, [:requested_revision, :processed_revision, :active_deployment_id])
  end
end
