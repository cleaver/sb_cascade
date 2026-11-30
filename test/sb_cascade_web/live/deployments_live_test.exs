defmodule SbCascadeWeb.DeploymentsLiveTest do
  use SbCascadeWeb.ConnCase

  import Phoenix.LiveViewTest
  import SbCascade.AccountsFixtures
  import Ecto.Query

  alias SbCascade.Deployments.Deployment
  alias SbCascade.Deployments.DeploymentEvent
  alias SbCascade.Repo

  test "manual publish records a request and confirms it", %{conn: conn} do
    user = user_fixture()

    {:ok, view, html} =
      conn
      |> log_in_user(user)
      |> live(~p"/deployments")

    assert html =~ "Site deployments"
    assert html =~ "not configured"

    view
    |> element("button[phx-click=publish-site]")
    |> render_click()

    assert render(view) =~ "Site build requested"

    event = Repo.one!(from event in DeploymentEvent, order_by: [desc: event.id], limit: 1)
    assert event.event_type == "manual"
    assert event.actor_id == user.id
  end

  test "shows stored Cloudflare build output", %{conn: conn} do
    user = user_fixture()

    deployment =
      %Deployment{}
      |> Deployment.changeset(%{
        status: "failed",
        build_uuid: "build-123",
        error_summary: "Build command failed",
        logs: "npm run build\nBuild failed",
        requested_at: DateTime.utc_now()
      })
      |> Repo.insert!()

    %DeploymentEvent{}
    |> DeploymentEvent.changeset(%{
      deployment_id: deployment.id,
      actor_id: user.id,
      event_type: "publish",
      comic_title: "Comic One"
    })
    |> Repo.insert!()

    {:ok, view, html} =
      conn
      |> log_in_user(user)
      |> live(~p"/deployments")

    assert html =~ "Build ##{deployment.id}"
    assert html =~ "Build command failed"
    assert html =~ "npm run build"
    assert html =~ "Comic One"
    assert html =~ "Retry build"

    view
    |> element("button[phx-click=retry]")
    |> render_click()

    assert render(view) =~ "A new build was requested"
    assert Repo.get_by!(DeploymentEvent, event_type: "retry", actor_id: user.id)
  end
end
