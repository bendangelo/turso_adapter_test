# frozen_string_literal: true

require "test_helper"

# Behavioral equivalence suite: exercises standard ActiveRecord CRUD APIs against
# the adapter selected by the DB_ADAPTER env var. These tests use only framework
# APIs so they should behave identically on both the "turso" and "sqlite3"
# adapters.
class EquivalenceCrudTest < ActiveSupport::TestCase
  self.parallelize(workers: 1)

  def setup
    Post.delete_all
    User.delete_all
  end

  test "create and find by id" do
    user = User.create!(
      name: "Alice",
      email: "alice@example.com",
      age: 30,
      active: true
    )

    found = User.find(user.id)
    assert_equal user.id, found.id
    assert_equal "Alice", found.name
    assert_equal "alice@example.com", found.email
    assert_equal 30, found.age
    assert_equal true, found.active
  end

  test "update attributes" do
    user = User.create!(name: "Bob", email: "bob@example.com")
    user.update!(name: "Robert", age: 41)

    user.reload
    assert_equal "Robert", user.name
    assert_equal 41, user.age
  end

  test "destroy removes record" do
    user = User.create!(name: "Carol", email: "carol@example.com")

    user.destroy

    assert_nil User.find_by(id: user.id)
  end

  test "where with multiple conditions" do
    User.create!(name: "Dan", email: "dan@example.com", age: 30, active: true)
    User.create!(name: "Eve", email: "eve@example.com", age: 40, active: true)
    User.create!(name: "Frank", email: "frank@example.com", age: 50, active: false)

    result = User.where(active: true).where("age < ?", 35)

    assert_equal 1, result.count
    assert_equal ["Dan"], result.pluck(:name)
  end

  test "order and limit" do
    [25, 40, 32, 50, 28].each_with_index do |age, i|
      User.create!(name: "User#{i}", email: "user#{i}@example.com", age: age)
    end

    result = User.order(age: :desc).limit(3).pluck(:age)

    assert_equal [50, 40, 32], result
  end

  test "pluck selects specific columns" do
    User.create!(name: "Grace", email: "grace@example.com", age: 22)

    rows = User.pluck(:name, :email)

    assert_equal [["Grace", "grace@example.com"]], rows
  end

  test "count and exists" do
    User.create!(name: "Henry", email: "henry@example.com")

    assert_equal 1, User.count
    assert User.exists?
    assert User.exists?(name: "Henry")
    refute User.exists?(name: "Missing")
  end

  test "find_by returns nil for missing record" do
    assert_nil User.find_by(name: "NonExistentName12345")
  end
end
