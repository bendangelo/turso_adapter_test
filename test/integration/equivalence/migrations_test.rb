# frozen_string_literal: true

require "test_helper"

# Behavioral equivalence suite: exercises DDL via ActiveRecord::Schema and the
# connection against the adapter selected by the DB_ADAPTER env var. No model is
# required; we talk to the schema/connection directly. Each test drops any
# table it creates so it is deterministic regardless of fixtures or ordering.
class EquivalenceMigrationsTest < ActiveSupport::TestCase
  self.parallelize(workers: 1)

  def conn
    ActiveRecord::Base.connection
  end

  test "create table with various column types" do
    ActiveRecord::Schema.define do
      create_table :equiv_typed_items, force: true do |t|
        t.string :name
        t.text :description
        t.integer :quantity
        t.float :rating
        t.decimal :price, precision: 10, scale: 2
        t.boolean :active
        t.datetime :occurred_at
        t.date :happened_on
        t.binary :payload
        t.timestamps
      end
    end

    columns = conn.columns(:equiv_typed_items).index_by(&:name)

    assert_equal :string, columns["name"].type
    assert_equal :text, columns["description"].type
    assert_equal :integer, columns["quantity"].type
    assert_equal :float, columns["rating"].type
    assert_equal :decimal, columns["price"].type
    assert_equal :boolean, columns["active"].type
    assert_equal :datetime, columns["occurred_at"].type
    assert_equal :date, columns["happened_on"].type
    assert_equal :binary, columns["payload"].type
    assert columns.key?("created_at")
    assert columns.key?("updated_at")
  ensure
    conn.drop_table(:equiv_typed_items, if_exists: true)
  end

  test "add and remove column" do
    ActiveRecord::Schema.define do
      create_table :equiv_add_column_items, force: true do |t|
        t.string :name
      end
    end

    refute conn.column_exists?(:equiv_add_column_items, :nickname)
    conn.add_column(:equiv_add_column_items, :nickname, :string)
    assert conn.column_exists?(:equiv_add_column_items, :nickname)

    conn.remove_column(:equiv_add_column_items, :nickname)
    refute conn.column_exists?(:equiv_add_column_items, :nickname)
  ensure
    conn.drop_table(:equiv_add_column_items, if_exists: true)
  end

  test "add and remove index" do
    ActiveRecord::Schema.define do
      create_table :equiv_index_items, force: true do |t|
        t.string :name
        t.index :name, name: "index_equiv_index_items_on_name"
      end
    end

    assert conn.index_exists?(:equiv_index_items, :name)
    conn.remove_index(:equiv_index_items, :name)
    refute conn.index_exists?(:equiv_index_items, :name)
  ensure
    conn.drop_table(:equiv_index_items, if_exists: true)
  end

  test "add foreign key and validate" do
    ActiveRecord::Schema.define do
      create_table :equiv_parent_items, force: true do |t|
        t.string :name
      end

      create_table :equiv_child_items, force: true do |t|
        t.integer :equiv_parent_item_id
      end
    end

    conn.add_foreign_key :equiv_child_items, :equiv_parent_items

    foreign_keys = conn.foreign_keys(:equiv_child_items)
    assert foreign_keys.any? { |fk| fk.to_table == "equiv_parent_items" }
  ensure
    conn.drop_table(:equiv_child_items, if_exists: true)
    conn.drop_table(:equiv_parent_items, if_exists: true)
  end
end
