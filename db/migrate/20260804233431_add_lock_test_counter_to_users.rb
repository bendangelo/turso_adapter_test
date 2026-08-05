class AddLockTestCounterToUsers < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :lock_test_counter, :integer, default: 0, null: false
  end
end
