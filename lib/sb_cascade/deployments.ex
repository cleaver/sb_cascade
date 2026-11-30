defmodule SbCascade.Deployments do
  @moduledoc "Records public-content changes and tracks Cloudflare deployments."

  import Ecto.Query, warn: false

  alias SbCascade.Deployments.Deployment
  alias SbCascade.Deployments.DeploymentCoordinator
  alias SbCascade.Deployments.DeploymentEvent
  alias SbCascade.Repo

  def record_event!(attrs) do
    %DeploymentEvent{}
    |> DeploymentEvent.changeset(attrs)
    |> Repo.insert!()

    Repo.update_all(
      DeploymentCoordinator,
      inc: [requested_revision: 1],
      set: [updated_at: DateTime.utc_now()]
    )
  end

  def request_event(attrs) do
    case Repo.transaction(fn -> record_event!(attrs) end) do
      {:ok, _event} = result ->
        notify_worker()
        result

      error ->
        error
    end
  end

  def notify_worker do
    if Process.whereis(SbCascade.Deployments.Worker) do
      GenServer.cast(SbCascade.Deployments.Worker, :dispatch)
    end
  end

  def list_deployments(limit \\ 30) do
    Deployment
    |> order_by(desc: :inserted_at)
    |> limit(^limit)
    |> preload(events: [:actor])
    |> Repo.all()
  end

  def get_deployment!(id) do
    Repo.get!(Deployment, id)
    |> Repo.preload(events: [:actor])
  end

  def latest_deployment do
    Deployment
    |> order_by(desc: :inserted_at)
    |> limit(1)
    |> Repo.one()
  end

  def request_manual_deployment(actor_id) do
    request_event(%{event_type: "manual", actor_id: actor_id})
  end
end
