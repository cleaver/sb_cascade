defmodule SbCascade.Deployments.WorkerTest do
  use SbCascade.DataCase

  alias SbCascade.Deployments
  alias SbCascade.Deployments.Deployment
  alias SbCascade.Deployments.DeploymentCoordinator
  alias SbCascade.Deployments.DeploymentEvent
  alias SbCascade.Deployments.Worker

  setup do
    previous_client = Application.get_env(:sb_cascade, :cloudflare_client)

    owner = self()

    {:ok, fake_state} =
      Agent.start_link(fn -> %{owner: owner, sequence: 0, status: "building"} end)

    Application.put_env(:sb_cascade, :fake_cloudflare_state, fake_state)

    on_exit(fn ->
      Application.delete_env(:sb_cascade, :fake_cloudflare_state)
      restore_env(:cloudflare_client, previous_client)
    end)

    worker_name = String.to_atom("deployment_worker_#{System.unique_integer([:positive])}")

    start_supervised!(
      {Worker,
       name: worker_name,
       client: SbCascade.Deployments.FakeClient,
       deploy_hook: "https://example.test/hook",
       poll_interval: 3_600_000}
    )

    %{worker: worker_name, fake_state: fake_state}
  end

  test "coalesces events during a build into one follow-up", %{
    worker: worker,
    fake_state: fake_state
  } do
    request_event("publish")
    assert :ok = Worker.sync_now(worker)
    assert_receive {:build_triggered, "fake-build-1"}

    request_event("publish")
    request_event("delete")
    assert :ok = Worker.sync_now(worker)
    refute_receive {:build_triggered, _uuid}, 50

    Agent.update(fake_state, &%{&1 | status: "deployed"})
    assert :ok = Worker.sync_now(worker)
    assert_receive {:build_triggered, "fake-build-2"}

    assert Repo.aggregate(Deployment, :count) == 2
    assert Repo.aggregate(DeploymentEvent, :count) == 3

    [latest, first] = Deployments.list_deployments(2)
    assert latest.status == "queued"
    assert latest.events |> Enum.map(& &1.event_type) == ["publish", "delete"]
    assert first.status == "deployed"
    assert first.logs == "Build started\nBuild completed"
  end

  test "does not retry a failed batch until a new event is requested", %{
    worker: worker,
    fake_state: fake_state
  } do
    request_event("publish")
    assert :ok = Worker.sync_now(worker)
    assert_receive {:build_triggered, "fake-build-1"}

    request_event("publish")
    Agent.update(fake_state, &%{&1 | status: "failed"})
    assert :ok = Worker.sync_now(worker)
    refute_receive {:build_triggered, _uuid}, 50

    assert %DeploymentCoordinator{
             active_deployment_id: nil,
             requested_revision: 2,
             processed_revision: 2
           } = Repo.get!(DeploymentCoordinator, 1)

    request_event("manual")
    assert :ok = Worker.sync_now(worker)
    assert_receive {:build_triggered, "fake-build-2"}
  end

  test "an ambiguous hook response blocks duplicates until an operator forces a retry", %{
    worker: worker,
    fake_state: fake_state
  } do
    Agent.update(fake_state, &Map.put(&1, :trigger_result, :unknown))
    request_event("publish")
    assert :ok = Worker.sync_now(worker)
    assert_receive {:build_trigger_ambiguous, "fake-build-1"}

    unknown = Repo.get_by!(Deployment, status: "unknown")
    request_event("publish")
    assert :ok = Worker.sync_now(worker)
    refute_receive {:build_triggered, _uuid}, 50

    Agent.update(fake_state, &Map.put(&1, :trigger_result, :ok))
    assert {:ok, _event} = Deployments.request_retry(nil, unknown.id)
    assert :ok = Worker.sync_now(worker)
    assert_receive {:build_triggered, "fake-build-2"}
  end

  defp request_event(event_type) do
    Deployments.record_event!(%{event_type: event_type, comic_title: "test comic"})
  end

  defp restore_env(key, nil), do: Application.delete_env(:sb_cascade, key)
  defp restore_env(key, value), do: Application.put_env(:sb_cascade, key, value)
end
