# frozen_string_literal: true

require "test_helper"
require "active_record/tasks/database_tasks"
require "tmpdir"

# Exercises the full Rails database task chain (db:* rake tasks and
# ActiveRecord::Migrator) end-to-end through the adapter, validating real-world
# usage in a real Rails app.
#
# Unlike the gem's own test_rails_database_tasks.rb (which tests
# TursoDatabaseTasks in isolation), these tests run the actual migration,
# rollback, structure dump/load and prepare code paths against the configured
# adapter.
#
# NOTE: These tests mutate schema state. They are deliberately self-healing and
# non-destructive to the shared test database:
#   * The rollback/migrate round-trip and structure load run against a throwaway
#     database file, so the shared `storage/test.sqlite3` is never touched.
#   * The migrate-status, structure-dump and prepare tests only read or
#     idempotently reconcile the shared database.
class RailsTaskIntegrationTest < ActiveSupport::TestCase
  # These tests manage schema state directly and don't use fixtures/transactions.
  self.use_transactional_tests = false
  self.fixture_paths = []
  self.fixture_table_names = []

  # These tests switch the global ActiveRecord::Base connection and run DDL, so
  # they must not run in parallel worker processes (which would race on the
  # shared test database and the throwaway connection state).
  self.parallelize(workers: 1)

  setup do
    @adapter = ActiveRecord::Base.connection_db_config.adapter
    # Capture the shared test database config once. Tests that switch to a
    # throwaway DB restore to this exact config, so the shared test database is
    # always the target for the read-only / idempotent tests.
    @shared_config = ActiveRecord::Base.connection_db_config
    # Ensure a fresh connection to the shared test database for each test, so no
    # stale pooled connection to a deleted throwaway DB leaks across tests.
    ActiveRecord::Base.connection_pool.disconnect!
  end

  def migration_context
    ActiveRecord::MigrationContext.new(ActiveRecord::Migrator.migrations_paths)
  end

  # Reconnect to the shared test database, dropping any stale pooled connection.
  def reconnect_to_shared_db
    ActiveRecord::Base.establish_connection(@shared_config)
    ActiveRecord::Base.connection_pool.disconnect!
    ActiveRecord::Base.connection
  end

  # Runs a block against a throwaway database file created from the current
  # adapter config, then always re-establishes the shared connection.
  def with_throwaway_db
    Dir.mktmpdir do |dir|
      tmp_db = File.join(dir, "throwaway.sqlite3")
      tmp_config = ActiveRecord::DatabaseConfigurations::HashConfig.new(
        "test", "primary",
        @shared_config.configuration_hash.merge(database: tmp_db)
      )

      ActiveRecord::Base.establish_connection(tmp_config)
      yield tmp_db
    ensure
      reconnect_to_shared_db
    end
  end

  test "db:migrate status shows all migrations applied" do
    # Precondition: the shared test database is expected to be fully migrated
    # (the test environment runs db:prepare before the suite). This test reads
    # that state and asserts every migration file is recorded as applied.
    conn = reconnect_to_shared_db
    assert conn.table_exists?(:users)
    assert conn.table_exists?(:posts)

    # All migration files must be recorded as applied in schema_migrations.
    applied_versions = conn.select_values("SELECT version FROM schema_migrations").map(&:to_i)
    migration_versions = migration_context.migrations.map(&:version)

    assert_equal migration_versions.sort, applied_versions.sort,
                 "expected every migration file to be recorded as applied"
    assert_operator ActiveRecord::Migrator.current_version, :>, 0,
                    "expected at least one migration to be applied"
  end

  test "db:rollback and re-migrate round-trip" do
    with_throwaway_db do
      context = migration_context
      context.migrate

      original = context.current_version
      refute_equal 0, original, "expected migrations to apply on the throwaway database"

      context.rollback(1)
      rolled_back = context.current_version
      assert_operator rolled_back, :<, original

      context.migrate
      assert_equal original, context.current_version
      assert ActiveRecord::Base.connection.column_exists?(:users, :lock_test_counter)
    end
  end

  test "db:structure:dump produces a valid structure file" do
    reconnect_to_shared_db
    Dir.mktmpdir do |dir|
      filename = File.join(dir, "structure.sql")

      ActiveRecord::Tasks::DatabaseTasks.structure_dump(ActiveRecord::Base.connection_db_config, filename)

      sql = File.read(filename)
      assert_match(/CREATE TABLE.*"users"/, sql)
      assert_match(/CREATE TABLE.*"posts"/, sql)

      # Only the turso structure dump filters internal tables. The sqlite3 CLI
      # dump reflects whatever tables exist, and the test DB was seeded by turso
      # (so it contains internal sequence tables). Only assert for turso.
      refute_match(/__turso_internal_/, sql) if @adapter == "turso"
    end
  end

  test "db:structure:load round-trips into a fresh database" do
    reconnect_to_shared_db
    Dir.mktmpdir do |dir|
      dump_file = File.join(dir, "structure.sql")

      ActiveRecord::Tasks::DatabaseTasks.structure_dump(ActiveRecord::Base.connection_db_config, dump_file)

      # Load into a throwaway DB so the shared test DB is not corrupted.
      with_throwaway_db do
        ActiveRecord::Tasks::DatabaseTasks.structure_load(ActiveRecord::Base.connection_db_config, dump_file)
        tables = ActiveRecord::Base.connection.tables
        assert_includes tables, "users"
        assert_includes tables, "posts"
      end
    end
  end

  test "db:prepare is idempotent" do
    # NOTE: this is the one test that writes to the shared test database. It is
    # intentionally idempotent (prepare_all only applies missing migrations), so
    # it is safe to run against storage/test.sqlite3. The other tests confine
    # their writes to throwaway databases.
    reconnect_to_shared_db
    ActiveRecord::Tasks::DatabaseTasks.prepare_all
    assert ActiveRecord::Base.connection.table_exists?(:users)
    assert ActiveRecord::Base.connection.table_exists?(:posts)

    # Running prepare again must not raise and must not change the schema version.
    version_before = migration_context.current_version
    ActiveRecord::Tasks::DatabaseTasks.prepare_all
    assert_equal version_before, migration_context.current_version
  end
end
