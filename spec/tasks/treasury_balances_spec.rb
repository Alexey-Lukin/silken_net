# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"
require "rake"

# Операторський зонд гаманця якоря, прогнаний СПРАВЖНЬОЮ задачею. Предмет — вирок: він мусить стояти на тому самому
# порозі, що гард перед відправкою й семплер, інакше зонд каже «OK» там, де якір відмовиться.
RSpec.describe "treasury:balances" do # rubocop:disable RSpec/DescribeClass
  let(:client) { instance_double(Eth::Client, get_balance: 5 * 10**15, get_nonce: 7) }

  before do
    allow(Web3::OracleSigner).to receive_messages(resolvable?: true, address_for: "0x" + "d" * 40)
    allow(Web3::RpcConnectionPool).to receive(:client_for).and_return(client)
  end

  def run_task
    previous = Rake.application
    Rake.application = Rake::Application.new
    Rake::Task.define_task(:environment)
    load Rails.root.join("lib/tasks/treasury.rake").to_s
    Rake::Task["treasury:balances"].invoke
  ensure
    Rake.application = previous
  end

  it "judges the balance by the anchor's own threshold, even when the parameter does not read as a number" do
    SystemParameter.set(:oracle_min_balance_eth, "0,05", source: "admin")

    expect { run_task }.to output(/поріг 0\.010000 · ratio 0\.50 .*НИЖЧИЙ ЗА МІНІМУМ/m).to_stdout
  end
end
