# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module SilkenNet
  module LoadTest
    # [DOC-T.131] Перелік кадрів симулятора лісу і звірка «надіслано ⊥ лягло» — доказ події 5 → 6 сервера
    # (`00_03 §4.1`). Перелік — файл, а не таблиця: база тут підсудна, і разом із рядками зник би й свідок.
    #
    # Номера ECB-кадр не несе, тож кадр упізнають за всім, що він ніс, і лічать: однакових у базі має бути не менше,
    # ніж у переліку. Зайвий рядок не помилка — підтвердження губиться й у дорозі назад, а повтор батча кладе ECB вдруге.
    # ⚠️ Напруга й температура звіряються без калібрування: у сідових дерев воно нульове.
    class FrameLedger
      Frame = Data.define(:queen_uid, :did, :rssi, :voltage_mv, :temperature_c, :metabolism_s, :mesh_ttl, :bio_status)
      Report = Data.define(:judged, :missing, :may_still_land, :examples, :in_flight, :unacknowledged, :torn, :since, :upto,
                           :trees, :slowest_landing_s, :silences) do
        # Порожній перелік нічого не довів, а в обірваному записі міг бути підтверджений кадр, якого вже не звірити.
        def proven? = judged.positive? && missing.zero? && torn.zero?

        def to_s
          [
            verdict,
            "прогін: #{moment(since)} — #{moment(upto)}, дерев у переліку #{trees}",
            "не підтверджено сервером: #{unacknowledged} · ще в дорозі, не суджено: #{in_flight} · " \
            "найповільніший рядок: #{slowest_landing_s&.round(1) || '—'} с",
            *silences.map { |gap| "найдовша тиша, #{gap[:voice]}: #{duration(gap)} (від #{moment(gap[:since])})" },
            *examples.map { |frame| "⛔ немає в базі: #{moment(frame[:sent_at])} #{frame.except(:sent_at).values.join(' ')}" }
          ].join("\n")
        end

        private

        def verdict
          return "✅ кожен із #{judged} підтверджених кадрів є в базі" if proven?

          return "⛔ судити нічого: жодного підтвердженого кадру" if judged.zero?
          return "⛔ кадри, що читаються, є в базі всі (#{judged}), але обірваних записів у переліку — #{torn}: звір їх руками" if missing.zero?

          "⛔ із #{judged} підтверджених кадрів немає в базі #{missing}#{second_chance}"
        end

        def second_chance
          return if may_still_land.zero?

          "; #{may_still_land} з них молодші за #{LAST_RETRY.in_hours.to_i} год — батч ще може бути в повторах, звір пізніше"
        end

        def moment(time) = time ? time.strftime("%F %T") : "—"
        def duration(gap) = ActiveSupport::Duration.build((gap[:upto] - gap[:since]).round).inspect
      end

      IDENTITY = Frame.members.join(", ").freeze
      # Підтверджений батч ще чекає воркера: свіжіших кадрів не судимо, а називаємо, скільки їх.
      SETTLE = 10.minutes
      # Остання спроба лягає за край вікна повторів — не пізніше 17,6 год (`UplinkRetryPolicy`).
      LAST_RETRY = UplinkRetryPolicy::RETRY_WINDOW + 2.hours
      EXAMPLES = 20
      ROW = /\A[^,\n]+(?:,[^,\n]+){#{Frame.members.size + 1}}\n?\z/

      def initialize(path)
        @path = path.to_s
      end

      # Рядок, який обірвало падіння машини, лишається окремим: без цього наступний приклеївся б до нього.
      def append(frames, sent_at:, acknowledged:)
        stamp = sent_at.utc.iso8601(6)
        rows = frames.map { |frame| [ stamp, acknowledged, *frame.to_h.values ].join(",") << "\n" }.join
        File.open(@path, "a+b") { |file| file.write(torn_tail?(file) ? "\n#{rows}" : rows) }
      end

      def reconcile(now: Time.current)
        ApplicationRecord.transaction do
          torn = load_frames
          match(before: now - SETTLE)
          report(torn: torn, retries_since: now - LAST_RETRY)
        end
      end

      private

      def torn_tail?(file)
        return false if file.size.zero?

        file.seek(-1, IO::SEEK_END)
        file.read(1) != "\n"
      end

      def load_frames
        connection = ApplicationRecord.connection
        connection.execute(<<~SQL)
          DROP TABLE IF EXISTS pg_temp.ledger_frames, pg_temp.ledger_landings;
          CREATE TEMP TABLE ledger_frames (
            sent_at timestamp NOT NULL, acknowledged boolean NOT NULL, queen_uid varchar NOT NULL, did varchar NOT NULL,
            rssi integer NOT NULL, voltage_mv integer NOT NULL, temperature_c numeric NOT NULL,
            metabolism_s integer NOT NULL, mesh_ttl integer NOT NULL, bio_status integer NOT NULL
          ) ON COMMIT DROP
        SQL
        torn = 0
        raw = connection.raw_connection
        raw.copy_data("COPY ledger_frames FROM STDIN WITH (FORMAT csv)") do
          File.foreach(@path) { |line| line.match?(ROW) ? raw.put_copy_data(line) : torn += 1 }
        end
        torn
      end

      # n-й однаковий кадр переліку — до n-го однакового рядка бази.
      def match(before:)
        ApplicationRecord.connection.execute(ApplicationRecord.sanitize_sql([ <<~SQL, { before: before.utc } ]))
          CREATE TEMP TABLE ledger_landings ON COMMIT DROP AS
          WITH sent AS (
            SELECT *, row_number() OVER (PARTITION BY #{IDENTITY} ORDER BY sent_at) AS n
            FROM ledger_frames WHERE acknowledged AND sent_at < :before
          ), landed AS (
            SELECT #{IDENTITY}, telemetry_logs.created_at AS landed_at,
                   row_number() OVER (PARTITION BY #{IDENTITY} ORDER BY telemetry_logs.created_at) AS n
            FROM telemetry_logs JOIN trees ON trees.id = telemetry_logs.tree_id
            WHERE telemetry_logs.created_at >= (SELECT min(sent_at) FROM ledger_frames)
          )
          SELECT sent.*, landed.landed_at FROM sent LEFT JOIN landed USING (#{IDENTITY}, n)
        SQL
      end

      def report(torn:, retries_since:)
        totals = select(<<~SQL).sole
          SELECT count(*) FILTER (WHERE NOT acknowledged) AS unacknowledged, count(*) FILTER (WHERE acknowledged) AS acknowledged,
                 count(DISTINCT did) FILTER (WHERE acknowledged) AS trees,
                 min(sent_at) AS since, max(sent_at) AS upto FROM ledger_frames
        SQL
        landings = select(ApplicationRecord.sanitize_sql([ <<~SQL, { retries_since: retries_since.utc } ])).sole
          SELECT count(*) AS judged, count(*) FILTER (WHERE landed_at IS NULL) AS missing,
                 count(*) FILTER (WHERE landed_at IS NULL AND sent_at > :retries_since) AS may_still_land,
                 max(extract(epoch FROM landed_at - sent_at))::float AS slowest_landing_s FROM ledger_landings
        SQL

        Report.new(**totals.except(:acknowledged), **landings, examples: examples, torn: torn,
                   silences: [ *silences("queen_uid"), *silences("'увесь ліс'"), *quietest_tree ],
                   in_flight: totals[:acknowledged] - landings[:judged])
      end

      def examples
        select("SELECT sent_at, #{IDENTITY} FROM ledger_landings WHERE landed_at IS NULL ORDER BY sent_at LIMIT #{EXAMPLES}")
      end

      # Найдовша тиша кожного голосу; краї прогону теж лічаться. Сервер, що не відповідав, кадрів не губить — їх просто
      # не підтверджено, і без цих чисел три дні мовчання читались би як успіх. Дерево, що озвалося раз, — теж.
      def silences(voice)
        select(<<~SQL)
          WITH calls AS (SELECT #{voice} AS voice, sent_at, acknowledged FROM ledger_frames),
          run AS (SELECT min(sent_at) AS since, max(sent_at) AS upto FROM ledger_frames),
          beats AS (
            SELECT voice, sent_at FROM calls WHERE acknowledged
            UNION SELECT voice, since FROM calls, run
            UNION SELECT voice, upto FROM calls, run
          ), gaps AS (
            SELECT voice, sent_at AS upto, lag(sent_at) OVER (PARTITION BY voice ORDER BY sent_at) AS since FROM beats
          )
          SELECT DISTINCT ON (voice) voice, since, upto FROM gaps WHERE since IS NOT NULL
          ORDER BY voice, upto - since DESC
        SQL
      end

      def quietest_tree
        gap = silences("did").max_by { |candidate| candidate[:upto] - candidate[:since] }
        [ gap&.merge(voice: "найтихіше дерево #{gap[:voice]}") ].compact
      end

      def select(sql) = ApplicationRecord.connection.select_all(sql).map(&:symbolize_keys)
    end
  end
end
