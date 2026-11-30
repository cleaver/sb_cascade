defmodule SbCascade.Deployments do
  @moduledoc "Records public-content changes and tracks Cloudflare deployments."

  import Ecto.Query, warn: false

  alias SbCascade.Deployments.Deployment
  alias SbCascade.Deployments.DeploymentCoordinator
  alias SbCascade.Deployments.DeploymentEvent
  alias SbCascade.Repo

  def record_event!(attrs) do
    event =
      %DeploymentEvent{}
      |> DeploymentEvent.changeset(attrs)
      |> Repo.insert!()

    Repo.update_all(
      DeploymentCoordinator,
      inc: [requested_revision: 1],
      set: [updated_at: DateTime.utc_now()]
    )

    event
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

  def pending_event_count do
    DeploymentEvent
    |> where([event], is_nil(event.deployment_id))
    |> Repo.aggregate(:count)
  end

  def request_manual_deployment(actor_id) do
    request_event(%{event_type: "manual", actor_id: actor_id})
  end

  def request_retry(actor_id, deployment_id) do
    result =
      Repo.transaction(fn ->
        coordinator =
          Repo.one!(from(c in DeploymentCoordinator, where: c.id == 1, lock: "FOR UPDATE"))

        deployment = Repo.get(Deployment, deployment_id)

        if is_nil(deployment) or deployment.status not in ["failed", "unknown"] do
          Repo.rollback(:deployment_not_retryable)
        end

        if coordinator.active_deployment_id == deployment.id and
             deployment.status == "unknown" do
          Repo.update!(DeploymentCoordinator.changeset(coordinator, %{active_deployment_id: nil}))
        end

        record_event!(%{
          event_type: "retry",
          actor_id: actor_id,
          comic_title: "Retry deployment #{deployment_id}"
        })
      end)

    case result do
      {:ok, _event} = success ->
        notify_worker()
        success

      error ->
        error
    end
  end
end
