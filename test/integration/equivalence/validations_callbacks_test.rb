# frozen_string_literal: true

require "test_helper"

# A minimal model backed by a scratch table created in setup and dropped in
# teardown. Uses standard ActiveRecord validation and callback APIs so behavior
# should be identical across the "turso" and "sqlite3" adapters.
class EquivalenceValidatedUser < ActiveRecord::Base
  self.table_name = "equiv_validated_users"

  validates :name, presence: true
  validates :email, presence: true, uniqueness: true
  validates :age, numericality: { greater_than: 0 }

  before_save :normalize_email
  after_create :record_creation

  attr_accessor :was_created

  private

  def normalize_email
    self.email = email.downcase if email.present?
  end

  def record_creation
    self.was_created = true
  end
end

# Behavioral equivalence suite: exercises standard ActiveRecord validations and
# callbacks against the adapter selected by the DB_ADAPTER env var.
class EquivalenceValidationsCallbacksTest < ActiveSupport::TestCase
  self.parallelize(workers: 1)

  def setup
    conn = ActiveRecord::Base.connection
    conn.drop_table(:equiv_validated_users, if_exists: true)
    ActiveRecord::Schema.define do
      create_table :equiv_validated_users do |t|
        t.string :name
        t.string :email
        t.integer :age
      end
    end
  end

  def teardown
    ActiveRecord::Base.connection.drop_table(:equiv_validated_users, if_exists: true)
  end

  test "presence validation" do
    user = EquivalenceValidatedUser.new(email: "a@example.com", age: 20)

    refute user.valid?
    assert_includes user.errors[:name], "can't be blank"
  end

  test "uniqueness validation" do
    EquivalenceValidatedUser.create!(name: "Quinn", email: "Quinn@example.com", age: 20)

    duplicate = EquivalenceValidatedUser.new(name: "Quinn", email: "quinn@example.com", age: 21)

    refute duplicate.valid?
    assert_includes duplicate.errors[:email], "has already been taken"
  end

  test "numericality validation" do
    user = EquivalenceValidatedUser.new(name: "Ruth", email: "ruth@example.com", age: -1)

    refute user.valid?
    assert_includes user.errors[:age], "must be greater than 0"
  end

  test "before_save callback fires" do
    user = EquivalenceValidatedUser.create!(name: "Sam", email: "SAM@example.com", age: 20)

    assert_equal "sam@example.com", user.email
  end

  test "after_create callback fires" do
    user = EquivalenceValidatedUser.create!(name: "Tina", email: "tina@example.com", age: 20)

    assert_equal true, user.was_created
  end

  test "invalid record not persisted" do
    user = EquivalenceValidatedUser.new(email: "u@example.com", age: 20)

    refute user.save
    assert_nil user.id
  end
end
