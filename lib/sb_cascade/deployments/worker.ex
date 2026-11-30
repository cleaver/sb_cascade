defmodule SbCascade.Deployments.Worker do
  @moduledoc "Serializes Cloudflare builds and coalesces events while one is active."

  use GenServer

  import Ecto.Query, warn: false

  alias SbCascade.Deployments.Deployment
  alias SbCascade.Deployments.DeploymentCoordinator
  alias SbCascade.Deployments.DeploymentEvent
  alias SbCascade.Repo

  @name __MODULE__
  @poll_interval 15_000
  @active_statuses ~w(submitting queued initializing building unknown)

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, @name))
  end

  def sync_now(server \\ @name), do: GenServer.call(server, :sync_now)

  def refresh(server \\ @name), do: GenServer.cast(server, :refresh)

  @impl true
  def handle_call(:sync_now, _from, state) do
    poll_active(state)
    dispatch(state)
    {:reply, :ok, state}
  end

  @impl true
  def init(opts) do
    interval = Keyword.get(opts, :poll_interval, @poll_interval)
    Process.send_after(self(), :poll, interval)

    {:ok,
     %{
       client:
         Keyword.get(
           opts,
           :client,
           Application.get_env(:sb_cascade, :cloudflare_client, SbCascade.CloudflareBuilds)
         ),
       poll_interval: interval
     }}
  end

  @impl true
  def handle_cast(:dispatch, state) do
    dispatch(state)
    {:noreply, state}
  end

  @impl true
  def handle_cast(:refresh, state) do
    poll_active(state)
    {:noreply, state}
  end

  @impl true
  def handle_info(:poll, state) do
    poll_active(state)
    dispatch(state)
    schedule_poll(state.poll_interval)
    {:noreply, state}
  end

  defp dispatch(state) do
    client = state.client

    with hook when is_binary(hook) and hook != "" <- deployment_config()[:deploy_hook],
         {:ok, deployment} when not is_nil(deployment) <- claim_pending() do
      case client.trigger(hook) do
        {:ok, %{build_uuid: uuid, branch: branch}} ->
          update_deployment(deployment.id, %{
            status: "queued",
            build_uuid: uuid,
            branch: branch,
            started_at: DateTime.utc_now()
          })

        {:error, reason} ->
          mark_failed(deployment.id, reason)

        {:unknown, reason} ->
          mark_unknown(deployment.id, reason)
      end
    else
      _ -> :ok
    end
  end

  defp claim_pending do
    Repo.transaction(fn ->
      coordinator =
        Repo.one!(from(c in DeploymentCoordinator, where: c.id == 1, lock: "FOR UPDATE"))

      active = get_active_deployment(coordinator)

      if (not is_nil(active) and active.status in @active_statuses) or
           coordinator.requested_revision <= coordinator.processed_revision do
        nil
      else
        start_pending_batch(coordinator, active)
      end
    end)
  end

  defp get_active_deployment(%{active_deployment_id: nil}), do: nil
  defp get_active_deployment(%{active_deployment_id: id}), do: Repo.get(Deployment, id)

  defp start_pending_batch(coordinator, active) do
    pending =
      DeploymentEvent
      |> where([event], is_nil(event.deployment_id))
      |> order_by(asc: :inserted_at)
      |> Repo.all()

    case pending do
      [] ->
        if active do
          Repo.update!(DeploymentCoordinator.changeset(coordinator, %{active_deployment_id: nil}))
        end

        nil

      events ->
        create_pending_deployment(coordinator, events)
    end
  end

  defp create_pending_deployment(coordinator, events) do
    deployment =
      %Deployment{}
      |> Deployment.changeset(%{status: "submitting", requested_at: DateTime.utc_now()})
      |> Repo.insert!()

    Repo.update_all(
      from(event in DeploymentEvent, where: event.id in ^Enum.map(events, & &1.id)),
      set: [deployment_id: deployment.id]
    )

    Repo.update!(
      DeploymentCoordinator.changeset(coordinator, %{
        active_deployment_id: deployment.id,
        processed_revision: coordinator.requested_revision
      })
    )

    deployment
  end

  defp poll_active(state) do
    case active_deployment() do
      %Deployment{build_uuid: uuid} = deployment when is_binary(uuid) ->
        refresh_deployment(state, deployment)

      %Deployment{status: "submitting"} = deployment ->
        # A restart between sending the hook and saving its UUID is ambiguous.
        # Leave it visible for an operator to reconcile instead of risking a duplicate.
        if DateTime.diff(DateTime.utc_now(), deployment.updated_at, :second) > 60 do
          deployment =
            update_deployment(deployment.id, %{
              status: "unknown",
              error_summary:
                "The Deploy Hook response was lost; check Cloudflare before retrying",
              finished_at: DateTime.utc_now()
            })

          hold_unknown_deployment(deployment.id)
          broadcast_failure(deployment)
        end

      _ ->
        :ok
    end
  end

  defp refresh_deployment(state, deployment) do
    config = cloudflare_config()
    client = state.client

    case client.build_status(deployment.build_uuid, config) do
      {:ok, remote} ->
        deployment = update_deployment(deployment.id, status_attrs(remote))
        refresh_logs(client, deployment, config)
        finish_if_terminal(deployment)

      {:error, reason} ->
        update_deployment(deployment.id, %{
          error_summary: reason,
          last_synced_at: DateTime.utc_now()
        })
    end
  end

  defp status_attrs(remote) do
    attrs = %{status: remote.status, branch: remote.branch, last_synced_at: DateTime.utc_now()}

    if remote.status in ["deployed", "failed"] do
      Map.put(attrs, :finished_at, DateTime.utc_now())
    else
      attrs
    end
  end

  defp refresh_logs(client, deployment, config) do
    case client.build_logs(deployment.build_uuid, config) do
      {:ok, logs} -> update_deployment(deployment.id, %{logs: logs})
      _ -> :ok
    end
  end

  defp finish_if_terminal(%Deployment{status: "deployed"} = deployment),
    do: finish_successfully(deployment)

  defp finish_if_terminal(%Deployment{status: "failed"} = deployment) do
    clear_active(deployment.id, hold_pending: true)
    broadcast_failure(deployment)
  end

  defp finish_if_terminal(_deployment), do: :ok

  defp finish_successfully(deployment) do
    clear_active(deployment.id)

    Phoenix.PubSub.broadcast(
      SbCascade.PubSub,
      "deployments",
      {:deployment_completed, deployment.id}
    )
  end

  defp cloudflare_config do
    %{
      api_token: deployment_config()[:api_token] || "",
      account_id: deployment_config()[:account_id] || "",
      worker_tag: deployment_config()[:worker_tag] || "",
      deploy_hook: deployment_config()[:deploy_hook] || ""
    }
  end

  defp deployment_config, do: Application.get_env(:sb_cascade, :deployments, [])

  defp active_deployment do
    case Repo.get(DeploymentCoordinator, 1) do
      %{active_deployment_id: id} when not is_nil(id) -> Repo.get(Deployment, id)
      _ -> nil
    end
  end

  defp mark_failed(deployment_id, reason) do
    deployment =
      update_deployment(deployment_id, %{
        status: "failed",
        error_summary: reason,
        finished_at: DateTime.utc_now()
      })

    clear_active(deployment_id, hold_pending: true)
    broadcast_failure(deployment)
  end

  defp mark_unknown(deployment_id, reason) do
    deployment =
      update_deployment(deployment_id, %{
        status: "unknown",
        error_summary: reason,
        finished_at: DateTime.utc_now()
      })

    hold_unknown_deployment(deployment_id)
    broadcast_failure(deployment)
  end

  defp clear_active(deployment_id, opts \\ []) do
    Repo.transaction(fn ->
      coordinator =
        Repo.one!(from(c in DeploymentCoordinator, where: c.id == 1, lock: "FOR UPDATE"))

      if coordinator.active_deployment_id == deployment_id do
        attrs =
          %{active_deployment_id: nil}
          |> maybe_hold_pending(coordinator, opts)

        Repo.update!(DeploymentCoordinator.changeset(coordinator, attrs))
      end
    end)

    SbCascade.Deployments.notify_worker()
  end

  defp hold_unknown_deployment(deployment_id) do
    Repo.transaction(fn ->
      coordinator =
        Repo.one!(from(c in DeploymentCoordinator, where: c.id == 1, lock: "FOR UPDATE"))

      if coordinator.active_deployment_id == deployment_id do
        Repo.update!(
          DeploymentCoordinator.changeset(coordinator, %{
            processed_revision: coordinator.requested_revision
          })
        )
      end
    end)
  end

  defp maybe_hold_pending(attrs, coordinator, opts) do
    if Keyword.get(opts, :hold_pending, false) do
      Map.put(attrs, :processed_revision, coordinator.requested_revision)
    else
      attrs
    end
  end

  defp update_deployment(id, attrs) do
    deployment = Repo.get!(Deployment, id)
    deployment |> Deployment.changeset(attrs) |> Repo.update!()
  end

  defp broadcast_failure(deployment) do
    Phoenix.PubSub.broadcast(SbCascade.PubSub, "deployments", {:deployment_failed, deployment.id})
  end

  defp schedule_poll(interval), do: Process.send_after(self(), :poll, interval)
end
