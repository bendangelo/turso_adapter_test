# frozen_string_literal: true

require "test_helper"

# Formalizes a known concurrency bug in the activerecord-turso adapter: the
# adapter's underlying native connection is not safely shared across threads
# and fails under concurrent pool checkouts. The bug is documented in
# database_lock_contention_test.rb, which treats the resulting errors as
# acceptable. This test asserts the CORRECT behavior (each pool checkout gets a
# distinct native connection, and concurrent checkouts raise no errors) and is
# skipped when running against the turso adapter until the gem is fixed.
class ConnectionPoolRegressionTest < ActiveSupport::TestCase
  # Disable transactional fixtures and fixture loading. We need real concurrent
  # connections to hit the database rather than shared fixtures.
  self.use_transactional_tests = false
  self.fixture_paths = []
  self.fixture_table_names = []

  THREADS = (ENV["REGRESSION_THREADS"] || 3).to_i
  CREATES_PER_THREAD = (ENV["REGRESSION_CREATES_PER_THREAD"] || 3).to_i

  setup do
    @adapter = ActiveRecord::Base.connection_db_config.adapter
  end

  test "each pool checkout gets a distinct raw connection" do
    skip "Known bug: Turso adapter shares native connection across threads. To be fixed in activerecord-turso gem." if @adapter == "turso"

    barrier = Concurrent::CyclicBarrier.new(THREADS)
    ids = Concurrent::Array.new
    errors = Concurrent::Array.new

    threads = Array.new(THREADS) do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do |conn|
          conn.execute("SELECT 1")
          # Wait until all threads have checked out a connection before
          # recording and releasing, maximizing simultaneity.
          barrier.wait
          ids << conn.raw_connection.object_id
        end
      rescue StandardError => e
        errors << e
      end
    end

    threads.each(&:join)

    assert errors.empty?, "Unexpected errors during concurrent checkouts: #{errors.map(&:class).uniq.join(", ")}"
    assert_equal ids.size, ids.uniq.size,
                 "Expected #{THREADS} distinct raw connections, got #{ids.uniq.size}. Raw connection was shared across threads."
  end

  test "concurrent checkouts do not raise connection errors" do
    skip "Known bug: Turso adapter shares native connection across threads. To be fixed in activerecord-turso gem." if @adapter == "turso"

    barrier = Concurrent::CyclicBarrier.new(THREADS)
    errors = Concurrent::Array.new
    created = Concurrent::AtomicFixnum.new(0)

    threads = Array.new(THREADS) do |thread_index|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do |_conn|
          CREATES_PER_THREAD.times do |i|
            User.create!(
              name: "Worker #{thread_index}-#{i}",
              email: "worker-#{SecureRandom.hex(4)}@example.com",
              age: 30,
              active: true
            )
            created.increment
            barrier.wait
          end
        end
      rescue StandardError => e
        errors << e
      end
    end

    threads.each(&:join)

    assert errors.empty?, "Concurrent checkouts raised errors: #{errors.map(&:class).uniq.join(", ")}"
    assert_equal THREADS * CREATES_PER_THREAD, created.value,
                 "Expected #{THREADS * CREATES_PER_THREAD} creates to succeed, got #{created.value}"
  end
end
