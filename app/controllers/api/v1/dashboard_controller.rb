# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module Api
  module V1
    class DashboardController < BaseController
      def index
        org = acting_organization!

        @stats = Rails.cache.fetch("dashboard_stats_org_#{org.id}", expires_in: 2.minutes) do
          # Агрегація Війська (scoped to organization)
          total_trees = org.trees.count
          active_trees = org.trees.active.count
          # [ARCH.84] One-Home `Cluster.health_coverage`. Доти тут стояла ДРУГА, вручну
          # продубльована копія формули `Organization#health_score` — з тим самим
          # `nil.to_f`, тобто «жоден кластер не виміряно» друкувалось як **0%**
          # життєздатності лісу. У кеш кладемо скаляри, не Struct.
          health = Cluster.health_coverage(org.clusters)

          # Агрегація енергії: середня напруга шини живлення MCU (мВ VDDA)
          # [ВИПРАВЛЕНО: Dashboard avg_voltage JOIN]:
          # Замість важкого JOIN на telemetry_logs (мільйони рядків за годину)
          # використовуємо вже денормалізовану колонку latest_voltage_mv із таблиці trees.
          # mark_seen! оновлює latest_voltage_mv при кожному пакеті телеметрії,
          # тому середнє по активних деревах відображає поточний стан флоту точніше.
          # [ARCH.84] ⛔ Без `|| 0`: `AVG` мовчки пропускає NULL, тож порожній набір
          # (жодне активне дерево ще не звітувало) віддає `nil` — і підстановка нуля
          # друкувала на ГОЛОВНІЙ сторінці «0mV», тобто браунаут-грейд вимір усього
          # флоту, якого ніхто не міряв. Форма зняття та сама, що в `Tree#supply_voltage_mv`.
          avg_voltage = org.trees.active.average(:latest_voltage_mv)

          {
            trees: {
              total: total_trees,
              active: active_trees,
              health_avg: health.average,
              clusters_measured: health.measured,
              clusters_total: health.total
            },
            # ⊕ [DOC-T.131 · W1] Блок `economy` (бали гаманців `growth_points`/`total_scc` і
            # `minted_scc`, ARCH.88) знято разом із гаманцем і мінтом.
            security: {
              active_alerts: org.ews_alerts.unresolved.count
            },
            # ⛔ [ARCH.84/ARCH.99] Вердикту про запас енергії (`status`) тут немає:
            # `latest_voltage_mv` = мВ **VDDA**, а за LDO 3.3 В ця шина про запас мовчить,
            # крім холодного dropout. Поріг «> 3300» порівнював величину з її ж
            # регульованим номіналом, тобто питав «чи живий регулятор» і друкував
            # відповідь під іменем «запас енергії». Заборона на шкалу, її підстава й подія,
            # з якою питання повертається (вибір хімії), — `Tree` і `03_01 §1.4`.
            #
            # ⚠️ Прибираючи такий поріг, шукай другу КОПІЮ обчислення, а не споживача
            # ключа: `status` не читав ніхто, а UI рахував той самий поріг сам.
            #
            # `avg_voltage` лишається — канон називає його діагностичним (просідання
            # = близькість брауноуту), і це чесне сире число без вердикту.
            energy: {
              # ⚠️ `&.to_i`, не `.to_i`: голий виклик на `nil` віддає 0 — тобто
              # повертав би зняту щойно підстановку через кастинг.
              avg_voltage: avg_voltage&.to_i
            }
          }
        end

        # Останні події для стрічки
        @recent_events = fetch_recent_events

        respond_to do |format|
          format.json { render json: @stats }
          format.html do
            # [UI.4] Вантажимо ЯВНО: компонент нижче рахує `.size` уже завантаженої
            # колекції, а знати ціле треба ТУТ — інакше `map_node_total` слав би
            # COUNT ще й на визначення `shown.size`.
            @map_trees = map_trees(org).to_a
            render_dashboard(
              title: I18n.t("dashboard.index_title"),
              component: Dashboard::Home.new(
                stats: @stats,
                events: @recent_events,
                trees: @map_trees,
                map_total: map_node_total(org, @map_trees),
                organization: org
              )
            )
          end
        end
      end

      private

      # Стеля першого рендеру геопросторової матриці. Leaflet тримає таку кількість
      # маркерів без кластеризації; понад неї сторінка показує ПІДМНОЖИНУ флоту —
      # свідомий борг, бо кластеризація маркерів = нова JS-залежність (→ 00_07 UI.4).
      # Живі оновлення ліміту не знають: broadcast_replace у ціль, якої нема в DOM,
      # Turbo тихо ігнорує.
      MAP_NODE_LIMIT = 500

      # Лише геолоковані дерева організації — і лише для html-гілки: JSON-споживач
      # мапи не рендерить, тож не платить за цей SELECT. N+1 тут немає за
      # побудовою: `Dashboard::MapNode` читає виключно колонки `trees`
      # (latitude/longitude/status + денормалізовані latest_stress_index,
      # latest_voltage_mv), жодної асоціації.
      # Порядок не косметика: без нього `limit` віддає НЕДЕТЕРМІНОВАНУ
      # підмножину — понад стелею глядач бачив би різні дерева між
      # перезавантаженнями, а це виглядає як зникання вузлів, не як ліміт.
      # Спершу — вузли під загрозою: за самим id стеля щоразу ховала б ту саму.
      def map_trees(org)
        org.trees.geolocated.threatened_first.order(:id).limit(MAP_NODE_LIMIT)
      end

      # 🔴 [UI.4] Скільки геолокованих вузлів організації Є НАСПРАВДІ — підстава під
      # числом, яке малює HUD. Без неї флот на 10 000 дерев друкувався «500», і стеля
      # `MAP_NODE_LIMIT` була видима лише тому, хто читав ЦЕЙ файл: сам екран її не
      # оголошував ніде, тобто підмножина подавалась як вимір цілого — той самий клас,
      # що [`ARCH.84`] закрив на кластерному середньому.
      # ⚡ COUNT платимо ЛИШЕ впершись у стелю: нижче неї показане й ціле рівні ЗА
      # ПОБУДОВОЮ, тож зайвий запит там купив би нуль інформації. Це та сама
      # арифметика, якою сусідній коментар боронив `.size` замість `.count`.
      def map_node_total(org, shown)
        shown.size < MAP_NODE_LIMIT ? shown.size : org.trees.geolocated.count
      end

      def fetch_recent_events
        org = acting_organization!

        # Збираємо мікс з останніх алертів та обслуговувань (scoped to organization);
        # грошові транзакції — третій домен стрічки — знято зрізом W1 (DOC-T.131).
        # Обслуговування — за ЦІЛЛЮ, як журнал: роботу на залізі організації подає й людина з іншої домівки
        # (super_admin, що перемкнувся, заводський оператор), а стертий за GDPR автор домівки не має зовсім.
        # Порядок: тривога — за миттю, коли про неї сказали (`EwsAlert.latest_first`), візит — за часом роботи.
        # «Аварійна відповідь під загрозою» має власні місця: це наслідок пожежі, одна дає їх кілька, і в спільній трійці
        # вони витісняли б вогонь на сусідній ділянці.
        alerts = org.ews_alerts.includes(:cluster).latest_first
        [
          alerts.where.not(alert_type: :emergency_response_undeliverable).limit(3),
          alerts.alert_type_emergency_response_undeliverable.limit(2),
          MaintenanceRecord.where(maintainable: [ org.trees, org.gateways ])
                           .includes(:user)
                           .order(performed_at: :desc, id: :desc).limit(3)
        ].flatten.sort_by { |event| event.is_a?(EwsAlert) ? event.announced_at : event.performed_at }.reverse.first(8)
      end
    end
  end
end
