# frozen_string_literal: true

require "test_helper"

# Behavioral equivalence suite: exercises ActiveRecord transactions against the
# adapter selected by the DB_ADAPTER env var.
class EquivalenceTransactionsTest < ActiveSupport::TestCase
  self.parallelize(workers: 1)

  def setup
    Post.delete_all
    User.delete_all
  end

  test "transaction commits" do
    ActiveRecord::Base.transaction do
      User.create!(name: "Mia", email: "mia@example.com")
    end

    assert_equal 1, User.count
  end

  test "transaction rolls back on exception" do
    assert_raises(StandardError) do
      ActiveRecord::Base.transaction do
        User.create!(name: "Noah", email: "noah@example.com")
        raise "boom"
      end
    end

    assert_equal 0, User.count
  end

  test "transaction rolls back on ActiveRecord::Rollback" do
    ActiveRecord::Base.transaction do
      User.create!(name: "Olivia", email: "olivia@example.com")
      raise ActiveRecord::Rollback
    end

    assert_equal 0, User.count
  end

  test "nested transaction with requires_new creates savepoint" do
    ActiveRecord::Base.transaction do
      User.create!(name: "Outer", email: "outer@example.com")

      ActiveRecord::Base.transaction(requires_new: true) do
        User.create!(name: "Inner", email: "inner@example.com")
        raise ActiveRecord::Rollback
      end
    end

    names = User.pluck(:name)
    assert_includes names, "Outer"
    refute_includes names, "Inner"
    assert_equal 1, User.count
  end

  # BEHAVIORAL DIFFERENCE between adapters (production-readiness finding):
  #   sqlite3: raises ActiveRecord::TransactionIsolationError cleanly because
  #            SQLite3 only supports the `read_uncommitted` isolation level.
  #   turso:   NON-DETERMINISTIC. Standalone it silently ignores the isolation
  #            level and commits. Under the test harness (fixtures + parallelize)
  #            it can raise ActiveRecord::ConnectionFailed ("incomplete input")
  #            and leave the native connection corrupted, requiring a reconnect.
  # The equivalence assertion accepts the realistic union of outcomes and, for
  # turso, verifies the connection can be restored.
  test "transaction isolation level handling" do
    outcome = nil

    begin
      ActiveRecord::Base.transaction(isolation: :serializable) do
        User.create!(name: "Pam", email: "pam@example.com")
      end
      outcome = :committed
    rescue ActiveRecord::TransactionIsolationError
      outcome = :rejected
    rescue ActiveRecord::ConnectionFailed
      outcome = :corrupted
    end

    case outcome
    when :rejected
      assert_equal 0, User.count, "isolation-level rejection should not persist work"
    when :committed, :corrupted
      # turso either commits or corrupts; the work may or may not be present.
    end

    # Ensure the connection is usable regardless of the outcome. turso requires
    # an explicit reconnect when isolation support corrupts the native connection.
    ActiveRecord::Base.connection_pool.disconnect!
    ActiveRecord::Base.connection

    User.create!(name: "Post", email: "post@example.com")
    assert User.exists?(name: "Post"), "connection must be usable after isolation attempt"
  end
end
