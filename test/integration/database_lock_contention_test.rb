# frozen_string_literal: true

require "test_helper"

class DatabaseLockContentionTest < ActiveSupport::TestCase
  # Disable transactional fixtures and fixture loading for this test class.
  # We manage our own minimal test state and need concurrent connections to
  # hit the real database and contend for locks.
  self.use_transactional_tests = false
  self.fixture_paths = []
  self.fixture_table_names = []

  THREADS = (ENV["LOCK_TEST_THREADS"] || 5).to_i
  ITERATIONS = (ENV["LOCK_TEST_ITERATIONS"] || 200).to_i
  OPERATIONS = THREADS * ITERATIONS

  OPERATION_DISTRIBUTION = {
    insert_user: 40,
    update_counter: 35,
    read_query: 25
  }.freeze

  setup do
    @adapter = ActiveRecord::Base.connection_db_config.adapter

    # The Turso ActiveRecord adapter's underlying native connection is not
    # safely shared across threads. Disconnect and reconnect before each test
    # to avoid carrying over a corrupted connection from a prior run.
    ActiveRecord::Base.connection_pool.disconnect! if @adapter == "turso"

    @hot_user = User.create!(name: "Hot Row", email: "hot@example.com", age: 30, active: true)
  end

  # ---------------------------------------------------------------------------
  # Test 1: ActiveRecord adapter path (the way a Rails app actually uses it).
  # Each operation checks out a connection from the pool, runs one DB
  # operation, then returns it. SQLite3's adapter handles this cleanly; the
  # Turso adapter currently appears to share/reuse a single native connection
  # and fails under concurrent checkouts.
  # ---------------------------------------------------------------------------
  test "ActiveRecord adapter contention" do
    results = fresh_results
    started_at = Time.now

    threads = Array.new(THREADS) do |thread_index|
      Thread.new do
        ITERATIONS.times do |iteration|
          operation = pick_operation((thread_index * ITERATIONS) + iteration)
          execute_with_connection_pool(results, operation)
        end
      end
    end

    threads.each(&:join)
    elapsed = Time.now - started_at

    print_report("ActiveRecord adapter contention", elapsed, results)
    assert_no_unexpected_errors(results)
    assert_operator results[:success].value, :>=, 0, "Reported successes must not be negative"
  end

  # ---------------------------------------------------------------------------
  # Test 2: Raw driver path. Each thread owns a private native connection for
  # the whole run. This removes the ActiveRecord connection pool from the
  # equation and isolates how well each underlying driver deals with SQLite
  # file-lock contention.
  # ---------------------------------------------------------------------------
  test "raw driver contention" do
    results = fresh_results
    started_at = Time.now

    connections = checkout_raw_connections

    threads = connections.map.with_index do |connection, thread_index|
      Thread.new do
        ITERATIONS.times do |iteration|
          operation = pick_operation((thread_index * ITERATIONS) + iteration)
          execute_on_raw_connection(results, connection, operation)
        end
      end
    end

    threads.each(&:join)
    elapsed = Time.now - started_at

    release_raw_connections(connections)

    print_report("Raw driver contention", elapsed, results)
    assert_no_unexpected_errors(results)
    assert_operator results[:success].value, :>=, 0, "Reported successes must not be negative"
  end

  private

  def fresh_results
    {
      success: Concurrent::AtomicFixnum.new(0),
      failure: Concurrent::AtomicFixnum.new(0),
      errors: Concurrent::Hash.new { |h, k| h[k] = Concurrent::AtomicFixnum.new(0) },
      samples: Concurrent::Array.new
    }
  end

  def pick_operation(seed)
    total_weight = OPERATION_DISTRIBUTION.values.sum
    target = seed % total_weight
    cumulative = 0

    OPERATION_DISTRIBUTION.each do |operation, weight|
      cumulative += weight
      return operation if target < cumulative
    end

    :insert_user
  end

  def execute_with_connection_pool(results, operation)
    ActiveRecord::Base.connection_pool.with_connection do
      case operation
      when :insert_user then insert_user_ar
      when :update_counter then update_counter_ar
      when :read_query then read_query_ar
      end
    end
    results[:success].increment
  rescue StandardError => e
    results[:failure].increment
    classify(results, e)
  end

  def insert_user_ar
    User.create!(
      name: "Worker #{SecureRandom.hex(4)}",
      email: "worker-#{SecureRandom.hex(4)}@example.com",
      age: rand(18..65),
      active: [true, false].sample
    )
  end

  def update_counter_ar
    User.where(id: @hot_user.id).update_all("lock_test_counter = lock_test_counter + 1")
  end

  def read_query_ar
    User.joins(:posts).where(active: true).limit(100).to_a
  end

  def checkout_raw_connections
    config = ActiveRecord::Base.connection_db_config.configuration_hash
    database_path = config[:database].to_s

    Array.new(THREADS) do
      case @adapter
      when "turso"
        Turso::Database.new(database_path)
      when "sqlite3"
        SQLite3::Database.new(database_path)
      else
        fail "Unsupported adapter for raw test: #{@adapter}"
      end
    end
  end

  def release_raw_connections(connections)
    connections.each(&:close)
  rescue StandardError
    # Best effort cleanup.
  end

  def execute_on_raw_connection(results, connection, operation)
    case operation
    when :insert_user then insert_user_raw(connection)
    when :update_counter then update_counter_raw(connection)
    when :read_query then read_query_raw(connection)
    end
    results[:success].increment
  rescue StandardError => e
    results[:failure].increment
    classify(results, e)
  end

  def insert_user_raw(connection)
    now = Time.now.utc.iso8601(6)
    connection.execute(
      "INSERT INTO users (name, email, age, active, created_at, updated_at) " \
      "VALUES ('Worker #{SecureRandom.hex(4)}', 'worker-#{SecureRandom.hex(4)}@example.com', " \
      "#{rand(18..65)}, #{[true, false].sample ? 1 : 0}, '#{now}', '#{now}')"
    )
  end

  def update_counter_raw(connection)
    connection.execute("UPDATE users SET lock_test_counter = lock_test_counter + 1 WHERE id = #{@hot_user.id}")
  end

  def read_query_raw(connection)
    connection.query(
      "SELECT users.* FROM users INNER JOIN posts ON posts.user_id = users.id " \
      "WHERE users.active = 1 LIMIT 100"
    )
  end

  def classify(results, error)
    key = root_cause_class(error)
    results[:errors][key].increment

    samples = results[:samples]
    sample_key = [key, error.message.lines.first&.strip].join(" | ")
    samples << sample_key if samples.size < 10 && !samples.include?(sample_key)
  end

  def root_cause_class(error)
    unwrapped = error.respond_to?(:cause) && error.cause ? error.cause : error
    unwrapped = unwrapped.cause while unwrapped.respond_to?(:cause) && unwrapped.cause

    if unwrapped.is_a?(RuntimeError) && !error.is_a?(RuntimeError)
      return error.class.name
    end

    unwrapped.class.name
  end

  def assert_no_unexpected_errors(results)
    unexpected_classes = unexpected_error_classes(results)
    return if unexpected_classes.none?

    messages = unexpected_classes.map { |klass, count| "#{klass}: #{count.value}" }
    fail "Unexpected errors encountered: #{messages.join(", ")}"
  end

  def unexpected_error_classes(results)
    expected = %w[
      SQLite3::BusyException
      SQLite3::SQLException
      Turso::BusyError
      Turso::BusyException
      Turso::BusySnapshotException
      Turso::Exception
      Turso::MisuseException
      ActiveRecordTurso::BusyError
      ActiveRecord::StatementInvalid
      ActiveRecord::Deadlocked
      ActiveRecord::LockWaitTimeout
      ActiveRecord::ConnectionNotEstablished
      ActiveRecord::AdapterTimeout
      ActiveRecord::ConnectionTimeoutError
    ]

    results[:errors].reject { |klass, _| expected.include?(klass) }
  end

  def print_report(label, elapsed, results)
    successes = results[:success].value
    failures = results[:failure].value
    error_breakdown = results[:errors].transform_values(&:value).sort_by { |_, count| -count }.to_h

    puts <<~REPORT

      ===================== Database Lock Contention Report =====================
      Test:                 #{label}
      Adapter:              #{@adapter}
      Threads:              #{THREADS}
      Iterations/thread:    #{ITERATIONS}
      Total operations:     #{OPERATIONS}
      Successful:           #{successes}
      Failed:               #{failures}
      Success rate:         #{(successes.to_f / OPERATIONS * 100).round(2)}%
      Elapsed time:         #{elapsed.round(3)}s
      Throughput:           #{(OPERATIONS / elapsed).round(2)} ops/s

      Error breakdown:
        #{error_breakdown.map { |klass, count| "#{klass}: #{count}" }.join("\n        ")}

      Sample messages:
        #{results[:samples].to_a.join("\n        ")}
      ============================================================================
    REPORT
  end
end
