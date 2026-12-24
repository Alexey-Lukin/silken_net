# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "spec_helper"
require "puma"
require "puma/configuration"
require_relative "../support/repo_root"

# `shutdown_debug on_force:` друкує стеки лише після того, як вичерпано `force_shutdown_after`, а
# його дефолт — «чекати вічно»; SIGKILL за `worker_timeout` шле майстер, і вмерти з дампом воркер
# не встигає. Доти конфіг ніс перше без другого й обіцяв дамп, якого не буває.
RSpec.describe "config/puma.rb" do # rubocop:disable RSpec/DescribeClass
  let(:options) do
    config = Puma::Configuration.new { |c| c.load(REPO_ROOT.join("config/puma.rb").to_s) }
    config.clamp
    config.options
  end

  it "loads" do
    expect(options[:worker_timeout].to_i).to be_positive
  end

  it "promises a forced-shutdown dump only together with the timeout that triggers it" do
    expect(options[:shutdown_debug] == :on_force && options[:force_shutdown_after] == -1).to be(false)
  end
end
