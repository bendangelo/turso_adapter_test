namespace :equivalence do
  desc "Run behavioral equivalence tests against both turso and sqlite3"
  task :run do
    sh "DB_ADAPTER=turso bin/rails test test/integration/equivalence"
    sh "DB_ADAPTER=sqlite3 bin/rails test test/integration/equivalence"
  end
end
