defmodule SbCascade.Deployments.FakeClient do
  @moduledoc false

  def trigger(_hook) do
    state_pid = Application.fetch_env!(:sb_cascade, :fake_cloudflare_state)

    {uuid, owner} =
      Agent.get_and_update(state_pid, fn state ->
        next = state.sequence + 1
        uuid = "fake-build-#{next}"
        {{uuid, state.owner}, %{state | sequence: next}}
      end)

    send(owner, {:build_triggered, uuid})
    {:ok, %{build_uuid: uuid, branch: "main"}}
  end

  def build_status(uuid, _config) do
    state_pid = Application.fetch_env!(:sb_cascade, :fake_cloudflare_state)
    status = Agent.get(state_pid, & &1.status)
    {:ok, %{status: status, branch: "main", uuid: uuid}}
  end

  def build_logs(_uuid, _config), do: {:ok, "Build started\nBuild completed"}
end
