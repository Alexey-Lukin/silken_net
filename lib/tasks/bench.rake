# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

namespace :bench do
  desc "[FW.70] Міст стенда: кадри CCM із журналу приймача → сервер на 127.0.0.1. Args: journal. RUNBOOK §6, «День першого кадру», (8)"
  task :bridge, %i[journal] => :environment do |_t, args|
    FrameBridge.run(args.fetch(:journal))
  rescue FrameBridge::Refusal => e
    abort "⛔ #{e.message}"
  end
end
