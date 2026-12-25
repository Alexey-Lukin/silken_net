# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

namespace :bench do
  desc "[FW.70] Міст стенда: кадри CCM із журналу приймача → сервер на 127.0.0.1. Args: journal. RUNBOOK §6, «День першого кадру», (8)"
  task :bridge, %i[journal] => :environment do |_t, args|
    FrameBridge.run(args[:journal].to_s)
  rescue FrameBridge::Refusal => e
    abort "⛔ #{e.message}"
  end

  desc "[DOC-T.131] Звірка «надіслано ⊥ лягло»: кожен підтверджений кадр симулятора лісу — у telemetry_logs. Args: ledger. 00_03 §4.1"
  task :ledger, %i[ledger] => :environment do |_t, args|
    report = SilkenNet::LoadTest::FrameLedger.new(args.fetch(:ledger)).reconcile
    puts report
    exit(1) unless report.proven?
  end
end
