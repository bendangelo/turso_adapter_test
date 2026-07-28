# script/benchmark.rb
require_relative "../config/environment"
require "benchmark"

# Set up test data pool
COUNT = 10_000
puts "--- Seeding #{COUNT} records ---"

Benchmark.bm(20) do |x|
  x.report("Bulk Insert (raw SQL):") do
    # Measures raw adapter execution speed bypassing AR object overhead
    sql = "INSERT INTO users (name, email, age, active, created_at, updated_at) VALUES " +
          COUNT.times.map { "('Test', 'test@example.com', 25, true, 0, 0)" }.join(",")
    ActiveRecord::Base.connection.execute(sql)
  end

  x.report("Single Record Create:") do
    1_000.times { User.create!(name: "Test", email: "test@example.com", age: 25, active: true) }
  end

  x.report("Point Lookup (by ID):") do
    1_000.times { User.find(rand(1..COUNT)) }
  end

  x.report("Large Select (Pluck):") do
    User.limit(COUNT).pluck(:id, :email)
  end

  x.report("Complex Join Query:") do
    User.joins(:posts).where(active: true).limit(500).to_a
  end
end
