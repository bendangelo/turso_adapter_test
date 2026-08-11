namespace :equivalence do
  desc "Run behavioral equivalence tests against both turso and sqlite3"
  task :run do
    puts "=== Running equivalence suite against Turso ==="
    system("DB_ADAPTER=turso bin/rails test test/integration/equivalence") || raise("Turso equivalence tests failed")

    puts "=== Running equivalence suite against SQLite3 ==="
    system("DB_ADAPTER=sqlite3 bin/rails test test/integration/equivalence") || raise("SQLite3 equivalence tests failed")

    puts "=== Both adapters passed all equivalence tests ==="
  end
end
