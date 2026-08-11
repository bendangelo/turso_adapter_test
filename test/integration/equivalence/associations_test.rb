# frozen_string_literal: true

require "test_helper"

# Behavioral equivalence suite: exercises standard ActiveRecord associations
# against the adapter selected by the DB_ADAPTER env var.
class EquivalenceAssociationsTest < ActiveSupport::TestCase
  self.parallelize(workers: 1)

  def setup
    Post.delete_all
    User.delete_all
  end

  test "has_many and belongs_to" do
    user = User.create!(name: "Ivy", email: "ivy@example.com")
    post = user.posts.create!(title: "Hello", body: "World")

    assert_equal user, post.user
    assert_equal [post], user.posts
  end

  test "dependent destroy cascades" do
    user = User.create!(name: "Jack", email: "jack@example.com")
    3.times { |i| user.posts.create!(title: "Post #{i}") }

    assert_equal 3, user.posts.count
    assert_equal 3, Post.count

    user.destroy

    assert_equal 0, Post.count
  end

  test "eager loading with includes" do
    user = User.create!(name: "Kate", email: "kate@example.com")
    2.times { |i| user.posts.create!(title: "Post #{i}") }

    loaded = User.includes(:posts).where(id: user.id).to_a

    assert_equal 1, loaded.size
    assert_equal 2, loaded.first.posts.size
  end

  test "joins query" do
    user = User.create!(name: "Leo", email: "leo@example.com", active: true)
    user.posts.create!(title: "Post 1")
    user.posts.create!(title: "Post 2")

    result = User.joins(:posts).where(active: true).distinct

    assert_equal 1, result.count
    assert_equal ["Leo"], result.pluck(:name)
  end
end
