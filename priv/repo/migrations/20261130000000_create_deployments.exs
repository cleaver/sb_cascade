defmodule SbCascade.Repo.Migrations.CreateDeployments do
  use Ecto.Migration

  def change do
    create table(:deployments) do
      add :status, :string, null: false, default: "pending"
      add :build_uuid, :string
      add :branch, :string
      add :error_summary, :text
      add :logs, :text
      add :requested_at, :utc_datetime_usec, null: false
      add :started_at, :utc_datetime_usec
      add :finished_at, :utc_datetime_usec
      add :last_synced_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create index(:deployments, [:status])
    create unique_index(:deployments, [:build_uuid], where: "build_uuid IS NOT NULL")

    create table(:deployment_events) do
      add :deployment_id, references(:deployments, on_delete: :nilify_all)
      add :comic_id, references(:comics, on_delete: :nilify_all)
      add :actor_id, references(:users, on_delete: :nilify_all)
      add :comic_title, :string
      add :event_type, :string, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:deployment_events, [:deployment_id])
    create index(:deployment_events, [:inserted_at])

    create table(:deployment_coordinator, primary_key: false) do
      add :id, :bigint, primary_key: true
      add :requested_revision, :bigint, null: false, default: 0
      add :processed_revision, :bigint, null: false, default: 0
      add :active_deployment_id, references(:deployments, on_delete: :nilify_all)
      timestamps(type: :utc_datetime_usec)
    end

    create constraint(:deployment_coordinator, :deployment_coordinator_singleton, check: "id = 1")

    execute "INSERT INTO deployment_coordinator (id, requested_revision, processed_revision, inserted_at, updated_at) VALUES (1, 0, 0, NOW(), NOW())",
            "DELETE FROM deployment_coordinator WHERE id = 1"
  end
end
