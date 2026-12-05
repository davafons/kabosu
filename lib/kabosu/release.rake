namespace :release do
  # The gem version is the sudachi.rs version plus an optional fourth part of
  # kabosu's own (0.7.0.2). Cargo only takes three, so the crate keeps the
  # sudachi.rs part.
  desc "Bump version. Usage: rake release:bump[0.7.0.2]"
  task :bump, [:version] do |_t, args|
    version = args[:version]
    abort "Usage: rake release:bump[0.7.0.2]" unless version&.match?(/\A\d+\.\d+\.\d+(\.\d+)?\z/)
    crate_version = version.split(".").first(3).join(".")

    # Update lib/kabosu/version.rb
    version_file = File.expand_path("version.rb", __dir__)
    content = File.read(version_file)
    new_content = content.sub(/VERSION = ".*"/, %(VERSION = "#{version}"))
    File.write(version_file, new_content)
    puts "Updated #{version_file}"

    # Update ext/kabosu/Cargo.toml
    cargo_file = File.expand_path("../../ext/kabosu/Cargo.toml", __dir__)
    content = File.read(cargo_file)
    new_content = content.sub(/^version = ".*"/, %(version = "#{crate_version}"))
    File.write(cargo_file, new_content)
    puts "Updated #{cargo_file}"

    puts "\nVersion bumped to #{version}"
    puts "Next steps:"
    puts "  jj commit -m 'Bump version to #{version}'"
    puts "  jj tag set v#{version}"
    puts "  jj git push --all"
  end
end

desc "Build the gem"
task :build do
  sh "gem build kabosu.gemspec"
end
