# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module Trees
  class Show < ApplicationComponent
    # All data must be pre-loaded in the controller — no fallback queries.
    # @param tree [Tree] must respond to :did, :status, :current_stress
    # @param latest_log [TelemetryLog, nil] pre-loaded latest telemetry
    # @param active_alerts [Array<EwsAlert>] незакриті тривоги дерева, спершу критичні; без дефолту — забута проводка
    #   читалась би як «тривог немає»
    # @param maintenance_history [Array<MaintenanceRecord>] pre-loaded records (includes :user) — найновіші, до стелі
    # @param maintenance_total [Integer] скільки їх Є [UI.4]
    # @param current_user [User, nil] актор — для поради зареєструвати плату (пункту меню решта не має) і для імені та слів
    #   техніка; `nil` fail-CLOSED
    def initialize(tree:, latest_log:, active_alerts:, maintenance_history:, maintenance_total:, current_user: nil)
      raise ArgumentError, "tree must respond to :did" unless tree.respond_to?(:did)

      @tree = tree
      @latest_log = latest_log
      @active_alerts = active_alerts
      @family = @tree.tree_family
      @maintenance_history = maintenance_history
      @maintenance_total = maintenance_total
      @hardware_key = @tree.hardware_key
      @current_user = current_user
    end

    def view_template
      div(class: "space-y-10") do
        render_header
        render_active_alerts if @active_alerts.any?

        div(class: "grid grid-cols-1 xl:grid-cols-3 gap-8") do
          # ЛІВИЙ КОНТУР: Телеметрія вузла та Графіки
          div(class: "xl:col-span-2 space-y-10") do
            render_biometric_panel
            render_maintenance_ledger # Журнал зцілень
          end

          # ПРАВИЙ КОНТУР: Безпека, Локація (панель балів гаманця знято зрізом W1, DOC-T.131)
          div(class: "space-y-10") do
            render_hardware_security_vault # Криптографічний статус
            render_metadata_panel
          end
        end

        # ЦИФРОВИЙ ЖИТТЄПИС (Digital Chronicle) — lazy-loaded Turbo Frame
        render_chronicle_frame
      end
    end

    private

    # Lazy-lookup helper scoped to the `trees.show.*` namespace.


    def render_chronicle_frame
      div(class: "p-8 border border-gaia-border bg-gaia-surface-sunken") do
        turbo_frame_tag("tree_chronicle", src: chronicle_tree_path(@tree), loading: :lazy) do
          # Коробку тут дає обгортка ЗОВНІ фрейма — `Chronicle` власної не має.
          render Views::Shared::UI::Skeleton.new(lines: 5)
        end
      end
    end

    def render_header
      div(class: "flex flex-col md:flex-row justify-between items-start md:items-center p-8 border border-gaia-border bg-gaia-surface shadow-2xl relative overflow-hidden") do
        # Декоративний фон
        div(class: "absolute top-0 right-0 p-4 text-[100px] font-bold text-emerald-900/5 select-none", aria_hidden: "true") { "SOLDIER" }

        div do
          h2(class: "text-4xl font-extralight tracking-tighter text-gaia-text") { @tree.did }
          div(class: "flex items-center gap-3 mt-2") do
            render Views::Shared::UI::StatusBadge.new(status: @tree.status)
            span(class: "text-tiny text-gaia-text-subtle font-mono") { t(".labels.family", name: @family&.name || t(".labels.family_unknown")) }
          end
          if @tree.heard_unregistered? && @current_user&.forest_commander?
            p(class: "mt-4 max-w-xl text-compact text-status-warning-text") do
              t(".heard_unregistered", menu: t("navigation.items.initiate_node"), uid: @tree.silicon_uid_hex)
            end
          end
        end

        div(class: "mt-6 md:mt-0 flex items-center gap-12") do
          div(class: "text-right") do
            p(class: "text-mini text-gaia-text-muted uppercase tracking-widest") { t(".labels.uplink_state") }
            p(class: "text-sm font-mono text-gaia-text-strong") { moment_label(@latest_log&.created_at, zone: @tree.cluster&.time_zone, seconds: true) || t(".labels.silent") }
          end
          div(class: tokens("h-4 w-4 rounded-sm rotate-45", status_led_class))
        end
      end
    end

    # Перше, що треба знати про дерево, — чи на ньому тривога. Дуга стресу цього не каже: без виміру вона не малюється.
    def render_active_alerts
      critical = @active_alerts.any?(&:severity_critical?)

      section(aria_labelledby: "tree-alerts",
              class: tokens("p-6 border bg-gaia-surface space-y-3",
                            "border-status-danger-accent": critical, "border-status-warning-accent": !critical)) do
        h3(id: "tree-alerts",
           class: tokens("text-tiny uppercase tracking-widest",
                         "text-status-danger-accent": critical, "text-status-warning-accent": !critical)) { t(".headings.active_alerts") }
        @active_alerts.each do |alert|
          div(class: "flex flex-wrap items-baseline justify-between gap-3 font-mono text-compact") do
            a(
              href: alert_path(alert),
              class: "text-gaia-text-strong underline underline-offset-4 hover:text-gaia-primary-strong transition-colors " \
                     "focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-gaia-primary-strong"
            ) { TreeChronicle::TextFormatter.alert_title(alert) }
            span(class: "text-gaia-text-muted") do
              "#{TreeChronicle::TextFormatter.alert_severity_label(alert)} · #{moment_label(alert.occurred_at, zone: @tree.cluster&.time_zone)}"
            end
          end
        end
      end
    end

    def render_biometric_panel
      div(class: "p-8 border border-gaia-border bg-gaia-surface-sunken") do
        h3(class: "text-tiny uppercase tracking-[0.4em] text-gaia-text-muted mb-10") { t(".headings.biometrics") }

        div(class: "grid grid-cols-1 lg:grid-cols-2 gap-12 items-center") do
          div(class: "relative h-56 w-56 mx-auto") do
            render_radial_svg
            div(class: "absolute inset-0 flex flex-col items-center justify-center") do
              # `&.to_f` тримає ФОРМАТ: `z_value` — колонка `decimal`, тобто BigDecimal
              # із точністю схеми. Зникнути вона вже не може (`ApplicationComponent`
              # заповнив Phlex-хук `format_object`), але без цього тут друкувалась би
              # сира точність замість числа під `text-6xl`. Фолбек `|| "---"` бере рядок без
              # `z` — CCM-ера Лоренца не має (FW.66 (Б), `03_04 §8`) — і дерево без жодного
              # рядка. Дім → `04_04 §2`.
              span(class: "text-6xl font-extralight text-gaia-text-strong") { @latest_log&.z_value&.to_f || "---" }
              # [ARCH.86] Підпис називає ВЕЛИЧИНУ, а не одиницю: Z безрозмірний.
              span(class: "text-tiny text-gaia-text-subtle font-mono uppercase") { t(".biometrics.lorenz_z") }
            end
          end

          div(class: "space-y-6") do
            # [ARCH.99] Мітки називають ВИМІРЯНЕ, не бажане. `voltage_mv` — це мВ VDDA
            # (шина живлення MCU через VREFINT-калібрування, `03_01` FW.50), НЕ заряд
            # іоністора: реального Vcap-каналу на вузлі не існує. `temperature_c` —
            # температура кристала STM32 (внутрішній датчик), не ксилеми.
            # ⚠️ Підпис `core_sub` тут не новий — він казав правду («температура
            # внутрішнього ядра») роками, суперечачи власному ж заголовку.
            # [ARCH.84] 🔴 `|| 0` тут був ЖИВИЙ, на відміну від сусіда нижче: обидві
            # колонки `telemetry_logs` nullable (`voltage_mv integer`, `temperature_c
            # numeric`), а `@latest_log` ще й `nil` після retention-зрізу — тож дерево
            # без виміру рапортувало «0 mV» і «0 °C», тобто справний сенсор на нулі.
            # Знайдено 2026-08-16: прохід, що полагодив стрес-рядок нижче, ці два не
            # побачив, хоч і написав поруч коментар саме про цей клас.
            metric_row(t(".biometrics.supply_voltage"),
                       measured_value(@latest_log&.voltage_mv, "mV"),
                       sub: t(".biometrics.supply_sub"),
                       unmeasured: @latest_log&.voltage_mv.nil?)
            metric_row(t(".biometrics.core_temperature"),
                       measured_value(@latest_log&.temperature_c, "°C"),
                       sub: t(".biometrics.core_sub"),
                       unmeasured: @latest_log&.temperature_c.nil?)
            # [ARCH.84] `|| 0` тут був мертвим (колонка мала `DEFAULT 0.0 NOT NULL`) і
            # оживши, друкував би «0.0%» — ту саму брехню, лише з іншого боку. Дім
            # стану «не виміряно» вже збудовано сайтом 1 того ж пункту.
            metric_row(t(".biometrics.stress_index"),
                       measured_percent(@tree.current_stress, precision: 1),
                       unmeasured: @tree.current_stress.nil?)
          end
        end
      end
    end

    # ⚖️ [SEC.18, founder 2026-12-26] Хто в лісі не працює, бачить роботу й дату, а не людину: замість імені — «лісник», хто б
    # запис не подав, слів техніка немає зовсім — тире читалось би «спостережень не було».
    def render_maintenance_ledger
      named = @current_user&.forest_commander?

      div(class: "space-y-4") do
        panel_heading(t(".headings.maintenance"), @maintenance_history.size, @maintenance_total)

        div(class: "border border-gaia-border bg-gaia-surface w-full") do
          table(role: "table", class: "gaia-responsive-table w-full text-left font-mono text-tiny") do
            thead(class: "bg-gaia-surface-sunken text-gaia-text-subtle uppercase text-micro") do
              tr do
                th(scope: "col", class: "p-4") { t(".table.technician") }
                th(scope: "col", class: "p-4") { t(".table.action") }
                th(scope: "col", class: "p-4") { t(".table.observations") } if named
                th(scope: "col", class: "p-4 text-right") { t(".table.timestamp") }
              end
            end
            tbody(class: "divide-y divide-gaia-border") do
              if @maintenance_history.any?
                @maintenance_history.each do |record|
                  tr(class: "hover:bg-gaia-surface-sunken transition-colors") do
                    td(class: "p-4 text-gaia-text-strong", data_label: t(".table.technician")) do
                      named ? record.technician_name || t(".ledger.unknown_technician") : User.role_label(:forester)
                    end
                    td(class: "p-4 uppercase text-gaia-primary-strong", data_label: t(".table.action")) { record.action_type_label }
                    td(class: "p-4 text-gaia-text-muted italic", data_label: t(".table.observations")) { record.notes&.truncate(50) || "—" } if named
                    # [SEC.37] Дата візиту — у зоні ділянки дерева: біля опівночі UTC-дата інша.
                    td(class: "p-4 text-right text-gaia-text-muted", data_label: t(".table.timestamp")) do
                      record.performed_at&.in_time_zone(@tree.cluster&.time_zone || "UTC")&.strftime("%d.%m.%y") || "—"
                    end
                  end
                end
              else
                tr { td(colspan: named ? 4 : 3, class: "p-10 text-center text-gaia-text-subtle uppercase tracking-widest") { t(".table.empty") } }
              end
            end
          end
        end
      end
    end

    def render_hardware_security_vault
      div(class: "p-6 border border-gaia-border bg-gaia-surface space-y-6") do
        div(class: "flex justify-between items-center") do
          h3(class: "text-tiny uppercase tracking-widest text-gaia-text-muted") { t(".headings.hardware_vault") }
          # 🔴 [UI.17] Лампа була БЕЗУМОВНА — і це другий екземпляр тієї самої
          # геометрії, що й у `gateways/show`: прохід ARCH.84 нижче зробив три
          # внутрішні рядки умовними й не побачив сусіда ЗА ЧОТИРИ РЯДКИ ВИЩЕ,
          # у тому самому методі. Погляд стояв на діагнозі рядків, не на формі
          # панелі. Тепер лампа несе ту саму умову, що й вміст, і тими самими
          # токенами, що крипто-панель шлюзу (сирий `bg-blue-500` заразом пішов:
          # синій у нашій палітрі ролі не має, а як сигнал він підпадає під 1.4.11).
          span(class: tokens("h-2 w-2 rounded-full",
                             "bg-gaia-primary-strong": @hardware_key.present?,
                             "bg-status-warning-accent": @hardware_key.blank?))
        end

        # 🔴 [ARCH.84] Три нижні рядки були БЕЗУМОВНИМИ літералами поруч із
        # чесним `NOT_PROVISIONED`, тож дерево без ключа в ОДНОМУ рендері
        # заявляло і «не провіжінено», і «анкер перевірено», і «канал
        # зашифровано». Тепер вони існують лише там, де існує ключ.
        #
        # ⚠️ І «Verified Hardware Anchor» було не просто невчасним, а
        # твердженням БЕЗ ДЖЕРЕЛА: поля верифікації на `HardwareKey` немає
        # взагалі (`verified_at` не існує), тобто жоден акт перевірки ніколи не
        # відбувався. Замінено на те, що справді вимірне — `key_version`
        # (`NOT NULL DEFAULT 0`), який до того ж робить видимою ротацію [FW.17].
        div(class: "space-y-4 text-tiny font-mono") do
          if @hardware_key
            security_item(t(".security.key_identity"), @hardware_key.device_uid)
            security_item(t(".security.cipher_suite"), t(".security.cipher_value"))
            security_item(t(".security.integrity"), t(".security.integrity_value", version: @hardware_key.key_version))
            security_item(t(".security.ota_status"), t(".security.ota_value"))
          else
            security_item(t(".security.key_identity"), "NOT_PROVISIONED")
          end
        end

        # [UI.7] Кнопка ротації схована до дротування — interim-форма ARCH.69
        # (тіло в git, локаль-ключі лишаються). Підстава НЕ «сервіс за закритим
        # гейтом»: маршруту `rotate` не існує, а `HardwareKeyService.rotate` має
        # нуль продакшн-викликачів, тож це був голий `<button>` без цілі. Гейт
        # `FW17_RATCHET_DOWNLINK_ENABLED` стосується того, що станеться ПІСЛЯ
        # дротування, а не поточного кліку.
      end
    end

    def render_metadata_panel
      div(class: "p-6 border border-gaia-border bg-gaia-surface space-y-4") do
        h3(class: "text-tiny uppercase tracking-widest text-gaia-text-muted") { t(".headings.deployment_matrix") }
        div(class: "space-y-3 text-tiny font-mono") do
          meta_row(t(".metadata.cluster"), @tree.cluster&.name)
          # Дерево із заводу координат ще не має — їх пише лише польовий ритуал, і мапи без точки не пропонуємо.
          if @tree.geolocated?
            meta_row(t(".metadata.coordinates"), "#{@tree.latitude}, #{@tree.longitude}")

            a(
              href: "https://www.google.com/maps?q=#{@tree.latitude},#{@tree.longitude}",
              target: "_blank", rel: "noopener noreferrer",
              class: "block mt-4 text-center p-2 border border-gaia-border-strong text-gaia-primary-strong hover:bg-gaia-surface-sunken hover:text-gaia-text-strong transition-all uppercase focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-gaia-primary-strong"
            ) { t(".actions.locate_node") }
          else
            meta_row(t(".metadata.coordinates"), t("ui.position.not_set"))
          end
        end
      end
    end

    # --- HELPERS ---

    # [ARCH.84] Третій стан — `unmeasured` — дзеркалив `Contracts::Show#metric_row` (знято з договором NaaS, ARCH.123)
    # (той самий пункт, сайт 1): «не виміряно» мусить бути відрізнимим від норми, інакше воно
    # читається як виміряне добре. Тривогу ці рядки не несуть — вона стоїть над ними.
    def metric_row(label, value, sub: nil, unmeasured: false)
      div(class: "flex justify-between items-end border-b border-gaia-border pb-2") do
        div do
          p(class: "text-mini text-gaia-text-muted uppercase") { label }
          p(class: "text-micro text-gaia-text-subtle font-mono") { sub } if sub
        end
        span(class: tokens("text-lg font-mono",
                           "text-status-warning-accent": unmeasured,
                           "text-gaia-text-strong": !unmeasured)) { value }
      end
    end

    def security_item(label, value)
      div do
        p(class: "text-micro text-gaia-text-muted uppercase mb-1") { label }
        p(class: "text-gaia-primary-strong truncate") { value }
      end
    end

    def meta_row(label, value)
      div(class: "flex justify-between") do
        span(class: "text-gaia-text-muted") { "#{label}:" }
        span(class: "text-gaia-text") { value }
      end
    end

    # 🔴 [ARCH.84] Без виміру дуга НЕ малюється взагалі — лишається сама канавка.
    # Тут не можна «взяти інше число»: довжина дуги і Є твердженням про вимір, а
    # `|| 0` давав offset 0, тобто ПОВНЕ кільце смарагдом із сяйвом — найсильніший
    # образ «усе ідеально» в усьому UI, і саме його бачило кожне невиміряне дерево.
    def render_radial_svg
      stress_factor = @tree.current_stress
      svg(class: "h-56 w-56 -rotate-90 transform") do
        circle(cx: "112", cy: "112", r: "88", class: "fill-none stroke-gaia-border stroke-1")
        next if stress_factor.nil?

        circle(
          cx: "112", cy: "112", r: "88",
          class: tokens(
            "fill-none stroke-[3] transition-all duration-1000",
            "stroke-status-danger-accent animate-pulse": @active_alerts.any?,
            "stroke-gaia-primary-strong": @active_alerts.empty?
          ),
          style: "stroke-dasharray: 552; stroke-dashoffset: #{552 * (1 - stress_factor)};"
        )
      end
    end

    # 🔴 [ARCH.84] Живість дерева має ОДИН дім — `Tree#fresh_signal?`.
    #
    # Доти тут стояла рукописна копія з ВЛАСНИМ порогом (15 хв від
    # `@latest_log.created_at`), тоді як сусідній `trees/index` уже читав
    # модель (24 год від `last_seen_at`, [ARCH.99]). Обидві величини
    # штампуються в одній транзакції (⊕ ARCH.59: `last_seen_at` — момент прийому, `created_at` — обробки,
    # тож різняться на латентність черги, не на 23 год), тож розходились не дані, а ПОРОГИ — і
    # одне дерево було зеленим у списку й мертвим на власній сторінці ~23 год
    # 45 хв із кожних 24.
    #
    # ⚠️ Клас той самий, що `Gateway#online?` (скіл `backend` #10): два сайти
    # мігрували на One-Home, третій лишився й став єдиною незгодною відповіддю.
    # Грепати такий залишок треба не за іменем предиката (обхід його не
    # згадує), а за СПІЛЬНИМ ВХОДОМ — тут `last_seen_at` / `created_at`.
    #
    # ⊕ Заразом зникла друга розбіжність, тихіша за першу: `@latest_log` це
    # ОСТАННІЙ рядок телеметрії, тобто `nil` для дерева, чиї логи вже зрізав
    # retention — і сторінка називала його мертвим, хоч `last_seen_at` живий.
    # [UI.1 сигнальна хвиля] Тиша — ТЬМЯНА, не червона: `trees/index` вже так каже
    # (три стани: загроза/тиша/сигнал), а сирий `bg-red-900` давав 1.92 у темній і
    # робив тишу схожою на тривогу. Загрозу на цій сторінці несе перелік активних тривог під шапкою.
    def status_led_class
      tokens("bg-gaia-primary-strong shadow-[0_0_8px_#10b981]": @tree.fresh_signal?,
             "bg-gaia-text-subtle": !@tree.fresh_signal?)
    end
  end
end
