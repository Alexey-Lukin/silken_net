# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "open3"
require "rbconfig"
require "tmpdir"

# Публікація вікі цілим процесом — тим самим входом, яким її кличе wiki.yml, — проти
# локального bare-репо замість GitHub. Git-конфіг машини відрізано: її підпис і хуки тут чужі.
RSpec.describe "scripts/wiki_sync.rb" do # rubocop:disable RSpec/DescribeClass
  let(:dir) { Dir.mktmpdir("wiki-sync") }
  let(:remote) { File.join(dir, "wiki.git") }
  let(:env) do
    { "GIT_CONFIG_GLOBAL" => File::NULL, "GIT_CONFIG_SYSTEM" => File::NULL,
      "GIT_DIR" => nil, "GIT_WORK_TREE" => nil, "GIT_INDEX_FILE" => nil }
  end

  before do
    seed = File.join(dir, "seed")
    git("init", "--quiet", "--bare", "-b", "main", remote)
    git("clone", "--quiet", remote, seed)
    File.write(File.join(seed, "Home.md"), "стара сторінка\n")
    File.write(File.join(seed, ".gitattributes"), "*.md filter=probe\n")
    git("-C", seed, "add", "-A")
    git("-C", seed, "-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "--quiet", "-m", "seed")
    git("-C", seed, "push", "--quiet", "origin", "HEAD:main")
  end

  after { FileUtils.remove_entry(dir) }

  def git(*args)
    out, status = Open3.capture2e(env, "git", *args)
    raise out unless status.success?

    out
  end

  # config — git-налаштування, видимі лише цьому прогону.
  def sync(config = {})
    vars = { "GIT_CONFIG_COUNT" => config.size.to_s }
    config.each_with_index { |(k, v), i| vars.update("GIT_CONFIG_KEY_#{i}" => k, "GIT_CONFIG_VALUE_#{i}" => v) }
    script = File.expand_path("../../scripts/wiki_sync.rb", __dir__)
    out, status = Open3.capture2e(env.merge(vars, "WIKI_REMOTE" => remote, "PUSH" => "1"), RbConfig.ruby, script)
    [ status.exitstatus, out, git("-C", remote, "rev-list", "--count", "main").to_i ]
  end

  it "публікує канон новим комітом" do
    status, out, commits = sync

    expect(out).to include("published")
    expect([ status, commits ]).to eq([ 0, 2 ])
  end

  it "не звітує про публікацію, коли git commit відмовив" do
    hooks = File.join(dir, "hooks")
    FileUtils.mkdir_p(hooks)
    File.write(File.join(hooks, "pre-commit"), "#!/bin/sh\nexit 1\n", perm: 0o755)
    status, out, commits = sync("core.hooksPath" => hooks)

    expect(out).to include("git commit failed")
    expect(out).not_to include("published")
    expect([ status, commits ]).to eq([ 1, 1 ])
  end

  it "не каже «без змін», коли відмовив git add" do
    status, out, commits = sync("filter.probe.clean" => "false", "filter.probe.smudge" => "cat", "filter.probe.required" => "true")

    expect(out).to include("git add failed")
    expect(out).not_to include("up to date")
    expect([ status, commits ]).to eq([ 1, 1 ])
  end
end
