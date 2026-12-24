# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"
require_relative "../../support/repo_root"

# [INF.17] Тут біжить сам файл демона. Підставне лише завантаження застосунку: воно пише рядок у stdout, як
# production-логер, і дає імена, які демон кличе до першої датаграми. ⚠️ Stdout мусить бути трубою, як під
# `docker run`: у терміналі чи файлі питання інше.
RSpec.describe "lib/daemons/coap_listener" do # rubocop:disable RSpec/DescribeClass
  let(:application) do
    <<~'RUBY'
      require "logger"
      STDOUT.write("рядок, який застосунок пише в журнал під час завантаження\n")

      module Rails; def self.logger = @logger ||= Logger.new(File::NULL); end
      module CoapSmoke; DEFAULT_PORT = 0; end
      module SilkenNet
        module DeploymentSlot; def self.current = "canopy"; end
        module MetricsExporter; def self.start(port:) = nil; end
      end
    RUBY
  end

  # Що демон віддав у трубу, доки живий: чекаємо на рядок, а не на кінець процесу — той змиває буфер сам.
  def journal_until(line, seconds:)
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p([ "#{root}/lib/daemons", "#{root}/config" ])
      FileUtils.cp(REPO_ROOT.join("lib/daemons/coap_listener"), "#{root}/lib/daemons")
      File.write("#{root}/config/environment.rb", application)

      IO.popen([ { "COAP_PORT" => nil }, RbConfig.ruby, "#{root}/lib/daemons/coap_listener", { err: %i[child out] } ]) do |out|
        journal  = +""
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
        until journal.include?(line)
          left = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
          break unless left.positive? && out.wait_readable(left)

          journal << out.readpartial(4096).force_encoding(Encoding::UTF_8)
        end
        journal
      ensure
        Process.kill("TERM", out.pid)
      end
    end
  end

  # Черговий шукає в `docker logs` приймальний рядок і «Poll SNET-Q-…» (`sn-alert-gateway-faulty`: «не поллить —
  # їдь»), а одна Королева дає лічені рядки на годину, тож 8 КБ буфера набирались би добами.
  it "prints a line the moment it happens, even after the boot has already written to the log" do
    expect(journal_until("Listening on coap://", seconds: 20)).to include("Listening on coap://0.0.0.0:0 slot=canopy")
  end
end
