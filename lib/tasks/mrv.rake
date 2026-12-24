# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

namespace :mrv do
  # stdout задачі — це файл бандла, а один чужий рядок у ньому верифікатор карає відмовою від усього файлу. Логер
  # сервера й Sentry пишуть туди ж, тож stdout процесу стає його stderr, а JSON іде власним дескриптором.
  # ⛔ Лише ПЕРЕД :environment: перший лог дає вже сам старт.
  json_out = nil
  task :logs_to_stderr do
    json_out = STDOUT.dup
    STDOUT.reopen(STDERR)
  end

  desc "Lineage-бандл вікон дерев організації (ARCH.12, DOC-T.131): mrv:lineage_bundle[org_id,from_iso,to_iso] → JSON на stdout, логи — на stderr"
  task :lineage_bundle, [ :organization_id, :from, :to ] => [ :logs_to_stderr, :environment ] do |_t, args|
    org = Organization.find(args.fetch(:organization_id))
    # Без зони Time.iso8601 бере ЛОКАЛЬНИЙ час сервера — межі ISO-звіту тихо
    # «пливуть» на TZ (fable №2); вимагаємо явну зону.
    from_s, to_s = args.fetch(:from), args.fetch(:to)
    [ from_s, to_s ].each do |s|
      abort "iso8601 З зоною обовʼязково (…Z або ±HH:MM): #{s.inspect}" unless s.match?(/(Z|[+-]\d{2}:?\d{2})\z/)
    end
    from = Time.iso8601(from_s)
    to = Time.iso8601(to_s)

    json_out.puts JSON.pretty_generate(Mrv::LineageReportService.call(organization: org, from: from, to: to))
    json_out.close # повний диск — помилка задачі, а не обрізаний доказ із кодом 0
  end
end
